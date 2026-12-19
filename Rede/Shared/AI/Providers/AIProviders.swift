import Foundation

nonisolated struct DeepSeekProvider: AIProvider {
    let id = "deepseek"
    let name = "DeepSeek"
    let endpoints: [AIProviderEndpoint] = [
        AIProviderEndpoint(
            id: "default",
            label: "默认",
            baseURL: URL(string: "https://api.deepseek.com/v1")!,
            apiKeyURL: URL(string: "https://platform.deepseek.com/api_keys")!,
            platformName: "DeepSeek 开放平台",
            wireProtocol: .responses,
            webSearch: .responses(type: "deepseek_web_search")
        )
    ]

    func webSearch(forModelID id: String, endpoint: AIProviderEndpoint) -> AIWebSearch? {
        id.lowercased().contains("flash") ? endpoint.webSearch : nil
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        AIModelReasoningConfig(efforts: [.none, .low, .high, .max], defaultEffort: .high)
    }

    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        let lower = id.lowercased()
        if lower.contains("v4") && lower.contains("pro") { return 10 }
        if lower.contains("v4") { return 15 }
        if lower == "deepseek-reasoner" { return 20 }
        if lower == "deepseek-chat" { return 25 }
        return 50
    }
}

nonisolated struct ZhipuProvider: AIProvider {
    let id = "zhipu"
    let name = "智谱"
    let apiKeyPlaceholder = "id.secret"
    let endpoints: [AIProviderEndpoint] = [
        AIProviderEndpoint(
            id: "cn",
            label: "国内（按量）",
            baseURL: URL(string: "https://open.bigmodel.cn/api/paas/v4")!,
            apiKeyURL: URL(string: "https://open.bigmodel.cn/usercenter/proj-mgmt/apikeys")!,
            platformName: "智谱开放平台",
            wireProtocol: .chatCompletions,
            webSearch: .glm(engine: "search_std")
        ),
        AIProviderEndpoint(
            id: "intl",
            label: "国际（按量）",
            baseURL: URL(string: "https://api.z.ai/api/paas/v4")!,
            apiKeyURL: URL(string: "https://z.ai/manage-apikey/apikey-list")!,
            platformName: "Z.ai",
            wireProtocol: .chatCompletions,
            webSearch: .glm(engine: "search-prime")
        ),
        AIProviderEndpoint(
            id: "cn-coding",
            label: "国内（Coding Plan）",
            baseURL: URL(string: "https://open.bigmodel.cn/api/coding/paas/v4")!,
            apiKeyURL: URL(string: "https://open.bigmodel.cn/usercenter/proj-mgmt/apikeys")!,
            platformName: "智谱开放平台",
            wireProtocol: .chatCompletions
        ),
        AIProviderEndpoint(
            id: "intl-coding",
            label: "国际（Coding Plan）",
            baseURL: URL(string: "https://api.z.ai/api/v1")!,
            apiKeyURL: URL(string: "https://z.ai/manage-apikey/apikey-list")!,
            platformName: "Z.ai",
            wireProtocol: .responses
        )
    ]

    func matchesClipboardAPIKey(_ candidate: String) -> Bool {
        guard candidate.count >= 20, !candidate.contains(where: \.isWhitespace) else { return false }
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    }

    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        let lower = id.lowercased()
        if lower.hasPrefix("glm-5") { return 10 }
        if lower.hasPrefix("glm-4.7") || lower.hasPrefix("glm-4.6") || lower.hasPrefix("glm-4.5") { return 20 }
        if lower.hasPrefix("glm-4") { return 30 }
        return 60
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        let lower = id.lowercased()
        if lower.hasPrefix("glm-5.4") || lower.hasPrefix("glm-5.3") {
            return AIModelReasoningConfig(efforts: [.low, .medium, .high, .max], defaultEffort: .high)
        }
        if lower.hasPrefix("glm-5") || lower.hasPrefix("glm-4.7") || lower.hasPrefix("glm-4.6") || lower.hasPrefix("glm-4.5") || lower.contains("z1") {
            return AIModelReasoningConfig(efforts: [.none, .low, .medium, .high, .max], defaultEffort: .high)
        }
        return .none
    }

    func reasoningParameters(for effort: AIReasoningEffort, endpoint: AIProviderEndpoint) -> AIReasoningParameters {
        guard endpoint.wireProtocol == .chatCompletions else {
            return AIReasoningParameters(effort: effort)
        }
        return AIReasoningParameters(
            effort: effort == .none ? nil : effort,
            thinking: .init(type: effort == .none ? .disabled : .enabled)
        )
    }
}

