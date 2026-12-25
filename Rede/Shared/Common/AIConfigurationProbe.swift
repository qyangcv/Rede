#if REDE_TESTING
import SwiftData
import SwiftUI

struct AIConfigurationProbe: View {
    let scenario: String
    @State private var result = ""

    var body: some View {
        Text(result)
            .accessibilityLabel(Text(result))
            .accessibilityValue(Text(result))
            .accessibilityIdentifier(result.isEmpty ? "ai.running" : "ai.result")
            .task {
                AIConfigSync.shared.start()
                result = await run()
            }
    }

    static func seedLegacyAI() throws {
        let id = "custom-\(UUID().uuidString)"
        let other = "custom-\(UUID().uuidString)"
        let url = "https://rede.invalid"
        let snapshot: [String: Any] = [
            "iCloudSync": false,
            "aiEnabled": false,
            "aiProviderID": id,
            "aiModelID": "A",
            "aiReasoningEffort": "max",
            "aiCustomProviders": [
                ["id": id, "baseURL": url, "models": [
                    ["id": "A", "name": "A", "supportsReasoning": true],
                    ["id": "B", "name": "B", "supportsReasoning": false]
                ]],
                ["id": other, "baseURL": url]
            ],
            "aiHiddenModelIDs": [id: ["B", "retired"]]
        ]
        let cache: [String: Any] = [
            id: ["baseURL": url, "models": [
                ["id": "C", "name": "C", "reasoningEfforts": ["medium"], "defaultReasoningEffort": "medium"]
            ]]
        ]
        try JSONSerialization.data(withJSONObject: snapshot).write(to: AppPaths.settings, options: .atomic)
        try JSONSerialization.data(withJSONObject: cache).write(
            to: AppPaths.settingsDirectory.appending(component: "ai-models.json"), options: .atomic)
    }

    private func legacyResult() -> String {
        let settings = Settings.shared
        let catalog = AIModelCatalog.shared
        guard let index = settings.aiCustomProviders.firstIndex(where: { $0.id == settings.aiProviderID }),
              let other = settings.aiCustomProviders.firstIndex(where: { $0.id != settings.aiProviderID }) else {
            return "missing provider"
        }
        let provider = CustomAIProvider(config: settings.aiCustomProviders[index])
        let initial = catalog.visibleModels(for: provider).map(\.id).sorted().joined()
        let preferences = AIModelPreferences.shared
        guard preferences.needsReview(key: provider.id) == (scenario == "legacy") else {
            return "unexpected migration prompt"
        }
        if scenario == "legacy" {
            settings.aiCustomProviders[index].name = "Renamed"
            settings.aiCustomProviders[index].models.append(.init(id: "D"))
            settings.aiCustomProviders[other].models.append(.init(id: "E"))
            catalog.setModelHidden(true, modelID: "A", for: provider)
            preferences.confirm(key: provider.id)
            AIConfigSync.shared.pushProvider(id: provider.id)
            AIConfigSync.shared.pushProvider(id: settings.aiCustomProviders[other].id)
        } else {
            guard settings.aiCustomProviders[index].models.contains(where: { $0.id == "D" }),
                  settings.aiCustomProviders[other].models.contains(where: { $0.id == "E" }) else {
                return "missing model after restart"
            }
        }
        let second = CustomAIProvider(config: settings.aiCustomProviders[other])
        let available = catalog.visibleModels(for: second).map(\.id).joined()
        let active = catalog.activeSelection()?.model
        let effort = active?.resolvedEffort(settings.aiReasoningEffort)
        return [initial, available.isEmpty ? "-" : available, active?.id ?? "-", effort?.rawValue ?? "-",
                settings.aiModelID, settings.aiReasoningEffort.rawValue].joined(separator: "/")
    }

