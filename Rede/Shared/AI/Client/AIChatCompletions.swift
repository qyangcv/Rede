import Foundation

nonisolated struct ChatCompletionsRequest: Encodable {
    private struct Function<Value: Encodable>: Encodable {
        let type = "function"
        let id: String?
        let function: Value
    }

    private struct Call: Encodable {
        let name: String
        let arguments: String
    }

    private struct Message: Encodable {
        enum Role: String, Encodable {
            case system, user, assistant, tool
        }

        let role: Role
        let content: String
        var toolCalls: [Function<Call>]?
        var reasoningContent: String?
        var toolCallID: String?

        enum CodingKeys: String, CodingKey {
            case role, content
            case toolCalls = "tool_calls"
            case reasoningContent = "reasoning_content"
            case toolCallID = "tool_call_id"
        }
    }

    private let model: String
    private let stream: Bool
    private let messages: [Message]
    private var maxTokens: Int?
    private var tools: [Function<AIToolDefinition>]?
    private var reasoningEffort: AIReasoningEffort?
    private var thinking: AIReasoningParameters.Thinking?

    private enum CodingKeys: String, CodingKey {
        case model, stream, messages, tools, thinking
        case maxTokens = "max_tokens"
        case reasoningEffort = "reasoning_effort"
    }

    init(ping model: String) {
        self.model = model
        stream = false
        messages = [Message(role: .user, content: "ping")]
        maxTokens = 16
    }

    init(_ request: AIStreamRequest) {
        model = request.model
        stream = true
        maxTokens = request.maxOutputTokens
        let reasoning = request.reasoning
        reasoningEffort = reasoning?.effort
        thinking = reasoning?.thinking
        if !request.tools.isEmpty {
            tools = request.tools.map { Function(id: nil, function: $0) }
        }

        var messages: [Message] = []
        if !request.instructions.isEmpty {
            messages.append(Message(role: .system, content: request.instructions))
        }
        for item in request.items {
            switch item {
            case .user(let text):
                messages.append(Message(role: .user, content: text))
            case .assistant(let text):
                messages.append(Message(role: .assistant, content: text))
            case .assistantToolTurn(let content, let reasoning, _, let calls):
                let toolCalls = calls.map { call in
                    Function(id: call.callID, function: Call(name: call.name, arguments: call.arguments))
                }
                messages.append(Message(
                    role: .assistant,
                    content: content,
                    toolCalls: toolCalls,
                    reasoningContent: reasoning.isEmpty ? nil : reasoning
                ))
            case .functionCallOutput(let callID, let output):
                messages.append(Message(role: .tool, content: output, toolCallID: callID))
            }
        }
        self.messages = messages
    }
}

nonisolated struct ChatCompletionsSSEParser: AISSEParser {
    private struct Chunk: Decodable {
        struct Choice: Decodable {
            let delta: Delta?
            let finishReason: String?
        }

        struct Delta: Decodable {
            let reasoningContent: String?
            let reasoning: String?
            let content: String?
            let toolCalls: [ToolCall]?
        }

        struct ToolCall: Decodable {
            struct Function: Decodable {
                let name: String?
                let arguments: String?
            }

            let index: Int?
            let id: String?
            let function: Function?
        }

        let error: AIErrorResponse.Detail?
        let choices: [Choice]?
    }

    private struct PendingCall {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
    private var pendingCalls: [Int: PendingCall] = [:]
    private var emittedTerminal = false

    mutating func parse(payload: String) -> [AIStreamEvent] {
        guard let chunk = try? decoder.decode(Chunk.self, from: Data(payload.utf8)) else { return [] }
        if let error = chunk.error {
            emittedTerminal = true
            return [.failed(error.message ?? "请求失败")]
        }
        guard let choice = chunk.choices?.first else { return [] }

        var events: [AIStreamEvent] = []
        if let delta = choice.delta {
            if let reasoning = delta.reasoningContent ?? delta.reasoning, !reasoning.isEmpty {
                events.append(.reasoningDelta(reasoning))
            }
            if let content = delta.content, !content.isEmpty {
                events.append(.textDelta(content))
            }
            for call in delta.toolCalls ?? [] {
                let index = call.index ?? 0
                var entry = pendingCalls[index] ?? PendingCall()
                if let id = call.id, !id.isEmpty { entry.id = id }
                if let name = call.function?.name { entry.name += name }
                if let arguments = call.function?.arguments { entry.arguments += arguments }
                pendingCalls[index] = entry
            }
        }

        if let reason = choice.finishReason, !reason.isEmpty {
            emittedTerminal = true
            switch reason {
            case "tool_calls", "function_call", "stop":
                events.append(contentsOf: drainToolCalls())
                events.append(.completed)
            default:
                pendingCalls.removeAll()
                events.append(.incomplete(reason))
            }
        }
        return events
    }

    mutating func finish(sawDone: Bool) -> [AIStreamEvent] {
        guard sawDone, !emittedTerminal else {
            pendingCalls.removeAll()
            return []
        }
        emittedTerminal = true
        return drainToolCalls() + [.completed]
    }

    private mutating func drainToolCalls() -> [AIStreamEvent] {
        let calls = pendingCalls.sorted { $0.key < $1.key }
        pendingCalls.removeAll()
        return calls.compactMap { index, entry in
            guard !entry.name.isEmpty else { return nil }
            let callID = entry.id.isEmpty ? "call_\(index)" : entry.id
            let arguments = entry.arguments.isEmpty ? "{}" : entry.arguments
            return .toolCall(AIToolCallRequest(id: callID, callID: callID, name: entry.name, arguments: arguments))
        }
    }
}