nonisolated struct KimiProvider: AIProvider {
    let id = "kimi"
    let name = "Kimi"
    let endpoints: [AIProviderEndpoint] = [
        AIProviderEndpoint(
            id: "cn",
            label: "国内",
            baseURL: URL(string: "https://api.moonshot.cn/v1")!,
            apiKeyURL: URL(string: "https://platform.moonshot.cn/console/api-keys")!,
            platformName: "Kimi 开放平台",
            wireProtocol: .responses,
            webSearch: .kimi
        ),
        AIProviderEndpoint(
            id: "intl",
            label: "国际",
            baseURL: URL(string: "https://api.moonshot.ai/v1")!,
            apiKeyURL: URL(string: "https://platform.moonshot.ai/console/api-keys")!,
            platformName: "Moonshot AI",
            wireProtocol: .responses,
            webSearch: .kimi
        )
    ]

    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        let lower = id.lowercased()
        if lower.hasPrefix("kimi-k3") { return 10 }
        if lower.hasPrefix("kimi-k2") { return 20 }
        if lower.hasPrefix("kimi-") { return 30 }
        if lower.hasPrefix("moonshot-") { return 40 }
        return 60
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        let lower = id.lowercased()
        if lower.hasPrefix("kimi-k3") {
            return AIModelReasoningConfig(efforts: [.low, .high, .max], defaultEffort: .high)
        }
        if lower.hasPrefix("kimi-k2") || lower.contains("thinking") {
            return AIModelReasoningConfig(efforts: [.none, .low, .high], defaultEffort: .high)
        }
        return .none
    }
}

nonisolated struct MiniMaxProvider: AIProvider {
    let id = "minimax"
    let name = "MiniMax"
    let apiKeyPlaceholder = "sk-api-... 或 eyJ..."
    let endpoints: [AIProviderEndpoint] = [
        AIProviderEndpoint(
            id: "cn",
            label: "国内",
            baseURL: URL(string: "https://api.minimaxi.com/v1")!,
            apiKeyURL: URL(string: "https://platform.minimaxi.com/user-center/basic-information/interface-key")!,
            platformName: "MiniMax 开放平台",
            wireProtocol: .responses,
            webSearch: .responses(type: "web_search")
        ),
        AIProviderEndpoint(
            id: "intl",
            label: "国际",
            baseURL: URL(string: "https://api.minimax.io/v1")!,
            apiKeyURL: URL(string: "https://platform.minimax.io/user-center/basic-information/interface-key")!,
            platformName: "MiniMax Global",
            wireProtocol: .responses,
            webSearch: .responses(type: "web_search")
        )
    ]

    func matchesClipboardAPIKey(_ candidate: String) -> Bool {
        (candidate.hasPrefix("sk-") || candidate.hasPrefix("eyJ"))
            && candidate.count >= 20
            && !candidate.contains(where: \.isWhitespace)
    }

    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        let lower = id.lowercased()
        if lower.contains("m4") { return 10 }
        if lower.contains("m3") { return 20 }
        if lower.contains("m2") { return 30 }
        return 60
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        let lower = id.lowercased()
        if lower.contains("m4") {
            return AIModelReasoningConfig(efforts: [.low, .medium, .high, .xhigh, .max], defaultEffort: .high)
        }
        if lower.contains("m3") || lower.contains("m2") {
            return AIModelReasoningConfig(efforts: [.none, .low, .medium, .high, .max], defaultEffort: .high)
        }
        return .none
    }
}

nonisolated struct TencentProvider: AIProvider {
    let id = "tencent"
    let name = "腾讯云"
    let endpoints: [AIProviderEndpoint] = [
        AIProviderEndpoint(
            id: "cn",
            label: "国内（TokenHub）",
            baseURL: URL(string: "https://tokenhub.tencentmaas.com/v1")!,
            apiKeyURL: URL(string: "https://console.cloud.tencent.com/tokenhub/overview")!,
            platformName: "腾讯云 TokenHub",
            wireProtocol: .responses
        ),
        AIProviderEndpoint(
            id: "intl",
            label: "国际（TokenHub）",
            baseURL: URL(string: "https://tokenhub-intl.tencentcloudmaas.com/v1")!,
            apiKeyURL: URL(string: "https://console.tencentcloud.com/tokenhub/overview")!,
            platformName: "Tencent Cloud TokenHub",
            wireProtocol: .responses
        )
    ]

    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        let lower = id.lowercased()
        if lower.contains("hy4") { return 10 }
        if lower.contains("hy3") { return 15 }
        if lower.contains("hunyuan") { return 20 }
        return 50
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        let lower = id.lowercased()
        let reasoningHints = [
            "hy4", "hy3", "hunyuan-t1", "deepseek", "glm-5", "kimi-k3",
            "minimax-m", "qwen3", "qwq", "thinking", "reasoner"
        ]
        if reasoningHints.contains(where: { lower.contains($0) }) {
            return AIModelReasoningConfig(efforts: [.none, .low, .medium, .high, .max], defaultEffort: .high)
        }
        return .none
    }
}

