import Foundation

nonisolated enum AIWireProtocol: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case responses
    case chatCompletions

    var id: String { rawValue }

    var label: String {
        switch self {
        case .responses: "OpenAI Responses"
        case .chatCompletions: "OpenAI Chat Completions"
        }
    }
}

nonisolated struct AIReasoningEffort: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    let rawValue: String

    var id: String { rawValue }

    var label: String {
        switch rawValue {
        case "none": "关闭"
        case "minimal": "极低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "极高"
        case "max": "最高"
        case "enabled": "开启"
        default: rawValue
        }
    }

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        self.rawValue = value == "off" ? "none" : value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let none = AIReasoningEffort(rawValue: "none")
    static let minimal = AIReasoningEffort(rawValue: "minimal")
    static let low = AIReasoningEffort(rawValue: "low")
    static let medium = AIReasoningEffort(rawValue: "medium")
    static let high = AIReasoningEffort(rawValue: "high")
    static let xhigh = AIReasoningEffort(rawValue: "xhigh")
    static let max = AIReasoningEffort(rawValue: "max")
    static let enabled = AIReasoningEffort(rawValue: "enabled")
}

nonisolated struct AIModelReasoningConfig: Hashable, Codable, Sendable {
    let efforts: [AIReasoningEffort]
    let defaultEffort: AIReasoningEffort?

    static let none = AIModelReasoningConfig(efforts: [], defaultEffort: nil)
}

nonisolated struct AIModelOption: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let contextWindow: Int?
    let maxOutputTokens: Int?
    let reasoningEfforts: [AIReasoningEffort]
    let defaultReasoningEffort: AIReasoningEffort?
    let isCustom: Bool

    init(
        id: String,
        name: String,
        contextWindow: Int? = nil,
        maxOutputTokens: Int? = nil,
        reasoningEfforts: [AIReasoningEffort] = [],
        defaultReasoningEffort: AIReasoningEffort? = nil,
        isCustom: Bool = false
    ) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEfforts = reasoningEfforts
        self.defaultReasoningEffort = defaultReasoningEffort
        self.isCustom = isCustom
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, contextWindow, maxOutputTokens, reasoningEfforts, defaultReasoningEffort, isCustom
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        contextWindow = try container.decodeIfPresent(Int.self, forKey: .contextWindow)
        maxOutputTokens = try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        reasoningEfforts = try container.decodeIfPresent([AIReasoningEffort].self, forKey: .reasoningEfforts) ?? []
        defaultReasoningEffort = try container.decodeIfPresent(AIReasoningEffort.self, forKey: .defaultReasoningEffort)
        isCustom = try container.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }

    var contextWindowDisplay: String? {
        guard let contextWindow, contextWindow > 0 else { return nil }
        if contextWindow >= 1_000_000 {
            let m = Double(contextWindow) / 1_048_576.0
            if abs(m - m.rounded()) < 0.05 {
                return "\(Int(m.rounded()))M"
            }
            return String(format: "%.1fM", m)
        }
        if contextWindow >= 1024 {
            return "\(contextWindow / 1024)K"
        }
        return "\(contextWindow)"
    }

    var supportsReasoningSelection: Bool {
        reasoningEfforts.count > 1
    }

    func resolvedEffort(_ candidate: AIReasoningEffort) -> AIReasoningEffort? {
        guard !reasoningEfforts.isEmpty else { return nil }
        if reasoningEfforts.contains(candidate) {
            return candidate
        }
        return defaultReasoningEffort ?? reasoningEfforts.first
    }
}

nonisolated enum AIWebSearch: Hashable, Sendable {
    case responses(type: String)
    case kimi
    case glm(engine: String)
}

