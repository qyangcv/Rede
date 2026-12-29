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
        fileprivate var input: ReaderToolState.Input {
            didSet { onEdit?() }
        }
        @ObservationIgnored fileprivate var onEdit: (() -> Void)?

        init(_ input: ReaderToolState.Input = .init()) {
            self.input = input
        }

        var inputText: String {
            get { input.text }
            set { input.text = newValue }
        }

        var quote: AIQuoteAnchor? {
            get { input.quote }
            set { input.quote = newValue }
        }

        var errorMessage: String? {
            didSet { needsModelConfiguration = false }
        }
        fileprivate(set) var needsModelConfiguration = false
        fileprivate var task: Task<Void, Never>?
        var isStreaming: Bool { task != nil }

        var preview: String {
            let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            return String((text.isEmpty ? quote?.text ?? "" : text).prefix(24))
        }

        func begin() {
            id = UUID().uuidString
            reasoning = ""
            content = ""
            input = .init()
            errorMessage = nil
        }

        func reset() {
            reasoning = ""
            content = ""
            task = nil
        }
    }

    private static let maxToolRounds = 50

    private(set) var draft = Draft()
    private(set) var unsentDrafts: [Draft] = []
    @ObservationIgnored private var conversationIDs: Set<String> = []
    private(set) var conversations: [AIConversation] = [] {
        didSet { conversationIDs = Set(conversations.map(\.id)) }
    }
    private(set) var currentConversation: AIConversation?
    private(set) var messages: [AIMessage] = []
    private(set) var quoteRequest = 0

    var isFreshConversation: Bool {
        currentConversation == nil && draft.preview.isEmpty
    }

    private var selection = ReaderToolState.Chat.Selection.automatic
    private var drafts: [String: Draft] = [:]
    @ObservationIgnored private var titleJobs: [String: (revision: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var titleRevision = 0
    private var bookID: String?
    private var store: AIStore?
    private var idleToolbox: AIBookToolbox?
    private let client: any AIStreamingClient
    private var syncObserver: NSObjectProtocol?

    init(client: any AIStreamingClient = AIClient.shared) {
        self.client = client
        syncObserver = NotificationCenter.default.addObserver(
            forName: SyncMonitor.didImport,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFromStore()
            }
        }
    }

    isolated deinit {
        cancelAllTitleJobs()
        if let syncObserver {
            NotificationCenter.default.removeObserver(syncObserver)
        }
    }

    func bind(book: Book, context: ModelContext) {
        if bookID == book.id {
            refreshFromStore()
            return
        }
        cancelAll()
        idleToolbox = nil
        bookID = book.id
        store = AIStore(bookID: book.id, context: context)
        conversations = store?.conversations() ?? []
        let saved = ReaderToolState.chat(for: book.id)
        drafts = saved.drafts.mapValues { Draft($0) }
        unsentDrafts = saved.unsent.map { Draft($0) }
        selection = saved.selection
        switch selection {
        case .automatic:
            open(conversations.first)
        case .new(let input):
            display(nil, unsent: Draft(input))
        case .conversation(let id):
            display(conversations.first { $0.id == id })
        }
    }

    private func saveChat() {
        guard let bookID else { return }
        var chat = ReaderToolState.Chat(selection: selection)
        chat.unsent = unsentDrafts.map(\.input)
        chat.drafts = drafts.compactMapValues { draft in
            draft.inputText.isEmpty && draft.quote == nil ? nil : draft.input
        }
        ReaderToolState.save(chat, for: bookID)
    }

    func refreshFromStore() {
        guard let latest = store?.conversations() else { return }
        let previousIDs = conversationIDs
        conversations = latest
        let removed = previousIDs.subtracting(conversationIDs)
        for id in removed {
            cancelTitleJob(for: id)
            drafts.removeValue(forKey: id)?.task?.cancel()
        }
        switch selection {
        case .conversation(let id):
            if let matched = latest.first(where: { $0.id == id }) {
                if currentConversation == nil {
                    display(matched)
                } else {
                    currentConversation = matched
                    reloadMessages()
                }
            } else if removed.contains(id) {
                open(latest.first)
                return
            }
        case .automatic:
            if let first = latest.first { open(first) }
        case .new:
            break
        }
        if !removed.isEmpty { saveChat() }
    }

    private func open(_ conversation: AIConversation?, unsent: Draft? = nil) {
        if let conversation {
            selection = .conversation(conversation.id)
        } else if let unsent {
            selection = .new(unsent.input)
        } else {
            selection = .automatic
        }
        display(conversation, unsent: unsent)
        saveChat()
    }

    private func display(_ conversation: AIConversation?, unsent: Draft? = nil) {
        draft.onEdit = nil
        currentConversation = conversation
        if let conversation {
            draft = drafts[conversation.id] ?? Draft()
            drafts[conversation.id] = draft
        } else {
            draft = unsent ?? Draft()
        }
        draft.onEdit = { [weak self] in
            guard let self else { return }
            if self.currentConversation == nil { self.selection = .new(self.draft.input) }
            self.saveChat()
        }
        draft.errorMessage = nil
        reloadMessages()
    }

    private func preserveUnsentDraft() {
        if currentConversation == nil, !isFreshConversation {
            unsentDrafts.insert(draft, at: 0)
        }
    }

    func selectConversation(_ conversation: AIConversation) {
        guard currentConversation?.id != conversation.id else { return }
        preserveUnsentDraft()
        open(conversation)
    }

    func resumeDraft(_ unsent: Draft) {
        unsentDrafts.removeAll { $0 === unsent }
        preserveUnsentDraft()
        open(nil, unsent: unsent)
    }

    func startNewConversation() {
        preserveUnsentDraft()
        open(nil, unsent: Draft())
    }

    func deleteConversation(_ conversation: AIConversation) {
        guard let store else { return }
        let id = conversation.id
        let selected = currentConversation?.id == id
        cancelTitleJob(for: id)
        drafts.removeValue(forKey: id)?.task?.cancel()
        conversations.removeAll { $0.id == id }
        store.deleteConversation(conversation)
        if let latest = store.conversations() { conversations = latest }
        if selected {
            open(conversations.first)
        } else {
            saveChat()
        }
    }

    func attachQuote(_ quote: AIQuoteAnchor) {
        draft.quote = quote
        quoteRequest += 1
    }

    func stopGenerating() {
        draft.task?.cancel()
    }

    func cancelAll() {
        cancelAllTitleJobs()
        draft.task?.cancel()
        for state in drafts.values {
            state.task?.cancel()
        }
    }

    private func cancelTitleJob(for conversationID: String) {
        titleJobs.removeValue(forKey: conversationID)?.task.cancel()
    }

    private func cancelAllTitleJobs() {
        for job in titleJobs.values { job.task.cancel() }
        titleJobs.removeAll()
    }

    func send(_ rawText: String, snapshot: AIBookSnapshot) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = self.draft
        guard !text.isEmpty, !draft.isStreaming, let store else { return }

        let aiConfig = AIConfig.shared
        let catalog = AIModelCatalog.shared
        let resolvedProvider: any AIProvider
        let resolvedEndpoint: AIProviderEndpoint
        let modelOption: AIModelOption

        if let active = catalog.activeSelection() {
            resolvedProvider = active.provider
            resolvedEndpoint = active.endpoint
            modelOption = active.model
        } else {
            if !catalog.hasAnyConfiguredProvider() {
                let fallbackProvider = AIProviderRegistry.provider(id: aiConfig.providerID)
                draft.errorMessage = fallbackProvider.isCustom
                    ? "请先在设置中配置自定义提供商的 Base URL"
                    : "请先在设置中配置 \(fallbackProvider.name) API Key"
            } else if !catalog.hasAnyActiveProvider() {
                draft.errorMessage = "请先在设置中启用至少一个提供商"
            } else {
                draft.errorMessage = "尚未勾选或获取到可用模型，请在设置中配置模型"
            }
            draft.needsModelConfiguration = true
            return
        }

        let storageKey = resolvedProvider.storageKey(for: resolvedEndpoint)
        let apiKey = KeychainStore.ai.string(for: storageKey) ?? ""
        if resolvedProvider.requiresAPIKey, apiKey.isEmpty {
            draft.errorMessage = "请先在设置中配置 \(resolvedProvider.name) API Key"
            return
        }

        let quote = draft.quote
        let conversation: AIConversation
        if let existing = currentConversation {
            conversation = existing
        } else {
            conversation = store.createConversation(
                anchorChapter: quote?.chapter ?? snapshot.currentChapter,
                anchorOffset: quote?.start ?? snapshot.currentOffset
            )
            selection = .conversation(conversation.id)
            currentConversation = conversation
            drafts[conversation.id] = draft
        }

        cancelTitleJob(for: conversation.id)
        let nextOrder = (messages.last?.orderIndex ?? -1) + 1
        _ = store.appendMessage(
            to: conversation,
            role: .user,
            content: text,
            quote: quote,
            orderIndex: nextOrder
        )
        if let latest = store.conversations() { conversations = latest }
        reloadMessages()

        let historySnapshot: [(AIMessage.Role, String, String?)] = messages.dropLast().map {
            ($0.role, $0.content, $0.quotedText)
        }
        let effort = modelOption.resolvedEffort(aiConfig.reasoningEffort)

        draft.begin()
        let conversationID = conversation.id
        let toolbox = idleToolbox ?? AIBookToolbox(snapshot: snapshot)
        idleToolbox = nil

        draft.task = Task { [weak self] in
            guard let self else { return }
            await self.runTurn(
                draft: draft,
                conversationID: conversationID,
                conversation: conversation,
                history: historySnapshot,
                userText: text,
                quote: quote,
                snapshot: snapshot,
                toolbox: toolbox,
                provider: resolvedProvider,
                endpoint: resolvedEndpoint,
                apiKey: apiKey,
                modelOption: modelOption,
                effort: effort,
                orderIndex: nextOrder + 1
            )
        }
    }

    private func runTurn(
        draft: Draft,
        conversationID: String,
        conversation: AIConversation,
        history: [(AIMessage.Role, String, String?)],
        userText: String,
        quote: AIQuoteAnchor?,
        snapshot: AIBookSnapshot,
        toolbox: AIBookToolbox,
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        modelOption: AIModelOption,
        effort: AIReasoningEffort?,
        orderIndex: Int
    ) async {
        await toolbox.update(snapshot)
        let includeEssays = Settings.shared.essayEnabled
        let instructions = await toolbox.instructions(includeEssays: includeEssays)
        let model = modelOption.id
        let search = provider.webSearch(forModelID: model, endpoint: endpoint)
        let toolInstructions = search == nil ? instructions : instructions + "\n" + AIBookToolbox.webSearchInstructions
        var definitions = AIBookToolbox.toolDefinitions(includeEssays: includeEssays)
        if search?.usesFunction == true { definitions.append(AIWebSearch.function) }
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

        var answer = Answer()
        do {
            for round in 0..<Self.maxToolRounds {
                try Task.checkCancellation()
                let isLastRound = round == Self.maxToolRounds - 1
                let request = AIStreamRequest(
                    provider: provider,
                    endpoint: endpoint,
                    apiKey: apiKey,
                    model: model,
                    reasoningEffort: effort,
                    instructions: isLastRound ? instructions : toolInstructions,
                    items: workingItems,
                    tools: isLastRound ? [] : definitions,
                    webSearch: isLastRound ? nil : search
                )

                let result = try await consumeStream(request, draft: draft, answer: &answer)
                guard answer.status == .completed, !result.calls.isEmpty else { break }

                workingItems.append(.assistantToolTurn(
                    content: result.content,
                    reasoning: result.reasoning,
                    replayItems: result.replayItems,
                    calls: result.calls
                ))
                let outputs = try await executeTools(result.calls, request: request, toolbox: toolbox)
                workingItems.append(contentsOf: outputs)
            }
        } catch is CancellationError {
            answer.status = .incomplete
        } catch {
            answer.failureMessage = error.localizedDescription
            answer.status = .failed
        }

        finishTurn(
            answer,
            draft: draft,
            conversationID: conversationID,
            conversation: conversation,
            toolbox: toolbox,
            provider: provider,
            endpoint: endpoint,
            apiKey: apiKey,
            modelOption: modelOption,
            bookTitle: snapshot.title,
            orderIndex: orderIndex
        )
    }

    private struct Answer {
        var reasoning = ""
        var content = ""
        var status = AIMessage.Status.completed
        var failureMessage: String?
    }

    private struct RoundResult {
        var reasoning = ""
        var content = ""
        var replayItems: [AIReplayItem] = []
        var calls: [AIToolCallRequest] = []
    }

    private func consumeStream(_ request: AIStreamRequest, draft: Draft, answer: inout Answer) async throws -> RoundResult {
        var result = RoundResult()
        defer {
            answer.reasoning += result.reasoning
            answer.content += result.content
        }

        let stream = client.stream(request)
        var pendingReasoning = ""
        var pendingContent = ""
        var flushTask: Task<Void, Never>?
        var lastFlush: ContinuousClock.Instant?

        func flushDraft() {
            guard !pendingReasoning.isEmpty || !pendingContent.isEmpty else { return }
            if !pendingReasoning.isEmpty {
                draft.reasoning += pendingReasoning
                pendingReasoning.removeAll(keepingCapacity: true)
            }
            if !pendingContent.isEmpty {
                draft.content += pendingContent
                pendingContent.removeAll(keepingCapacity: true)
            }
            lastFlush = .now
        }

        func scheduleFlush() {
            let now = ContinuousClock.now
            if let lastFlush, now - lastFlush < .milliseconds(80) {
                guard flushTask == nil else { return }
                let remaining = .milliseconds(80) - (now - lastFlush)
                flushTask = Task {
                    try? await Task.sleep(for: remaining)
                    flushTask = nil
                    flushDraft()
                }
            } else {
                flushTask?.cancel()
                flushTask = nil
                flushDraft()
            }
        }

        var streamError: String?
        var receivedCompleted = false
        var iterationError: Error?
        do {
            for try await event in stream {
                try Task.checkCancellation()
                switch event {
                case .reasoningDelta(let delta):
                    result.reasoning += delta
                    pendingReasoning += delta
                    scheduleFlush()
                case .replayItem(let item):
                    result.replayItems.append(item)
                case .textDelta(let delta):
                    result.content += delta
                    pendingContent += delta
                    scheduleFlush()
                case .toolCall(let call):
                    result.calls.append(call)
                case .completed:
                    receivedCompleted = true
                case .incomplete(let reason):
                    answer.status = .incomplete
                    if let reason, !reason.isEmpty {
                        answer.failureMessage = "回答已达到长度上限"
                    }
                case .failed(let message):
                    streamError = message
                }
            }
        } catch {
            iterationError = error
        }
        flushTask?.cancel()
        flushTask = nil
        flushDraft()

        if let iterationError { throw iterationError }
        if let streamError {
            answer.failureMessage = streamError
            answer.status = .failed
        } else if !receivedCompleted, answer.status == .completed {
            answer.status = .incomplete
            answer.failureMessage = "连接中断，回答未完成"
        }
        return result
    }

    private func executeTools(
        _ calls: [AIToolCallRequest],
        request: AIStreamRequest,
        toolbox: AIBookToolbox
    ) async throws -> [AIRequestItem] {
        try await withThrowingTaskGroup(of: (Int, AIRequestItem).self) { group in
            for (index, call) in calls.enumerated() {
                group.addTask { [client] in
                    let output: String
                    if request.webSearch?.usesFunction == true, call.name == AIWebSearch.function.name {
                        output = try await client.search(call.arguments, request: request)
                    } else {
                        output = await toolbox.execute(name: call.name, arguments: call.arguments)
                    }
                    return (index, .functionCallOutput(callID: call.callID, output: output))
                }
            }
            var collected: [(Int, AIRequestItem)] = []
            for try await result in group {
                collected.append(result)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func finishTurn(
        _ answer: Answer,
        draft: Draft,
        conversationID: String,
        conversation: AIConversation,
        toolbox: AIBookToolbox,
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        modelOption: AIModelOption,
        bookTitle: String,
        orderIndex: Int
    ) {
        guard drafts[conversationID] === draft, let store else { return }
        guard conversation.modelContext != nil, !conversation.isDeleted else {
            draft.reset()
            refreshFromStore()
            return
        }
        idleToolbox = toolbox
        draft.errorMessage = answer.failureMessage

        if !answer.content.isEmpty || !answer.reasoning.isEmpty {
            _ = store.appendMessage(
                id: draft.id,
                to: conversation,
                role: .assistant,
                content: answer.content,
                reasoning: answer.reasoning,
                model: modelOption.id,
                status: answer.status,
                orderIndex: orderIndex
            )
        }

        if answer.status == .completed, !answer.content.isEmpty {
            scheduleTitleUpdateIfNeeded(
                for: conversation,
                answer: answer,
                bookTitle: bookTitle,
                provider: provider,
                endpoint: endpoint,
                apiKey: apiKey,
                modelOption: modelOption
            )
        }

        draft.reset()
        if let latest = store.conversations() { conversations = latest }
        if self.draft === draft { reloadMessages() }
    }

    private func scheduleTitleUpdateIfNeeded(
        for conversation: AIConversation,
        answer: Answer,
        bookTitle: String,
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        modelOption: AIModelOption
    ) {
        guard let store, conversation.modelContext != nil, !conversation.isDeleted else { return }
        let conversationID = conversation.id
        let userMessages = store.messages(in: conversationID).filter { $0.role == .user }
        let userCount = userMessages.count
        let currentQuoteChapter = userMessages.last?.anchorChapter
        guard AITitleGenerator.shouldGenerate(
            lastMessageCount: conversation.titleMessageCount,
            lastAnchorChapter: conversation.titleAnchorChapter,
            currentUserMessageCount: userCount,
            currentQuoteChapter: currentQuoteChapter
        ) else { return }

        let existingAITitle = conversation.titleMessageCount > 0 && !conversation.title.isEmpty ? conversation.title : nil
        let context = AITitleGenerator.Context(
            bookTitle: bookTitle,
            currentTitle: existingAITitle,
            userTurnCount: userCount,
            firstAssistantReply: userCount == 1 ? answer.content : nil
        ) { index in
            let message = userMessages[index]
            return .init(text: message.content, quote: message.quotedText)
        }
        let request = AITitleGenerator.makeRequest(
            context: context,
            provider: provider,
            endpoint: endpoint,
            apiKey: apiKey,
            model: modelOption
        )

        cancelTitleJob(for: conversationID)
        titleRevision += 1
        let revision = titleRevision
        let anchorChapter = currentQuoteChapter ?? conversation.titleAnchorChapter
        let isRevision = existingAITitle != nil
        let task = Task { [weak self, client] in
            if isRevision {
                try? await Task.sleep(for: .seconds(2))
            }
            guard !Task.isCancelled else { return }
            let outcome = await AITitleGenerator.generate(
                request: request,
                currentTitle: existingAITitle,
                client: client
            )
            guard let self, self.titleJobs[conversationID]?.revision == revision else { return }
            self.titleJobs.removeValue(forKey: conversationID)
            guard let outcome, let store = self.store, conversation.modelContext != nil, !conversation.isDeleted else {
                return
            }
            switch outcome {
            case .title(let newTitle):
                store.updateTitle(newTitle, messageCount: userCount, anchorChapter: anchorChapter, for: conversation)
            case .keep:
                store.recordTitleCheck(messageCount: userCount, anchorChapter: anchorChapter, for: conversation)
            }
        }
        titleJobs[conversationID] = (revision, task)
    }

    private func reloadMessages() {
        guard let store, let currentConversation else {
            messages = []
            return
        }
        messages = store.messages(in: currentConversation.id)
    }
}
