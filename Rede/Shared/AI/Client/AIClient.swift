import Foundation

nonisolated struct AIToolCallRequest: Sendable, Hashable {
    let id: String
    let callID: String
    let name: String
    let arguments: String
}

typealias AIReplayItem = [String: AIJSONValue]

nonisolated enum AIStreamEvent: Sendable {
    case reasoningDelta(String)
    case replayItem(AIReplayItem)
    case textDelta(String)
    case toolCall(AIToolCallRequest)
    case completed
    case incomplete(String?)
    case failed(String)
}

nonisolated enum AIRequestItem: Sendable {
    case user(String)
    case assistant(String)
    case assistantToolTurn(content: String, reasoning: String, replayItems: [AIReplayItem], calls: [AIToolCallRequest])
    case functionCallOutput(callID: String, output: String)
}

nonisolated struct AIStreamRequest: Sendable {
    let provider: any AIProvider
    let endpoint: AIProviderEndpoint
    let apiKey: String
    let model: String
    let reasoningEffort: AIReasoningEffort?
    let instructions: String
    let items: [AIRequestItem]
    let tools: [AIToolDefinition]
    let webSearch: AIWebSearch?
    let maxOutputTokens: Int?

    nonisolated init(
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        model: String,
        reasoningEffort: AIReasoningEffort?,
        instructions: String,
        items: [AIRequestItem],
        tools: [AIToolDefinition],
        webSearch: AIWebSearch?,
        maxOutputTokens: Int? = nil
    ) {
        self.provider = provider
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.instructions = instructions
        self.items = items
        self.tools = tools
        self.webSearch = webSearch
        self.maxOutputTokens = maxOutputTokens
    }

    var reasoning: AIReasoningParameters? {
        reasoningEffort.map { provider.reasoningParameters(for: $0, endpoint: endpoint) }
    }
}

extension AIWebSearch {
    nonisolated static let function = AIToolDefinition(
        name: "web_search",
        description: "搜索公开网页以核实外部事实、背景知识和最新信息。涉及时间时请写明具体日期。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object(["query": .object(["type": .string("string")])]),
            "required": .array([.string("query")]),
            "additionalProperties": .bool(false)
        ])
    )

    nonisolated var usesFunction: Bool {
        switch self {
        case .responses: false
        case .glm, .kimi: true
        }
    }
}

nonisolated enum AIClientError: LocalizedError, Sendable {
    case invalidEndpoint
    case httpError(statusCode: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "无效的 API 端点地址"
        case .httpError(let code, let message):
            return "HTTP \(code)：\(message)"
        case .invalidResponse:
            return "服务端返回了无法解析的响应"
        }
    }
}

nonisolated protocol AIStreamingClient: Sendable {
    func stream(_ request: AIStreamRequest) -> AsyncThrowingStream<AIStreamEvent, Error>
    func search(_ arguments: String, request: AIStreamRequest) async throws -> String
}

nonisolated protocol AISSEParser: Sendable {
    mutating func parse(payload: String) -> [AIStreamEvent]
    mutating func finish(sawDone: Bool) -> [AIStreamEvent]
}