    func run() async -> String {
        let settings = Settings.shared
        precondition(!settings.aiEnabled)
        if scenario == "legacy" || scenario == "restored" { return legacyResult() }
        if scenario == "replicas" {
            do {
                let errors = try checkAIModelPreferences()
                return errors.isEmpty ? "passed" : errors.joined(separator: ", ")
            } catch {
                return String(describing: error)
            }
        }
        let catalog = AIModelCatalog.shared
        let config = AICustomProviderConfig(
            baseURL: "https://rede.invalid",
            models: [.init(id: "B"), .init(id: "A", supportsReasoning: true)]
        )
        settings.aiCustomProviders = [config]
        let provider = CustomAIProvider(config: config)
        let ids = ["A", "B"]
        func active() -> String { catalog.activeSelection()?.model.id ?? "-" }
        func visible() -> String {
            let models = catalog.visibleModels(for: provider).map(\.id).sorted()
            return models.isEmpty ? "-" : models.joined()
        }
        let initial = visible()
        catalog.setModelsHidden(false, modelIDs: ids, for: provider)
        let first = visible()
        catalog.select(providerID: provider.id, modelID: "A")
        settings.aiReasoningEffort = .max
        switch scenario {
        case "sending":
            return await checkAISending(provider: provider)
        case "import":
            catalog.setModelHidden(true, modelID: "B", for: provider)
            let context = ModelContainer.library.mainContext
            let record = AIProviderRecord(id: provider.id, isCustom: true, name: "Remote",
                                          baseURL: config.baseURL, customModelsJSON: "broken",
                                          hiddenModelsJSON: "{}", updatedAt: .distantFuture)
            context.insert(record)
            context.insert(AISyncedSettings(aiProviderID: provider.id, aiModelID: "B", updatedAt: .distantFuture))
            AIConfigSync.shared.pullAndMerge()
            guard visible() == "A", settings.aiCustomProviders.first?.name == config.name else {
                return "corrupt record changed local configuration"
            }
            record.customModelsJSON = String(decoding: try! JSONEncoder().encode(config.models), as: UTF8.self)
            AIConfigSync.shared.pullAndMerge()
            guard settings.aiCustomProviders.first?.name == "Remote", visible() == "A",
                  settings.aiModelID == "A" else { return "legacy metadata changed selection" }
            record.isDeleted = true
            AIConfigSync.shared.pullAndMerge()
            return settings.aiCustomProviders.isEmpty && settings.aiModelID.isEmpty ? "ok" : "stale preference"
        case "catalog":
            catalog.setModelsHidden(true, modelIDs: ids, for: provider)
            let empty = active()
            settings.aiCustomProviders[0].models.append(.init(id: "C"))
            let expanded = visible()
            catalog.setModelHidden(false, modelID: "A", for: provider)
            let removed = settings.aiCustomProviders[0].models.remove(at: 1)
            let absent = visible()
            settings.aiCustomProviders[0].models.append(removed)
            return [initial, first, empty, expanded, absent, visible()].joined(separator: "/")
        case "preference":
            catalog.setModelHidden(true, modelID: "A", for: provider)
            let fallback = active()
            let preferred = settings.aiModelID
            let effort = settings.aiReasoningEffort.rawValue
            catalog.setModelHidden(false, modelID: "A", for: provider)
            let restored = active()
            catalog.select(providerID: provider.id, modelID: "B")
            return [fallback, preferred, effort, restored, settings.aiModelID].joined(separator: "/")
        case "deletion":
            catalog.removeCustomProvider(id: provider.id)
            return [active(), settings.aiModelID.isEmpty ? "-" : settings.aiModelID,
                    settings.aiProviderID == provider.id ? "stale" : "cleared"].joined(separator: "/")
        case "disabled":
            let other = AICustomProviderConfig(baseURL: "https://other.invalid", models: [.init(id: "D")])
            settings.aiCustomProviders.append(other)
            let alternative = CustomAIProvider(config: other)
            catalog.setModelHidden(false, modelID: "D", for: alternative)
            catalog.setProviderEnabled(false, for: provider)
            let fallback = active()
            let preferred = settings.aiModelID
            catalog.setProviderEnabled(true, for: provider)
            let restored = active()
            catalog.removeCustomProvider(id: other.id)
            return [fallback, preferred, restored, settings.aiModelID].joined(separator: "/")
        default:
            fatalError("Unknown AI scenario")
        }
    }
}
#endif
