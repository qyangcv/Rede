import Foundation

nonisolated enum AITitleGenerator: Sendable {
    nonisolated struct UserTurn: Sendable {
        let text: String
        let quote: String?
    }

    nonisolated struct Context: Sendable {
        let bookTitle: String
        let currentTitle: String?
        let userTurns: [UserTurn]
        let firstAssistantReply: String?
        fileprivate let omittedCount: Int

        init(bookTitle: String, currentTitle: String?, userTurns: [UserTurn], firstAssistantReply: String?) {
            self.init(bookTitle: bookTitle, currentTitle: currentTitle, userTurnCount: userTurns.count,
                      firstAssistantReply: firstAssistantReply) { userTurns[$0] }
        }

        init(bookTitle: String, currentTitle: String?, userTurnCount: Int, firstAssistantReply: String?,
             turnAt: (Int) -> UserTurn) {
            self.bookTitle = bookTitle
            self.currentTitle = currentTitle
            self.firstAssistantReply = firstAssistantReply
            omittedCount = max(0, userTurnCount - 6)
            if userTurnCount > 6 {
                userTurns = [turnAt(0)] + ((userTurnCount - 5)..<userTurnCount).map(turnAt)
            } else {
                userTurns = (0..<userTurnCount).map(turnAt)
            }
        }
    }

    nonisolated enum Outcome: Equatable, Sendable {
        case keep
        case title(String)
    }

    static func shouldGenerate(
        lastMessageCount: Int,
        lastAnchorChapter: Int?,
        currentUserMessageCount: Int,
        currentQuoteChapter: Int?
    ) -> Bool {
        guard currentUserMessageCount > 0 else { return false }
        if lastMessageCount == 0 { return true }
        guard currentUserMessageCount > lastMessageCount else { return false }

        let delta = currentUserMessageCount - lastMessageCount
        if let currentQuoteChapter, let lastAnchorChapter, currentQuoteChapter != lastAnchorChapter, delta >= 2 {
            return true
        }
        let gap = switch lastMessageCount {
        case ..<3: 2
        case ..<6: 3
        case ..<10: 4
        default: 5
        }
        return delta >= gap
    }

    static func reasoningBudget(for model: AIModelOption) -> (effort: AIReasoningEffort?, maxOutputTokens: Int) {
        if model.reasoningEfforts.isEmpty { return (nil, 64) }
        if model.reasoningEfforts.contains(.none) { return (AIReasoningEffort.none, 64) }
        return (model.reasoningEfforts.first, 512)
    }

    static func makeRequest(
        context: Context,
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        model: AIModelOption
    ) -> AIStreamRequest {
        let budget = reasoningBudget(for: model)
        let task = context.currentTitle == nil
            ? "根据阅读助手与用户的对话生成简短标题。"
            : "根据阅读助手与用户的对话进展判断是否需要更新当前标题。若当前标题仍能准确概括整个对话的核心话题，仅输出 KEEP。只有当核心话题明显转移或扩展出新的主要议题时，才输出新的简短标题。"
        let instructions = """
        \(task)
        标题使用与用户提问相同的语言，中文 6–14 字，英文 3–6 词。不要包含书名、引号、Markdown、前缀（如“标题：”）或任何解释。生成标题时只输出单行标题本身。
        """
        return AIStreamRequest(
            provider: provider,
            endpoint: endpoint,
            apiKey: apiKey,
            model: model.id,
            reasoningEffort: budget.effort,
            instructions: instructions,
            items: [.user(prompt(for: context))],
            tools: [],
            webSearch: nil,
            maxOutputTokens: budget.maxOutputTokens
        )
    }

    private static func excerpt(_ text: String, limit: Int) -> String {
        guard limit > 0 else { return "" }
        var result = ""
        var space = false
        var remaining = limit
        for character in text {
            if character.isWhitespace {
                space = !result.isEmpty
                continue
            }
            if space {
                guard remaining > 1 else { break }
                result.append(" ")
                remaining -= 1
                space = false
            }
            result.append(character)
            remaining -= 1
            if remaining == 0 { break }
        }
        return result
    }

    private static func prompt(for context: Context) -> String {
        let turns = context.userTurns
        let single = turns.count == 1
        func question(_ turn: UserTurn) -> String {
            let text = excerpt(turn.text, limit: single ? 200 : 120)
            let quote = excerpt(turn.quote ?? "", limit: single ? 120 : 80)
            return quote.isEmpty ? "用户提问：\(text)" : "用户提问：\(text)\n引用：\(quote)"
        }

        var history = turns.map(question)
        let omission = context.omittedCount > 0 ? "…（略去中间 \(context.omittedCount) 条提问）" : nil
        if single, let reply = context.firstAssistantReply {
            let text = excerpt(reply, limit: 250)
            if !text.isEmpty { history[0] += "\n助手回答摘录：\(text)" }
        }

        var header = ""
        let book = excerpt(context.bookTitle, limit: 60)
        if !book.isEmpty { header += "书名：\(book)\n" }
        let limit = 800 - (omission.map { $0.count + 1 } ?? 0)
        let reservedPerTurn = 24
        let reserved = (history.last?.count ?? 0) + history.dropLast().reduce(0) {
            $0 + min($1.count, reservedPerTurn) + 1
        }
        if let currentTitle = context.currentTitle {
            let title = excerpt(currentTitle, limit: limit - header.count - reserved - "当前标题：\n".count)
            if !title.isEmpty { header += "当前标题：\(title)\n" }
        }

        var overflow = header.count + history.joined(separator: "\n").count - limit
        var trimOrder = Array(history.indices.dropFirst().dropLast())
        if history.count > 1 { trimOrder.append(0) }
        if let last = history.indices.last { trimOrder.append(last) }
        for index in trimOrder where overflow > 0 {
            let count = history[index].count
            guard count > reservedPerTurn else { continue }
            let length = max(reservedPerTurn, count - overflow)
            history[index] = history[index].prefix(length).trimmingCharacters(in: .whitespacesAndNewlines)
            overflow -= count - history[index].count
        }
        if let omission { history.insert(omission, at: 1) }
        return (header + history.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseOutcome(_ raw: String, currentTitle: String?) -> Outcome? {
        let visible = raw.replacingOccurrences(
            of: #"(?is)<think>.*?(?:</think>|\z)"#, with: "", options: .regularExpression
        )
        guard let line = visible.split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }) else {
            return nil
        }
        let markers = ["**", "__", "`"]
        let labels = ["新标题：", "新标题:", "标题：", "标题:", "Session title:", "New title:", "Title:"]
        let prefixes = labels + markers.flatMap { marker in labels.map { marker + $0 + marker } }
        let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "「": "」", "『": "』", "《": "》"]
        var cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while !cleaned.isEmpty {
            let previous = cleaned
            cleaned = cleaned.replacingOccurrences(of: #"^#+\s+"#, with: "", options: .regularExpression)
            if let prefix = prefixes.first(where: { cleaned.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }) {
                cleaned = cleaned.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let marker = markers.first(where: {
                cleaned.hasPrefix($0) && cleaned.hasSuffix($0) && cleaned.count >= 2 * $0.count
            }) {
                cleaned = cleaned.dropFirst(marker.count).dropLast(marker.count).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let first = cleaned.first, let closing = quotes[first], cleaned.last == closing, cleaned.count >= 2 {
                let inner = cleaned.dropFirst().dropLast()
                if first != "《" || !inner.contains("》") {
                    cleaned = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else {
                while let last = cleaned.last, "。！？.!?:：;；".contains(last) || last.isWhitespace {
                    cleaned.removeLast()
                }
            }
            if cleaned == previous { break }
        }
        guard !cleaned.isEmpty else { return nil }
        if cleaned.uppercased() == "KEEP" { return currentTitle == nil ? nil : .keep }
        guard cleaned.count <= 40 else { return nil }
        cleaned = String(cleaned.prefix(28))
        if let currentTitle, cleaned == currentTitle { return .keep }
        return .title(cleaned)
    }

    @concurrent
    static func generate(
        request: AIStreamRequest,
        currentTitle: String?,
        client: any AIStreamingClient
    ) async -> Outcome? {
        var buffer = ""
        var completed = false
        do {
            for try await event in client.stream(request) {
                switch event {
                case .textDelta(let text): buffer += text
                case .completed: completed = true
                case .failed, .incomplete: return nil
                case .reasoningDelta, .replayItem, .toolCall: break
                }
            }
        } catch {
            return nil
        }
        guard completed, !Task.isCancelled else { return nil }
        return parseOutcome(buffer, currentTitle: currentTitle)
    }
}
