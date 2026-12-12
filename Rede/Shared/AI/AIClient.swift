import Foundation
import OpenAI

nonisolated struct AIToolCallRequest: Sendable, Hashable {
    let id: String
    let callID: String
    let name: String
    let arguments: String
}

nonisolated enum AIStreamEvent: Sendable {
    case reasoningDelta(String)
    case textDelta(String)
    case toolCall(AIToolCallRequest)
    case completed
    case incomplete(String?)
    case failed(String)
}

nonisolated enum AIRequestItem: Sendable {
    case user(String)
    case assistant(String)
    case functionCall(AIToolCallRequest)
    case functionCallOutput(callID: String, output: String)
}

nonisolated struct AIConnectionCheckResult: Sendable {
    let latencyMs: Int
    let model: String
}

nonisolated struct AIStreamRequest: Sendable {
    let provider: AIProviderProfile
    let apiKey: String
    let model: String
    let reasoningEffort: AIReasoningEffort?
    let instructions: String
    let items: [AIRequestItem]
    let tools: [Tool]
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
    func testConnection(provider: AIProviderProfile, apiKey: String, model: String) async throws -> AIConnectionCheckResult
    func fetchModels(provider: AIProviderProfile, apiKey: String) async throws -> [AIModelOption]
}

nonisolated final class ResponsesAPIClient: AIStreamingClient, @unchecked Sendable {
    static let shared = ResponsesAPIClient()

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
                let inputItems = request.items.map(Self.makeInputItem)
                let query = CreateModelResponseQuery(
                    input: .inputItemList(inputItems),
                    model: request.model,
                    instructions: request.instructions,
                    parallelToolCalls: true,
                    reasoning: Self.makeReasoning(request.reasoningEffort),
                    store: false,
                    stream: true,
                    tools: request.tools.isEmpty ? nil : request.tools
                )
                let urlRequest = try Self.makeURLRequest(
                    provider: request.provider,
                    apiKey: request.apiKey,
                    body: query,
                    timeout: 180
                )
                let delegate = SSEStreamDelegate(continuation: continuation)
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

    func testConnection(provider: AIProviderProfile, apiKey: String, model: String) async throws -> AIConnectionCheckResult {
        let clock = ContinuousClock()
        let start = clock.now
        let query = CreateModelResponseQuery(
            input: .textInput("ping"),
            model: model,
            maxOutputTokens: 16,
            store: false,
            stream: false
        )
        let urlRequest = try Self.makeURLRequest(
            provider: provider,
            apiKey: apiKey,
            body: query,
            timeout: 30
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
        let elapsed = start.duration(to: clock.now)
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        let resolvedModel: String
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let m = json["model"] as? String, !m.isEmpty {
            resolvedModel = m
        } else {
            resolvedModel = model
        }
        return AIConnectionCheckResult(latencyMs: max(1, ms), model: resolvedModel)
    }

    func fetchModels(provider: AIProviderProfile, apiKey: String) async throws -> [AIModelOption] {
        var components = URLComponents()
        components.scheme = provider.scheme
        components.host = provider.host
        if !((provider.scheme == "https" && provider.port == 443) || (provider.scheme == "http" && provider.port == 80)) {
            components.port = provider.port
        }
        let trimmedBase = provider.basePath.hasSuffix("/") ? String(provider.basePath.dropLast()) : provider.basePath
        components.path = "\(trimmedBase)/models"
        guard let url = components.url else {
            throw AIClientError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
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
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            throw AIClientError.invalidResponse
        }
        return list.compactMap { item -> AIModelOption? in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            let contextWindow = item["context_window"] as? Int
            let maxOutputTokens = item["max_output_tokens"] as? Int
            let (efforts, defaultEffort) = provider.reasoningEfforts(forModelID: id)
            return AIModelOption(
                id: id,
                name: name,
                contextWindow: contextWindow,
                maxOutputTokens: maxOutputTokens,
                reasoningEfforts: efforts,
                defaultReasoningEffort: defaultEffort
            )
        }
    }

    private static func makeURLRequest(
        provider: AIProviderProfile,
        apiKey: String,
        body: CreateModelResponseQuery,
        timeout: TimeInterval
    ) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = provider.scheme
        components.host = provider.host
        if !((provider.scheme == "https" && provider.port == 443) || (provider.scheme == "http" && provider.port == 80)) {
            components.port = provider.port
        }
        let trimmedBase = provider.basePath.hasSuffix("/") ? String(provider.basePath.dropLast()) : provider.basePath
        components.path = "\(trimmedBase)/responses"
        guard let url = components.url else {
            throw AIClientError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    fileprivate static func parseStreamEvent(_ payload: String) -> AIStreamEvent? {
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return nil
        }

        switch type {
        case "response.reasoning_text.delta", "response.reasoning_summary_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                return .reasoningDelta(delta)
            }
            return nil
        case "response.output_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                return .textDelta(delta)
            }
            return nil
        case "response.output_item.done":
            if let item = json["item"] as? [String: Any],
               (item["type"] as? String) == "function_call",
               let callID = item["call_id"] as? String,
               let name = item["name"] as? String {
                let id = (item["id"] as? String) ?? callID
                let arguments = (item["arguments"] as? String) ?? "{}"
                return .toolCall(AIToolCallRequest(id: id, callID: callID, name: name, arguments: arguments))
            }
            return nil
        case "response.completed":
            return .completed
        case "response.incomplete":
            let response = json["response"] as? [String: Any]
            let details = response?["incomplete_details"] as? [String: Any]
            return .incomplete(details?["reason"] as? String)
        case "response.failed":
            let response = json["response"] as? [String: Any]
            let error = response?["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? "请求失败"
            return .failed(message)
        case "error":
            let message = (json["message"] as? String)
                ?? ((json["error"] as? [String: Any])?["message"] as? String)
                ?? "请求失败"
            return .failed(message)
        default:
            return nil
        }
    }

    fileprivate static func extractErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let msg = error["message"] as? String, !msg.isEmpty {
                return msg
            }
            if let msg = json["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw?.isEmpty == false ? raw : nil
    }

    private static func makeInputItem(_ item: AIRequestItem) -> InputItem {
        switch item {
        case .user(let text):
            return .inputMessage(EasyInputMessage(role: .user, content: .textInput(text)))
        case .assistant(let text):
            return .inputMessage(EasyInputMessage(role: .assistant, content: .textInput(text)))
        case .functionCall(let call):
            return .item(.functionToolCall(Components.Schemas.FunctionToolCall(
                id: call.id,
                _type: .functionCall,
                callId: call.callID,
                name: call.name,
                arguments: call.arguments,
                status: .completed
            )))
        case .functionCallOutput(let callID, let output):
            return .item(.functionCallOutputItemParam(Components.Schemas.FunctionCallOutputItemParam(
                callId: callID,
                _type: .functionCallOutput,
                output: .case1(output)
            )))
        }
    }

    private static func makeReasoning(_ effort: AIReasoningEffort?) -> Components.Schemas.Reasoning? {
        guard let effort else { return nil }
        guard let mapped = Components.Schemas.ReasoningEffort(rawValue: effort.rawValue) else {
            return nil
        }
        return Components.Schemas.Reasoning(effort: mapped)
    }
}

private nonisolated final class SSEStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    private var statusCode: Int = 200
    private var errorBuffer = Data()
    private var lineBuffer = Data()
    private var dataLines: [String] = []
    private var finished = false

    init(continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) {
        self.continuation = continuation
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
            let msg = ResponsesAPIClient.extractErrorMessage(from: errorBuffer)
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
        if let event = ResponsesAPIClient.parseStreamEvent(payload) {
            continuation.yield(event)
        }
    }
}
