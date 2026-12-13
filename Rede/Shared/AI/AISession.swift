import AsyncAlgorithms
import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class AISession {
    @Observable
    final class Draft {
        var id = UUID().uuidString
        var reasoning = ""
        var content = ""
        var toolStatus: String?
        var isStreaming = false

        func begin() {
            id = UUID().uuidString
            reasoning = ""
            content = ""
            toolStatus = nil
            isStreaming = true
        }

        func reset() {
            reasoning = ""
            content = ""
            toolStatus = nil
            isStreaming = false
        }
    }

    private static let maxToolRounds = 50

    let draft = Draft()
    private(set) var conversations: [AIConversation] = []
    private(set) var currentConversation: AIConversation?
    private(set) var messages: [AIMessage] = []
    var pendingQuote: AIQuoteAnchor?
    var errorMessage: String?

    private var bookID: String?
    private var store: AIStore?
    private var toolbox: AIBookToolbox?
    private var streamTask: Task<Void, Never>?
    private let client: any AIStreamingClient

    init(client: any AIStreamingClient = AIClient.shared) {
        self.client = client
    }

    func bind(book: Book, snapshot: AIBookSnapshot, context: ModelContext) {
        if bookID == book.id, store != nil {
            if let toolbox {
                Task { await toolbox.update(snapshot) }
            }
            return
        }
        cancel()
        bookID = book.id
        let store = AIStore(bookID: book.id, context: context)
        self.store = store
        self.toolbox = AIBookToolbox(snapshot: snapshot)
        self.pendingQuote = nil
        self.errorMessage = nil
        reloadConversations(selectLatest: true)
    }

    func updateSnapshot(_ snapshot: AIBookSnapshot) {
        guard let toolbox else { return }
        Task { await toolbox.update(snapshot) }
    }

    func reloadConversations(selectLatest: Bool = false) {
        guard let store else { return }
        conversations = store.conversations()
        if selectLatest {
            currentConversation = conversations.first
        } else if let current = currentConversation,
                  !conversations.contains(where: { $0.id == current.id }) {
            currentConversation = conversations.first
        }
        reloadMessages()
    }

    func selectConversation(_ conversation: AIConversation) {
        guard currentConversation?.id != conversation.id else { return }
        cancel()
        currentConversation = conversation
        errorMessage = nil
        reloadMessages()
    }

    func startNewConversation(chapter: Int? = nil, offset: Int? = nil) {
        cancel()
        currentConversation = nil
        messages = []
        errorMessage = nil
        if let store, chapter != nil || offset != nil {
            let conv = store.createConversation(anchorChapter: chapter, anchorOffset: offset)
            currentConversation = conv
            reloadConversations()
        }
    }

    func deleteConversation(_ conversation: AIConversation) {
        guard let store else { return }
        if currentConversation?.id == conversation.id {
            cancel()
        }
        store.deleteConversation(conversation)
        reloadConversations(selectLatest: currentConversation?.id == conversation.id)
    }

    func attachQuote(_ quote: AIQuoteAnchor) {
        pendingQuote = quote
    }

    func clearPendingQuote() {
        pendingQuote = nil
    }

    func cancel() {
        streamTask?.cancel()
        streamTask = nil
    }

    func send(_ rawText: String, snapshot: AIBookSnapshot) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let store, let toolbox else { return }

        let settings = Settings.shared
        let catalog = AIModelCatalog.shared
        let resolvedProvider: any AIProvider
        let resolvedEndpoint: AIProviderEndpoint
        let modelOption: AIModelOption

        if let active = catalog.activeSelection() {
            resolvedProvider = active.provider
            resolvedEndpoint = active.endpoint
            modelOption = active.model
            if settings.aiProviderID != resolvedProvider.id {
                settings.aiProviderID = resolvedProvider.id
            }
            if settings.aiModelID != modelOption.id {
                settings.aiModelID = modelOption.id
            }
        } else {
            if !catalog.hasAnyConfiguredProvider() {
                let fallbackProvider = AIProviderRegistry.provider(id: settings.aiProviderID)
                errorMessage = fallbackProvider.isCustom
                    ? "请先在设置中配置自定义提供商的 Base URL"
                    : "请先在设置中配置 \(fallbackProvider.name) API Key"
            } else if !catalog.hasAnyActiveProvider() {
                errorMessage = "请先在设置中启用至少一个提供商"
            } else {
                errorMessage = "尚未勾选或获取到可用模型，请在设置中配置模型"
            }
            return
        }

        let storageKey = resolvedProvider.storageKey(for: resolvedEndpoint)
        let apiKey = AIKeychain.apiKey(for: storageKey) ?? ""
        if resolvedProvider.requiresAPIKey, apiKey.isEmpty {
            errorMessage = "请先在设置中配置 \(resolvedProvider.name) API Key"
            return
        }

        cancel()
        errorMessage = nil

        let quote = pendingQuote
        pendingQuote = nil

        let conversation: AIConversation
        if let existing = currentConversation {
            conversation = existing
        } else {
            conversation = store.createConversation(
                anchorChapter: quote?.chapter ?? snapshot.currentChapter,
                anchorOffset: quote?.start ?? snapshot.currentOffset
            )
            currentConversation = conversation
        }

        let nextOrder = (messages.last?.orderIndex ?? -1) + 1
        _ = store.appendMessage(
            to: conversation,
            role: .user,
            content: text,
            quote: quote,
            orderIndex: nextOrder
        )
        reloadConversations()

        let historySnapshot: [(AIMessage.Role, String, String?)] = messages.dropLast().map {
            ($0.role, $0.content, $0.quotedText)
        }
        let model = modelOption.id
        let effort = modelOption.resolvedEffort(settings.aiReasoningEffort)

        draft.begin()
        let messageID = draft.id

        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.runTurn(
                messageID: messageID,
                conversation: conversation,
                history: historySnapshot,
                userText: text,
                quote: quote,
                snapshot: snapshot,
                toolbox: toolbox,
                provider: resolvedProvider,
                endpoint: resolvedEndpoint,
                apiKey: apiKey,
                model: model,
                effort: effort,
                orderIndex: nextOrder + 1
            )
        }
    }

    private func runTurn(
        messageID: String,
        conversation: AIConversation,
        history: [(AIMessage.Role, String, String?)],
        userText: String,
        quote: AIQuoteAnchor?,
        snapshot: AIBookSnapshot,
        toolbox: AIBookToolbox,
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        model: String,
        effort: AIReasoningEffort?,
        orderIndex: Int
    ) async {
        await toolbox.update(snapshot)
        let instructions = await toolbox.instructions()
        let composedUserInput = await toolbox.composeUserInput(text: userText, quote: quote)

        var workingItems: [AIRequestItem] = history.map { role, content, quoted in
            switch role {
            case .user:
                if let quoted, !quoted.isEmpty {
                    return .user("<selected_text>\n\(quoted)\n</selected_text>\n\n\(content)")
                }
                return .user(content)
            case .assistant:
                return .assistant(content)
            }
        }
        workingItems.append(.user(composedUserInput))

        var accumulatedReasoning = ""
        var accumulatedContent = ""
        var finalStatus = AIMessage.Status.completed
        var failureMessage: String?

        do {
            for round in 0..<Self.maxToolRounds {
                try Task.checkCancellation()
                var roundToolCalls: [AIToolCallRequest] = []
                var roundContent = ""
                var roundReasoning = ""
                var roundRawReasoningItems: [String] = []
                let isLastRound = round == Self.maxToolRounds - 1
                let request = AIStreamRequest(
                    provider: provider,
                    endpoint: endpoint,
                    apiKey: apiKey,
                    model: model,
                    reasoningEffort: effort,
                    instructions: instructions,
                    items: workingItems,
                    tools: isLastRound ? [] : AIBookToolbox.toolDefinitions
                )

                let stream = client.stream(request)
                let deltaChannel = AsyncChannel<(String, String)>()

                let uiPump = Task { [weak self] in
                    for await batch in deltaChannel._throttle(for: .milliseconds(80), reducing: { acc, next in
                        ((acc?.0 ?? "") + next.0, (acc?.1 ?? "") + next.1)
                    }) {
                        guard let self else { break }
                        if !batch.0.isEmpty { self.draft.reasoning += batch.0 }
                        if !batch.1.isEmpty { self.draft.content += batch.1 }
                    }
                }

                var streamError: String?
                var receivedCompleted = false
                do {
                    for try await event in stream {
                        try Task.checkCancellation()
                        switch event {
                        case .reasoningDelta(let delta):
                            roundReasoning += delta
                            accumulatedReasoning += delta
                            await deltaChannel.send((delta, ""))
                        case .reasoningItemJSON(let json):
                            roundRawReasoningItems.append(json)
                        case .textDelta(let delta):
                            roundContent += delta
                            accumulatedContent += delta
                            await deltaChannel.send(("", delta))
                        case .toolCall(let call):
                            roundToolCalls.append(call)
                        case .completed:
                            receivedCompleted = true
                        case .incomplete(let reason):
                            finalStatus = .incomplete
                            if let reason, !reason.isEmpty {
                                failureMessage = "响应未完成（\(reason)）"
                            }
                        case .failed(let message):
                            streamError = message
                        }
                    }
                } catch {
                    deltaChannel.finish()
                    await uiPump.value
                    throw error
                }
                deltaChannel.finish()
                await uiPump.value

                if let streamError {
                    failureMessage = streamError
                    finalStatus = .failed
                    break
                }

                if roundToolCalls.isEmpty {
                    if !receivedCompleted, finalStatus == .completed {
                        finalStatus = .incomplete
                        failureMessage = "流式连接提前中断，响应未完成"
                    }
                    break
                }

                if let first = roundToolCalls.first {
                    draft.toolStatus = AIBookToolbox.statusLabel(for: first.name, arguments: first.arguments)
                }

                workingItems.append(.assistantToolTurn(
                    content: roundContent,
                    reasoning: roundReasoning,
                    rawReasoningItems: roundRawReasoningItems,
                    calls: roundToolCalls
                ))

                let results = await withTaskGroup(of: (Int, String, String).self) { group in
                    for (idx, call) in roundToolCalls.enumerated() {
                        group.addTask {
                            let output = await toolbox.execute(name: call.name, arguments: call.arguments)
                            return (idx, call.callID, output)
                        }
                    }
                    var collected: [(Int, String, String)] = []
                    for await result in group {
                        collected.append(result)
                    }
                    return collected.sorted { $0.0 < $1.0 }
                }

                for (_, callID, output) in results {
                    workingItems.append(.functionCallOutput(callID: callID, output: output))
                }
                draft.toolStatus = nil
            }
        } catch is CancellationError {
            finalStatus = .incomplete
        } catch {
            failureMessage = error.localizedDescription
            finalStatus = .failed
        }

        if let failureMessage {
            errorMessage = failureMessage
        }

        if !accumulatedContent.isEmpty || !accumulatedReasoning.isEmpty {
            _ = store?.appendMessage(
                id: messageID,
                to: conversation,
                role: .assistant,
                content: accumulatedContent,
                reasoning: accumulatedReasoning,
                model: model,
                status: finalStatus,
                orderIndex: orderIndex
            )
        }

        draft.reset()
        streamTask = nil
        reloadConversations()
    }

    private func reloadMessages() {
        guard let store, let currentConversation else {
            messages = []
            return
        }
        messages = store.messages(in: currentConversation.id)
    }
}