nonisolated struct AIProviderEndpoint: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let baseURL: URL
    let apiKeyURL: URL?
    let platformName: String
    let wireProtocol: AIWireProtocol
    let webSearch: AIWebSearch?
    let modelsPath: String
    let responsesPath: String
    let chatCompletionsPath: String

    init(
        id: String,
        label: String,
        baseURL: URL,
        apiKeyURL: URL?,
        platformName: String,
        wireProtocol: AIWireProtocol,
        webSearch: AIWebSearch? = nil,
        modelsPath: String = "/models",
        responsesPath: String = "/responses",
        chatCompletionsPath: String = "/chat/completions"
    ) {
        self.id = id
        self.label = label
        self.baseURL = baseURL
        self.apiKeyURL = apiKeyURL
        self.platformName = platformName
        self.wireProtocol = wireProtocol
        self.webSearch = webSearch
        self.modelsPath = modelsPath
        self.responsesPath = responsesPath
        self.chatCompletionsPath = chatCompletionsPath
    }

    func resolvedURL(path: String) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var basePath = components.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        let suffix = path.hasPrefix("/") ? path : "/\(path)"
        components.path = basePath + suffix
        return components.url
    }

    var resolvedModelsURL: URL? {
        resolvedURL(path: modelsPath)
    }

    var resolvedRequestURL: URL? {
        switch wireProtocol {
        case .responses:
            resolvedURL(path: responsesPath)
        case .chatCompletions:
            resolvedURL(path: chatCompletionsPath)
        }
    }

    var endpointDisplay: String {
        resolvedRequestURL?.absoluteString ?? baseURL.absoluteString
    }
}

nonisolated struct AICustomModelConfig: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    var supportsReasoning: Bool

    init(id: String, name: String = "", supportsReasoning: Bool = false) {
        self.id = id
        self.name = name
        self.supportsReasoning = supportsReasoning
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    func asModelOption() -> AIModelOption {
        let efforts: [AIReasoningEffort] = supportsReasoning ? [.none, .low, .medium, .high, .max] : []
        return AIModelOption(
            id: id,
            name: displayName,
            reasoningEfforts: efforts,
            defaultReasoningEffort: supportsReasoning ? .high : nil,
            isCustom: true
        )
    }
}

nonisolated struct AICustomProviderConfig: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var name: String
    var wireProtocol: AIWireProtocol
    var baseURL: String
    var models: [AICustomModelConfig]

    init(
        id: String = "custom-\(UUID().uuidString.prefix(8).lowercased())",
        name: String = "",
        wireProtocol: AIWireProtocol = .responses,
        baseURL: String = "",
        models: [AICustomModelConfig] = []
    ) {
        self.id = id
        self.name = name
        self.wireProtocol = wireProtocol
        self.baseURL = baseURL
        self.models = models
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, wireProtocol, baseURL, models
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "custom"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        wireProtocol = try container.decodeIfPresent(AIWireProtocol.self, forKey: .wireProtocol) ?? .responses
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        models = try container.decodeIfPresent([AICustomModelConfig].self, forKey: .models) ?? []
    }

    var isEmpty: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && models.isEmpty
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "自定义" : trimmed
    }

    var parsedBaseURL: URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    var serviceHostKey: String? {
        guard let url = parsedBaseURL, let host = url.host?.lowercased() else { return nil }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    var resolvedEndpointPreview: String? {
        guard let url = parsedBaseURL else { return nil }
        let endpoint = AIProviderEndpoint(
            id: "default",
            label: displayName,
            baseURL: url,
            apiKeyURL: nil,
            platformName: displayName,
            wireProtocol: wireProtocol
        )
        return endpoint.endpointDisplay
    }
}

nonisolated struct AIReasoningParameters: Sendable {
    struct Thinking: Encodable, Sendable {
        enum Mode: String, Encodable, Sendable {
            case enabled, disabled
        }

        let type: Mode
    }

    var effort: AIReasoningEffort?
    var thinking: Thinking?
}

nonisolated protocol AIProvider: Sendable {
    var id: String { get }
    var name: String { get }
    var isCustom: Bool { get }
    var endpoints: [AIProviderEndpoint] { get }
    var requiresAPIKey: Bool { get }
    var apiKeyPlaceholder: String { get }
    var extraHeaders: [String: String] { get }

    func webSearch(forModelID id: String, endpoint: AIProviderEndpoint) -> AIWebSearch?
    func matchesClipboardAPIKey(_ candidate: String) -> Bool
    func shouldIncludeModel(id: String, endpoint: AIProviderEndpoint) -> Bool
    func displayName(forModelID id: String, rawName: String?) -> String
    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int
    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig
    func reasoningParameters(for effort: AIReasoningEffort, endpoint: AIProviderEndpoint) -> AIReasoningParameters
}