nonisolated struct XiaomiProvider: AIProvider {
    let id = "xiaomi"
    let name = "小米 MiMo"
    let apiKeyPlaceholder = "sk-... 或 tp-..."
    let endpoints: [AIProviderEndpoint] = [
        AIProviderEndpoint(
            id: "payg",
            label: "按量付费",
            baseURL: URL(string: "https://api.xiaomimimo.com/v1")!,
            apiKeyURL: URL(string: "https://platform.xiaomimimo.com/#/console/api-keys")!,
            platformName: "小米 MiMo 开放平台",
            wireProtocol: .chatCompletions
        ),
        AIProviderEndpoint(
            id: "tp-cn",
            label: "Token Plan · 中国",
            baseURL: URL(string: "https://token-plan-cn.xiaomimimo.com/v1")!,
            apiKeyURL: URL(string: "https://platform.xiaomimimo.com/token-plan")!,
            platformName: "小米 MiMo 开放平台",
            wireProtocol: .chatCompletions
        ),
        AIProviderEndpoint(
            id: "tp-sgp",
            label: "Token Plan · 新加坡",
            baseURL: URL(string: "https://token-plan-sgp.xiaomimimo.com/v1")!,
            apiKeyURL: URL(string: "https://platform.xiaomimimo.com/token-plan")!,
            platformName: "小米 MiMo 开放平台",
            wireProtocol: .chatCompletions
        ),
        AIProviderEndpoint(
            id: "tp-ams",
            label: "Token Plan · 欧洲",
            baseURL: URL(string: "https://token-plan-ams.xiaomimimo.com/v1")!,
            apiKeyURL: URL(string: "https://platform.xiaomimimo.com/token-plan")!,
            platformName: "小米 MiMo 开放平台",
            wireProtocol: .chatCompletions
        )
    ]

    func matchesClipboardAPIKey(_ candidate: String) -> Bool {
        (candidate.hasPrefix("sk-") || candidate.hasPrefix("tp-") || candidate.hasPrefix("ttp-"))
            && candidate.count >= 20
            && !candidate.contains(where: \.isWhitespace)
    }

    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        let lower = id.lowercased()
        if lower.contains("v2.6-pro") { return 10 }
        if lower.contains("v2.6-flash") { return 15 }
        if lower.contains("mimo") { return 25 }
        return 60
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        let lower = id.lowercased()
        if lower.contains("mimo-v2") || lower.contains("thinking") || lower.contains("reasoner") {
            return AIModelReasoningConfig(efforts: [.none, .enabled], defaultEffort: .enabled)
        }
        return .none
    }

    func reasoningParameters(for effort: AIReasoningEffort, endpoint: AIProviderEndpoint) -> AIReasoningParameters {
        AIReasoningParameters(thinking: .init(type: effort == .none ? .disabled : .enabled))
    }
}

nonisolated struct CustomAIProvider: AIProvider {
    static let newDraftID = "custom-new"

    let id: String
    let name: String
    let isCustom = true
    let requiresAPIKey = false
    #if os(iOS)
    let apiKeyPlaceholder = "模型密钥"
    #else
    let apiKeyPlaceholder = "模型密钥（本地服务可留空）"
    #endif
    let endpoints: [AIProviderEndpoint]

    init(config: AICustomProviderConfig) {
        self.id = config.id
        self.name = config.displayName
        let url = config.parsedBaseURL ?? URL(string: "https://invalid.local")!
        self.endpoints = [
            AIProviderEndpoint(
                id: "default",
                label: config.displayName,
                baseURL: url,
                apiKeyURL: nil,
                platformName: config.displayName,
                wireProtocol: config.wireProtocol
            )
        ]
    }

    func matchesClipboardAPIKey(_ candidate: String) -> Bool {
        candidate.count >= 20 && !candidate.contains(where: \.isWhitespace)
    }

    func shouldIncludeModel(id: String, endpoint: AIProviderEndpoint) -> Bool {
        true
    }

    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        AIModelReasoningConfig(efforts: [.none, .low, .medium, .high, .max], defaultEffort: AIReasoningEffort.none)
    }

    func reasoningParameters(for effort: AIReasoningEffort, endpoint: AIProviderEndpoint) -> AIReasoningParameters {
        AIReasoningParameters(effort: effort == .none ? nil : effort)
    }
}

enum AIProviderRegistry {
    nonisolated static let presets: [any AIProvider] = [
        DeepSeekProvider(),
        ZhipuProvider(),
        KimiProvider(),
        MiniMaxProvider(),
        TencentProvider(),
        XiaomiProvider()
    ]

    nonisolated static let deepseek: any AIProvider = presets[0]

    @MainActor
    static func customProviders() -> [CustomAIProvider] {
        Settings.shared.aiCustomProviders.map { CustomAIProvider(config: $0) }
    }

    @MainActor
    static func all() -> [any AIProvider] {
        presets + customProviders()
    }

    @MainActor
    static func provider(id: String) -> any AIProvider {
        if let preset = presets.first(where: { $0.id == id }) {
            return preset
        }
        if let custom = Settings.shared.aiCustomProviders.first(where: { $0.id == id }) {
            return CustomAIProvider(config: custom)
        }
        return deepseek
    }
}
