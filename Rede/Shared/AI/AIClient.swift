import Foundation

nonisolated struct AIToolCallRequest: Sendable, Hashable {
    let id: String
    let callID: String
    let name: String
    let arguments: String
}

nonisolated enum AIStreamEvent: Sendable {
    case reasoningDelta(String)
    case reasoningItemJSON(String)
    case textDelta(String)
    case toolCall(AIToolCallRequest)
    case completed
    case incomplete(String?)
    case failed(String)
}

nonisolated enum AIRequestItem: Sendable {
    case user(String)
    case assistant(String)
    case assistantToolTurn(content: String, reasoning: String, rawReasoningItems: [String], calls: [AIToolCallRequest])
    case functionCallOutput(callID: String, output: String)
}

nonisolated struct AIConnectionCheckResult: Sendable {
    let latencyMs: Int
    let model: String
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
    func testConnection(provider: any AIProvider, endpoint: AIProviderEndpoint, apiKey: String, model: String) async throws -> AIConnectionCheckResult
    func fetchModels(provider: any AIProvider, endpoint: AIProviderEndpoint, apiKey: String) async throws -> [AIModelOption]
}

private nonisolated protocol AISSEParser: AnyObject, Sendable {
    func parse(payload: String) -> [AIStreamEvent]
    func finish(sawDone: Bool) -> [AIStreamEvent]
}

nonisolated final class AIClient: AIStreamingClient, @unchecked Sendable {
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
                let urlRequest: URLRequest
                let parser: any AISSEParser
                switch request.endpoint.wireProtocol {
                case .responses:
                    urlRequest = try ResponsesWireAdapter.makeStreamRequest(request)
                    parser = ResponsesSSEParser()
                case .chatCompletions:
                    urlRequest = try ChatCompletionsWireAdapter.makeStreamRequest(request)
                    parser = ChatCompletionsSSEParser()
                }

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
    ) async throws -> AIConnectionCheckResult {
        let clock = ContinuousClock()
        let start = clock.now
        let urlRequest: URLRequest
        switch endpoint.wireProtocol {
        case .responses:
            urlRequest = try ResponsesWireAdapter.makeConnectionTestRequest(
                provider: provider,
                endpoint: endpoint,
                apiKey: apiKey,
                model: model
            )
        case .chatCompletions:
            urlRequest = try ChatCompletionsWireAdapter.makeConnectionTestRequest(
                provider: provider,
                endpoint: endpoint,
                apiKey: apiKey,
                model: model
            )
        }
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

    fileprivate static func makePostRequest(
        url: URL?,
        provider: any AIProvider,
        apiKey: String,
        payload: [String: Any],
        timeout: TimeInterval,
        acceptStream: Bool
    ) throws -> URLRequest {
        guard let url else {
            throw AIClientError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(acceptStream ? "text/event-stream, application/json" : "application/json", forHTTPHeaderField: "Accept")
        for (header, value) in provider.extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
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
}

private nonisolated enum ResponsesWireAdapter {
    static func makeStreamRequest(_ request: AIStreamRequest) throws -> URLRequest {
        var inputItems: [[String: Any]] = []
        for item in request.items {
            switch item {
            case .user(let text):
                inputItems.append([
                    "type": "message",
                    "role": "user",
                    "content": text,
                ])
            case .assistant(let text):
                inputItems.append([
                    "type": "message",
                    "role": "assistant",
                    "content": text,
                ])
            case .assistantToolTurn(_, _, let rawReasoningItems, let calls):
                for raw in rawReasoningItems {
                    if let data = raw.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        inputItems.append(obj)
                    }
                }
                for call in calls {
                    inputItems.append([
                        "type": "function_call",
                        "id": call.id,
                        "call_id": call.callID,
                        "name": call.name,
                        "arguments": call.arguments,
                        "status": "completed",
                    ])
                }
            case .functionCallOutput(let callID, let output):
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": callID,
                    "output": output,
                ])
            }
        }

        var payload: [String: Any] = [
            "model": request.model,
            "input": inputItems,
            "instructions": request.instructions,
            "store": false,
            "stream": true,
        ]

        if let effort = request.reasoningEffort,
           let wireValue = request.provider.wireEffortValue(for: effort, modelID: request.model, endpoint: request.endpoint) {
            payload["reasoning"] = ["effort": wireValue]
        }

        if !request.tools.isEmpty {
            payload["parallel_tool_calls"] = true
            payload["tools"] = request.tools.map { tool -> [String: Any] in
                [
                    "type": "function",
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": tool.parameters.rawValue,
                    "strict": false,
                ]
            }
        }

        request.provider.customizeRequestPayload(&payload, request: request)

        return try AIClient.makePostRequest(
            url: request.endpoint.resolvedURL(path: request.endpoint.responsesPath),
            provider: request.provider,
            apiKey: request.apiKey,
            payload: payload,
            timeout: 180,
            acceptStream: true
        )
    }

    static func makeConnectionTestRequest(
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        model: String
    ) throws -> URLRequest {
        let payload: [String: Any] = [
            "model": model,
            "input": "ping",
            "max_output_tokens": 16,
            "store": false,
            "stream": false,
        ]
        return try AIClient.makePostRequest(
            url: endpoint.resolvedURL(path: endpoint.responsesPath),
            provider: provider,
            apiKey: apiKey,
            payload: payload,
            timeout: 30,
            acceptStream: false
        )
    }
}

