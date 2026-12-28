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
                AIConfig.shared.start()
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
        let aiConfig = AIConfig.shared
        let catalog = AIModelCatalog.shared
        guard let first = aiConfig.customProviders.first(where: { $0.id == aiConfig.providerID }),
              let other = aiConfig.customProviders.first(where: { $0.id != aiConfig.providerID }) else {
            return "missing provider"
        }
        let provider = CustomAIProvider(config: first)
        let initial = catalog.visibleModels(for: provider).map(\.id).sorted().joined()
        if scenario == "legacy" {
            aiConfig.updateCustomProvider(id: first.id, deferred: false) {
                $0.name = "Renamed"
                $0.models.append(.init(id: "D"))
            }
            aiConfig.updateCustomProvider(id: other.id, deferred: false) {
                $0.models.append(.init(id: "E"))
            }
        } else {
            guard first.models.contains(where: { $0.id == "D" }),
                  other.models.contains(where: { $0.id == "E" }) else {
                return "missing model after restart"
            }
            if scenario == "migrated" {
                catalog.setModelHidden(true, modelID: "A", for: provider)
            }
        }
        let secondConfig = aiConfig.customProviders.first(where: { $0.id == other.id }) ?? other
        let second = CustomAIProvider(config: secondConfig)
        let available = catalog.visibleModels(for: second).map(\.id).joined()
        let active = catalog.activeSelection()?.model
        let effort = active?.resolvedEffort(aiConfig.reasoningEffort)
        return [initial, available.isEmpty ? "-" : available, active?.id ?? "-", effort?.rawValue ?? "-",
                aiConfig.modelID, aiConfig.reasoningEffort.rawValue].joined(separator: "/")
    }

    func run() async -> String {
        let aiConfig = AIConfig.shared
        precondition(!aiConfig.isEnabled)
        if ["legacy", "migrated", "restored"].contains(scenario) { return legacyResult() }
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
        aiConfig.replaceCustomProviders([config])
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
        aiConfig.reasoningEffort = .max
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
            aiConfig.reloadFromStore()
            guard visible() == "A", aiConfig.customProviders.first?.name == config.name else {
                return "corrupt record changed local configuration"
            }
            record.customModelsJSON = String(decoding: try! JSONEncoder().encode(config.models), as: UTF8.self)
            aiConfig.reloadFromStore()
            guard aiConfig.customProviders.first?.name == "Remote", visible() == "A",
                  aiConfig.modelID == "A" else { return "legacy metadata changed selection" }
            record.isDeleted = true
            aiConfig.reloadFromStore()
            return aiConfig.customProviders.isEmpty && aiConfig.modelID.isEmpty ? "ok" : "stale preference"
        case "catalog":
            catalog.setModelsHidden(true, modelIDs: ids, for: provider)
            let empty = active()
            aiConfig.updateCustomProvider(id: config.id, deferred: false) {
                $0.models.append(.init(id: "C"))
            }
            let expanded = visible()
            catalog.setModelHidden(false, modelID: "A", for: provider)
            var removed = AICustomModelConfig(id: "")
            aiConfig.updateCustomProvider(id: config.id, deferred: false) {
                removed = $0.models.remove(at: 1)
            }
            let absent = visible()
            aiConfig.updateCustomProvider(id: config.id, deferred: false) {
                $0.models.append(removed)
            }
            return [initial, first, empty, expanded, absent, visible()].joined(separator: "/")
        case "preference":
            catalog.setModelHidden(true, modelID: "A", for: provider)
            let fallback = active()
            let preferred = aiConfig.modelID
            let effort = aiConfig.reasoningEffort.rawValue
            catalog.setModelHidden(false, modelID: "A", for: provider)
            let restored = active()
            catalog.select(providerID: provider.id, modelID: "B")
            return [fallback, preferred, effort, restored, aiConfig.modelID].joined(separator: "/")
        case "deletion":
            catalog.removeCustomProvider(id: provider.id)
            return [active(), aiConfig.modelID.isEmpty ? "-" : aiConfig.modelID,
                    aiConfig.providerID == provider.id ? "stale" : "cleared"].joined(separator: "/")
        case "disabled":
            let other = AICustomProviderConfig(baseURL: "https://other.invalid", models: [.init(id: "D")])
            aiConfig.addCustomProvider(other)
            let alternative = CustomAIProvider(config: other)
            catalog.setModelHidden(false, modelID: "D", for: alternative)
            catalog.setProviderEnabled(false, for: provider)
            let fallback = active()
            let preferred = aiConfig.modelID
            catalog.setProviderEnabled(true, for: provider)
            let restored = active()
            catalog.removeCustomProvider(id: other.id)
            return [fallback, preferred, restored, aiConfig.modelID].joined(separator: "/")
        default:
            fatalError("Unknown AI scenario")
        }
    }
}
#endif
