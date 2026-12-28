import Foundation

nonisolated struct ResponsesRequest: Encodable {
    private struct Reasoning: Encodable {
        let effort: AIReasoningEffort
    }

    private struct Tool: Encodable {
        let type: String
        var name: String?
        var description: String?
        var parameters: AIJSONValue?
        var strict: Bool?

        init(type: String) {
            self.type = type
        }

        init(_ definition: AIToolDefinition) {
            type = "function"
            strict = false
            name = definition.name
            description = definition.description
            parameters = definition.parameters
        }
    }

    private enum Input: Encodable {
        case text(String)
        case items([Item])

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let text): try container.encode(text)
            case .items(let items): try container.encode(items)
            }
        }
    }

    private enum Item: Encodable {
        enum Role: String, Encodable {
            case user, assistant
        }

        case message(Role, String)
        case replay(AIReplayItem)
        case call(AIToolCallRequest)
        case output(callID: String, content: String)

        private enum CodingKeys: String, CodingKey {
            case type, role, content, id, name, arguments, status, output
            case callID = "call_id"
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .message(let role, let content):
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode("message", forKey: .type)
                try fields.encode(role, forKey: .role)
                try fields.encode(content, forKey: .content)
            case .call(let call):
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode("function_call", forKey: .type)
                try fields.encode(call.id, forKey: .id)
                try fields.encode(call.callID, forKey: .callID)
                try fields.encode(call.name, forKey: .name)
                try fields.encode(call.arguments, forKey: .arguments)
                try fields.encode("completed", forKey: .status)
            case .output(let callID, let content):
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode("function_call_output", forKey: .type)
                try fields.encode(callID, forKey: .callID)
                try fields.encode(content, forKey: .output)
            case .replay(let item):
                try item.encode(to: encoder)
            }
        }
    }

    private let model: String
    private let input: Input
    private let store = false
    private let stream: Bool
    private var instructions: String?
    private var maxOutputTokens: Int?
    private var reasoning: Reasoning?
    private var tools: [Tool]?
    private var parallelToolCalls: Bool?

    private enum CodingKeys: String, CodingKey {
        case model, input, store, stream, instructions, reasoning, tools
        case maxOutputTokens = "max_output_tokens"
        case parallelToolCalls = "parallel_tool_calls"
    }

    init(ping model: String) {
        self.model = model
        input = .text("ping")
        stream = false
        maxOutputTokens = 16
    }

    init(_ request: AIStreamRequest) {
        model = request.model
        stream = true
        maxOutputTokens = request.maxOutputTokens
        instructions = request.instructions
        reasoning = request.reasoning?.effort.map(Reasoning.init)
        var definitions = request.tools.map(Tool.init)
        if case .responses(let type) = request.webSearch { definitions.append(Tool(type: type)) }
        if !definitions.isEmpty {
            tools = definitions
            parallelToolCalls = true
        }

        var items: [Item] = []
        for item in request.items {
            switch item {
            case .user(let text):
                items.append(.message(.user, text))
            case .assistant(let text):
                items.append(.message(.assistant, text))
            case .assistantToolTurn(_, _, let replayItems, let calls):
                items.append(contentsOf: replayItems.map(Item.replay))
                items.append(contentsOf: calls.map(Item.call))
            case .functionCallOutput(let callID, let output):
                items.append(.output(callID: callID, content: output))
            }
        }
        input = .items(items)
    }
}

nonisolated struct ResponsesSSEParser: AISSEParser {
    private struct Event: Decodable {
        private enum CodingKeys: String, CodingKey {
            case type, delta, item, response, error, message
        }

        private enum ItemKeys: String, CodingKey {
            case type, id, name, arguments
            case callID = "call_id"
        }

        private struct Response: Decodable {
            struct IncompleteDetails: Decodable {
                let reason: String?
            }

            let error: AIErrorResponse.Detail?
            let incompleteDetails: IncompleteDetails?

            enum CodingKeys: String, CodingKey {
                case error
                case incompleteDetails = "incomplete_details"
            }
        }

        let event: AIStreamEvent?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            switch try fields.decode(String.self, forKey: .type) {
            case "response.reasoning_text.delta", "response.reasoning_summary_text.delta":
                let delta = try fields.decode(String.self, forKey: .delta)
                event = delta.isEmpty ? nil : .reasoningDelta(delta)
            case "response.output_text.delta":
                let delta = try fields.decode(String.self, forKey: .delta)
                event = delta.isEmpty ? nil : .textDelta(delta)
            case "response.output_item.done":
                let item = try fields.nestedContainer(keyedBy: ItemKeys.self, forKey: .item)
                switch try item.decode(String.self, forKey: .type) {
                case "function_call":
                    let callID = try item.decode(String.self, forKey: .callID)
                    event = .toolCall(AIToolCallRequest(
                        id: try item.decodeIfPresent(String.self, forKey: .id) ?? callID,
                        callID: callID,
                        name: try item.decode(String.self, forKey: .name),
                        arguments: try item.decodeIfPresent(String.self, forKey: .arguments) ?? "{}"
                    ))
                case "reasoning", "web_search_call":
                    event = .replayItem(try fields.decode(AIReplayItem.self, forKey: .item))
                default:
                    event = nil
                }
            case "response.completed":
                event = .completed
            case "response.incomplete":
                let response = try fields.decodeIfPresent(Response.self, forKey: .response)
                event = .incomplete(response?.incompleteDetails?.reason)
            case "response.failed":
                let response = try fields.decodeIfPresent(Response.self, forKey: .response)
                event = .failed(response?.error?.message ?? "请求失败")
            case "error":
                let message = try fields.decodeIfPresent(String.self, forKey: .message)
                let error = try fields.decodeIfPresent(AIErrorResponse.Detail.self, forKey: .error)
                event = .failed(message ?? error?.message ?? "请求失败")
            default:
                event = nil
            }
        }
    }

    private let decoder = JSONDecoder()

    func parse(payload: String) -> [AIStreamEvent] {
        guard let event = try? decoder.decode(Event.self, from: Data(payload.utf8)).event else { return [] }
        return [event]
    }

    func finish(sawDone: Bool) -> [AIStreamEvent] {
        []
    }
}