private nonisolated final class ResponsesSSEParser: AISSEParser, @unchecked Sendable {
    func parse(payload: String) -> [AIStreamEvent] {
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return []
        }

        switch type {
        case "response.reasoning_text.delta", "response.reasoning_summary_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                return [.reasoningDelta(delta)]
            }
            return []
        case "response.output_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                return [.textDelta(delta)]
            }
            return []
        case "response.output_item.done":
            guard let item = json["item"] as? [String: Any],
                  let itemType = item["type"] as? String else {
                return []
            }
            if itemType == "function_call",
               let callID = item["call_id"] as? String,
               let name = item["name"] as? String {
                let id = (item["id"] as? String) ?? callID
                let arguments = (item["arguments"] as? String) ?? "{}"
                return [.toolCall(AIToolCallRequest(id: id, callID: callID, name: name, arguments: arguments))]
            }
            if itemType == "reasoning",
               let itemData = try? JSONSerialization.data(withJSONObject: item),
               let itemJSON = String(data: itemData, encoding: .utf8) {
                return [.reasoningItemJSON(itemJSON)]
            }
            return []
        case "response.completed":
            return [.completed]
        case "response.incomplete":
            let response = json["response"] as? [String: Any]
            let details = response?["incomplete_details"] as? [String: Any]
            return [.incomplete(details?["reason"] as? String)]
        case "response.failed":
            let response = json["response"] as? [String: Any]
            let error = response?["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? "请求失败"
            return [.failed(message)]
        case "error":
            let message = (json["message"] as? String)
                ?? ((json["error"] as? [String: Any])?["message"] as? String)
                ?? "请求失败"
            return [.failed(message)]
        default:
            return []
        }
    }

    func finish(sawDone: Bool) -> [AIStreamEvent] {
        []
    }
}