extension AIProvider {
    nonisolated var isCustom: Bool { false }
    nonisolated var requiresAPIKey: Bool { true }
    nonisolated var apiKeyPlaceholder: String { "sk-..." }
    nonisolated var extraHeaders: [String: String] { [:] }

    nonisolated func webSearch(forModelID id: String, endpoint: AIProviderEndpoint) -> AIWebSearch? {
        endpoint.webSearch
    }

    nonisolated var defaultEndpoint: AIProviderEndpoint {
        endpoints[0]
    }

    nonisolated func endpoint(id: String?) -> AIProviderEndpoint {
        guard let id else { return defaultEndpoint }
        return endpoints.first { $0.id == id } ?? defaultEndpoint
    }

    nonisolated func storageKey(for endpoint: AIProviderEndpoint) -> String {
        if endpoint.id == defaultEndpoint.id {
            return id
        }
        return "\(id).\(endpoint.id)"
    }

    nonisolated func matchesClipboardAPIKey(_ candidate: String) -> Bool {
        candidate.hasPrefix("sk-") && candidate.count >= 20 && !candidate.contains(where: \.isWhitespace)
    }

    nonisolated func shouldIncludeModel(id: String, endpoint: AIProviderEndpoint) -> Bool {
        let lower = id.lowercased()
        let blocked = [
            "embedding", "rerank", "tts", "asr", "whisper", "speech",
            "audio", "realtime", "image", "video", "cogview", "cogvideo",
            "wanx", "flux", "sd-", "kolors", "ocr", "moderation", "music",
            "hailuo", "t2a", "embo", "charglm", "emohaa", "dall-e"
        ]
        return !blocked.contains { lower.contains($0) }
    }

    nonisolated func displayName(forModelID id: String, rawName: String?) -> String {
        if let rawName, !rawName.isEmpty {
            return rawName
        }
        return id
    }

    nonisolated func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        100
    }

    nonisolated func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        .none
    }

    nonisolated func reasoningParameters(for effort: AIReasoningEffort, endpoint: AIProviderEndpoint) -> AIReasoningParameters {
        AIReasoningParameters(effort: effort)
    }

    nonisolated func parseModels(from data: Data, endpoint: AIProviderEndpoint) throws -> [AIModelOption] {
        guard let list = try? JSONDecoder().decode(AIModelList.self, from: data) else {
            throw AIClientError.invalidResponse
        }
        var seen = Set<String>()
        var parsed: [(Int, AIModelOption)] = []
        for item in list.data {
            guard let id = item.id, !id.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            guard shouldIncludeModel(id: id, endpoint: endpoint) else { continue }
            let name = displayName(forModelID: id, rawName: item.name)
            let reasoning = reasoningConfig(forModelID: id, endpoint: endpoint)
            let option = AIModelOption(
                id: id,
                name: name,
                contextWindow: item.contextWindow,
                maxOutputTokens: item.maxOutputTokens,
                reasoningEfforts: reasoning.efforts,
                defaultReasoningEffort: reasoning.defaultEffort
            )
            parsed.append((modelSortRank(forModelID: id, endpoint: endpoint), option))
        }
        return parsed
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1.id.localizedStandardCompare(rhs.1.id) == .orderedAscending
            }
            .map(\.1)
    }
}

private nonisolated struct AIModelList: Decodable {
    let data: [Model]

    struct Model: Decodable {
        let id: String?
        let name: String?
        let contextWindow: Int?
        let maxOutputTokens: Int?

        private enum CodingKeys: String, CodingKey {
            case id, name
            case contextWindow = "context_window"
            case contextLength = "context_length"
            case maxContextLength = "max_context_length"
            case maxOutputTokens = "max_output_tokens"
            case maxCompletionTokens = "max_completion_tokens"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try? fields.decode(String.self, forKey: .id)
            name = try? fields.decode(String.self, forKey: .name)
            contextWindow = (try? fields.decode(Int.self, forKey: .contextWindow))
                ?? (try? fields.decode(Int.self, forKey: .contextLength))
                ?? (try? fields.decode(Int.self, forKey: .maxContextLength))
            maxOutputTokens = (try? fields.decode(Int.self, forKey: .maxOutputTokens))
                ?? (try? fields.decode(Int.self, forKey: .maxCompletionTokens))
        }
    }
}