nonisolated final class AIClient: AIStreamingClient {
    static let shared = AIClient()

    private let session: URLSession
    private let streamSession: URLSession
    private let streamQueue: OperationQueue
    private let streamRouter: SSEStreamRouter

    init() {
        let queue = OperationQueue()
        queue.name = "dev.qyang.Rede.ai.stream"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        let router = SSEStreamRouter()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 900
        self.streamQueue = queue
        self.streamRouter = router
        self.session = URLSession(configuration: config)
        self.streamSession = URLSession(configuration: config, delegate: router, delegateQueue: queue)
    }

    func stream(_ request: AIStreamRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            do {
                let body: any Encodable
                let parser: any AISSEParser
                switch request.endpoint.wireProtocol {
                case .responses:
                    body = ResponsesRequest(request)
                    parser = ResponsesSSEParser()
                case .chatCompletions:
                    body = ChatCompletionsRequest(request)
                    parser = ChatCompletionsSSEParser()
                }

                let urlRequest = try Self.makePostRequest(
                    url: request.endpoint.resolvedRequestURL,
                    provider: request.provider,
                    apiKey: request.apiKey,
                    payload: body,
                    acceptStream: true
                )
                let task = streamSession.dataTask(with: urlRequest)
                let taskID = task.taskIdentifier
                let state = SSEStreamState(continuation: continuation, parser: parser)
                streamRouter.start(task: task, id: taskID, state: state, on: streamQueue)
                continuation.onTermination = { [streamRouter, streamQueue] _ in
                    task.cancel()
                    streamRouter.remove(id: taskID, on: streamQueue)
                }
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    func search(_ arguments: String, request: AIStreamRequest) async throws -> String {
        struct Arguments: Decodable { let query: String }
        let query = try JSONDecoder().decode(Arguments.self, from: Data(arguments.utf8)).query
        let path: String
        let payload: [String: AIJSONValue]
        let resultKey: String
        switch request.webSearch {
        case .glm(let engine):
            path = "web_search"
            payload = ["search_engine": .string(engine), "search_query": .string(query), "count": .number(5)]
            resultKey = "search_result"
        case .kimi:
            path = "tools/search"
            payload = ["text_query": .string(query), "limit": .number(5)]
            resultKey = "search_results"
        default:
            throw AIClientError.invalidEndpoint
        }
        let urlRequest = try Self.makePostRequest(
            url: request.endpoint.resolvedURL(path: path),
            provider: request.provider,
            apiKey: request.apiKey,
            payload: payload,
            acceptStream: false
        )
        let (data, response) = try await session.data(for: urlRequest)
        try Self.validate(data, response)
        let body = try JSONDecoder().decode([String: AIJSONValue].self, from: data)
        guard case .array(let results) = body[resultKey] else { throw AIClientError.invalidResponse }
        return String(decoding: try JSONEncoder().encode(results), as: UTF8.self)
    }

    func testConnection(
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        model: String
    ) async throws {
        let body: any Encodable = switch endpoint.wireProtocol {
        case .responses: ResponsesRequest(ping: model)
        case .chatCompletions: ChatCompletionsRequest(ping: model)
        }
        let urlRequest = try Self.makePostRequest(
            url: endpoint.resolvedRequestURL,
            provider: provider,
            apiKey: apiKey,
            payload: body,
            acceptStream: false
        )
        let (data, response) = try await session.data(for: urlRequest)
        try Self.validate(data, response)
    }

    func fetchModels(
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String
    ) async throws -> [AIModelOption] {
        guard let url = endpoint.resolvedModelsURL else {
            throw AIClientError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (header, value) in provider.extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        let (data, response) = try await session.data(for: request)
        try Self.validate(data, response)
        return try provider.parseModels(from: data, endpoint: endpoint)
    }

    private static func validate(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AIClientError.httpError(
                statusCode: http.statusCode,
                message: Self.extractErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            )
        }
    }

    private static func makePostRequest(
        url: URL?,
        provider: any AIProvider,
        apiKey: String,
        payload: some Encodable,
        acceptStream: Bool
    ) throws -> URLRequest {
        guard let url else {
            throw AIClientError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = acceptStream ? 180 : 30
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(acceptStream ? "text/event-stream, application/json" : "application/json", forHTTPHeaderField: "Accept")
        for (header, value) in provider.extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }

    fileprivate static func extractErrorMessage(from data: Data) -> String? {
        if let failure = try? JSONDecoder().decode(AIErrorResponse.self, from: data) {
            if let message = failure.error?.message, !message.isEmpty { return message }
            if let message = failure.message, !message.isEmpty { return message }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw?.isEmpty == false ? raw : nil
    }
}

nonisolated struct AIErrorResponse: Decodable {
    struct Detail: Decodable {
        let message: String?
    }

    let error: Detail?
    let message: String?
}

private nonisolated final class SSEStreamRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var tasks: [Int: SSEStreamState] = [:]

    func start(task: URLSessionDataTask, id: Int, state: SSEStreamState, on queue: OperationQueue) {
        queue.addOperation {
            self.tasks[id] = state
            task.resume()
        }
    }

    func remove(id: Int, on queue: OperationQueue) {
        queue.addOperation {
            self.tasks.removeValue(forKey: id)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            tasks[dataTask.taskIdentifier]?.receive(statusCode: http.statusCode)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let state = tasks[dataTask.taskIdentifier] else { return }
        state.receive(data: data)
        if state.isFinished {
            tasks.removeValue(forKey: dataTask.taskIdentifier)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let state = tasks.removeValue(forKey: task.taskIdentifier) else { return }
        state.complete(error: error)
    }
}

private nonisolated final class SSEStreamState: @unchecked Sendable {
    private let continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    private var parser: any AISSEParser
    private var statusCode: Int = 200
    private var errorBuffer = Data()
    private var lineBuffer = Data()
    private var dataLines: [String] = []
    private(set) var isFinished = false

    init(continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation, parser: any AISSEParser) {
        self.continuation = continuation
        self.parser = parser
    }

    func receive(statusCode: Int) {
        self.statusCode = statusCode
    }

    func receive(data: Data) {
        guard !isFinished else { return }
        if !(200..<300).contains(statusCode) {
            if errorBuffer.count < 65536 {
                errorBuffer.append(data)
            }
            return
        }

        var cursor = data.startIndex
        while cursor < data.endIndex {
            if let newline = data[cursor...].firstIndex(of: 0x0A) {
                lineBuffer.append(data[cursor..<newline])
                if lineBuffer.last == 0x0D {
                    lineBuffer.removeLast()
                }
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                processLine(line)
                cursor = data.index(after: newline)
                if isFinished { return }
            } else {
                lineBuffer.append(data[cursor...])
                break
            }
        }
    }

    func complete(error: Error?) {
        guard !isFinished else { return }
        isFinished = true
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                continuation.finish()
            } else {
                continuation.finish(throwing: error)
            }
            return
        }
        if !(200..<300).contains(statusCode) {
            let msg = AIClient.extractErrorMessage(from: errorBuffer)
                ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
            continuation.finish(throwing: AIClientError.httpError(statusCode: statusCode, message: msg))
            return
        }
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll()
            processLine(line)
        }
        flushEvent()
        for event in parser.finish(sawDone: false) {
            continuation.yield(event)
        }
        continuation.finish()
    }

    private func processLine(_ line: String) {
        if line.isEmpty {
            flushEvent()
            return
        }
        if line.hasPrefix("data:") {
            var value = String(line.dropFirst(5))
            if value.hasPrefix(" ") {
                value.removeFirst()
            }
            if value == "[DONE]" {
                flushEvent()
                for event in parser.finish(sawDone: true) {
                    continuation.yield(event)
                }
                isFinished = true
                continuation.finish()
                return
            }
            dataLines.append(value)
        }
    }

    private func flushEvent() {
        guard !dataLines.isEmpty else { return }
        let payload = dataLines.joined(separator: "\n")
        dataLines.removeAll(keepingCapacity: true)
        for event in parser.parse(payload: payload) {
            continuation.yield(event)
        }
    }
}