private nonisolated enum ChatCompletionsWireAdapter {
    static func makeStreamRequest(_ request: AIStreamRequest) throws -> URLRequest {
        var messages: [[String: Any]] = []
        if !request.instructions.isEmpty {
            messages.append([
                "role": "system",
                "content": request.instructions,
            ])
        }

        for item in request.items {
            switch item {
            case .user(let text):
                messages.append([
                    "role": "user",
                    "content": text,
                ])
            case .assistant(let text):
                messages.append([
                    "role": "assistant",
                    "content": text,
                ])
            case .assistantToolTurn(let content, let reasoning, _, let calls):
                var msg: [String: Any] = [
                    "role": "assistant",
                    "content": content,
                    "tool_calls": calls.map { call -> [String: Any] in
                        [
                            "id": call.callID,
                            "type": "function",
                            "function": [
                                "name": call.name,
                                "arguments": call.arguments,
                            ],
                        ]
                    },
                ]
                if !reasoning.isEmpty {
                    msg["reasoning_content"] = reasoning
                }
                messages.append(msg)
            case .functionCallOutput(let callID, let output):
                messages.append([
                    "role": "tool",
                    "tool_call_id": callID,
                    "content": output,
                ])
            }
        }

        var payload: [String: Any] = [
            "model": request.model,
            "messages": messages,
            "stream": true,
        ]

        if let effort = request.reasoningEffort,
           let wireValue = request.provider.wireEffortValue(for: effort, modelID: request.model, endpoint: request.endpoint) {
            payload["reasoning_effort"] = wireValue
        }

        if !request.tools.isEmpty {
            payload["tools"] = request.tools.map { tool -> [String: Any] in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parameters.rawValue,
                    ],
                ]
            }
        }

        request.provider.customizeRequestPayload(&payload, request: request)

        return try AIClient.makePostRequest(
            url: request.endpoint.resolvedURL(path: request.endpoint.chatCompletionsPath),
            provider: request.provider,
            apiKey: request.apiKey,
            payload: payload,
            timeout: 180,
            acceptStream: true
        )
    }

    static func makeConnectionTestRequest(
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        apiKey: String,
        model: String
    ) throws -> URLRequest {
        let payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "user", "content": "ping"]
            ],
            "max_tokens": 16,
            "stream": false,
        ]
        return try AIClient.makePostRequest(
            url: endpoint.resolvedURL(path: endpoint.chatCompletionsPath),
            provider: provider,
            apiKey: apiKey,
            payload: payload,
            timeout: 30,
            acceptStream: false
        )
    }
}

private nonisolated final class ChatCompletionsSSEParser: AISSEParser, @unchecked Sendable {
    private struct PendingCall {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    private var pendingCalls: [Int: PendingCall] = [:]
    private var emittedTerminal = false

    func parse(payload: String) -> [AIStreamEvent] {
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        if let error = json["error"] as? [String: Any] {
            let message = (error["message"] as? String) ?? "请求失败"
            emittedTerminal = true
            return [.failed(message)]
        }

        guard let choices = json["choices"] as? [[String: Any]],
              let choice = choices.first else {
            return []
        }

        var events: [AIStreamEvent] = []

        if let delta = choice["delta"] as? [String: Any] {
            if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
               !reasoning.isEmpty {
                events.append(.reasoningDelta(reasoning))
            }
            if let content = delta["content"] as? String, !content.isEmpty {
                events.append(.textDelta(content))
            }
            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                for call in toolCalls {
                    let index = (call["index"] as? Int) ?? 0
                    var entry = pendingCalls[index] ?? PendingCall()
                    if let id = call["id"] as? String, !id.isEmpty {
                        entry.id = id
                    }
                    if let fn = call["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            entry.name += name
                        }
                        if let args = fn["arguments"] as? String, !args.isEmpty {
                            entry.arguments += args
                        }
                    }
                    pendingCalls[index] = entry
                }
            }
        }

        if let finishReason = choice["finish_reason"] as? String, !finishReason.isEmpty {
            switch finishReason {
            case "tool_calls", "function_call":
                events.append(contentsOf: drainToolCalls())
                events.append(.completed)
                emittedTerminal = true
            case "stop":
                events.append(contentsOf: drainToolCalls())
                events.append(.completed)
                emittedTerminal = true
            default:
                events.append(contentsOf: drainToolCalls())
                events.append(.incomplete(finishReason))
                emittedTerminal = true
            }
        }

        return events
    }

    func finish(sawDone: Bool) -> [AIStreamEvent] {
        var events = drainToolCalls()
        if sawDone, !emittedTerminal {
            emittedTerminal = true
            events.append(.completed)
        }
        return events
    }

    private func drainToolCalls() -> [AIStreamEvent] {
        guard !pendingCalls.isEmpty else { return [] }
        let sorted = pendingCalls.sorted { $0.key < $1.key }
        pendingCalls.removeAll()
        return sorted.compactMap { idx, entry in
            guard !entry.name.isEmpty else { return nil }
            let callID = entry.id.isEmpty ? "call_\(idx)" : entry.id
            let args = entry.arguments.isEmpty ? "{}" : entry.arguments
            return .toolCall(AIToolCallRequest(id: callID, callID: callID, name: entry.name, arguments: args))
        }
    }
}

private nonisolated final class SSEStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    private let parser: any AISSEParser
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
