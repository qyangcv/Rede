import Foundation

nonisolated struct AIToolCallRequest: Sendable, Hashable {
    let id: String
    let callID: String
    let name: String
    let arguments: String
}

typealias AIReasoningItem = [String: AIJSONValue]

nonisolated enum AIStreamEvent: Sendable {
    case reasoningDelta(String)
    case reasoningItem(AIReasoningItem)
    case textDelta(String)
    case toolCall(AIToolCallRequest)
    case completed
    case incomplete(String?)
    case failed(String)
}

nonisolated enum AIRequestItem: Sendable {
    case user(String)
    case assistant(String)
    case assistantToolTurn(content: String, reasoning: String, reasoningItems: [AIReasoningItem], calls: [AIToolCallRequest])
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

    var reasoning: AIReasoningParameters? {
        reasoningEffort.map { provider.reasoningParameters(for: $0, endpoint: endpoint) }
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
}

nonisolated protocol AISSEParser: Sendable {
    mutating func parse(payload: String) -> [AIStreamEvent]
    mutating func finish(sawDone: Bool) -> [AIStreamEvent]
}

nonisolated final class AIClient: AIStreamingClient {
    static let shared = AIClient()

    private let session: URLSession
    private let streamQueue: OperationQueue

    init(session: URLSession? = nil) {
        let queue = OperationQueue()
        queue.name = "dev.qyang.Rede.ai.stream"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        self.streamQueue = queue

        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 900
            self.session = URLSession(configuration: config)
        }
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
                    endpoint: request.endpoint,
                    provider: request.provider,
                    apiKey: request.apiKey,
                    payload: body,
                    acceptStream: true
                )
                let delegate = SSEStreamDelegate(continuation: continuation, parser: parser)
                let config = URLSessionConfiguration.default
                config.timeoutIntervalForRequest = 180
                config.timeoutIntervalForResource = 900
                let streamSession = URLSession(configuration: config, delegate: delegate, delegateQueue: streamQueue)
                let task = streamSession.dataTask(with: urlRequest)
                continuation.onTermination = { _ in
                    task.cancel()
                    streamSession.invalidateAndCancel()
                }
                task.resume()
                streamSession.finishTasksAndInvalidate()
            } catch {
                continuation.finish(throwing: error)
            }
        }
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
            endpoint: endpoint,
            provider: provider,
            apiKey: apiKey,
            payload: body,
            acceptStream: false
        )
        let (data, response) = try await session.data(for: urlRequest)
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
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AIClientError.httpError(
                statusCode: http.statusCode,
                message: Self.extractErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            )
        }
        return try provider.parseModels(from: data, endpoint: endpoint)
    }

    private static func makePostRequest(
        endpoint: AIProviderEndpoint,
        provider: any AIProvider,
        apiKey: String,
        payload: some Encodable,
        acceptStream: Bool
    ) throws -> URLRequest {
        guard let url = endpoint.resolvedRequestURL else {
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

private nonisolated final class SSEStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    private var parser: any AISSEParser
    private var statusCode: Int = 200
    private var errorBuffer = Data()
    private var lineBuffer = Data()
    private var dataLines: [String] = []
    private var finished = false

    init(continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation, parser: any AISSEParser) {
        self.continuation = continuation
        self.parser = parser
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            statusCode = http.statusCode
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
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
                if finished { return }
            } else {
                lineBuffer.append(data[cursor...])
                break
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        finished = true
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
                finished = true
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
