import Foundation
import SwiftData
import os

@MainActor
final class AIConfigSync {
    static let shared = AIConfigSync()

    private static let log = Logger(subsystem: "Rede", category: "AIConfigSync")
    private static let settingsRecordID = "default"

    private var started = false
    private var observer: NSObjectProtocol?
    private var pendingProviderPushes: [String: Task<Void, Never>] = [:]

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        observer = NotificationCenter.default.addObserver(
            forName: SyncMonitor.didImport,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pullAndMerge()
            }
        }
        Task { @MainActor in
            self.syncOnLaunch()
        }
    }

    func pushSettings() {
        guard started else { return }
        let settings = Settings.shared
        guard !settings.isApplyingCloudSync else { return }
        let context = ModelContainer.library.mainContext
        let timestamp = settings.aiSettingsUpdatedAt > .distantPast ? settings.aiSettingsUpdatedAt : .now
        if settings.aiSettingsUpdatedAt <= .distantPast {
            settings.performCloudSyncUpdate {
                settings.aiSettingsUpdatedAt = timestamp
            }
        }
        let target = fetchUniqueSettingsRecord(in: context) ?? {
            let record = AISyncedSettings(id: Self.settingsRecordID)
            context.insert(record)
            return record
        }()
        target.aiEnabled = settings.aiEnabled
        target.aiProviderID = settings.aiProviderID
        target.aiModelID = settings.aiModelID
        target.aiReasoningEffortRaw = settings.aiReasoningEffort.rawValue
        target.aiFontSizeRaw = settings.aiFontSize.rawValue
        target.updatedAt = timestamp
        save(context)
    }

    func schedulePushProvider(id: String) {
        guard started else { return }
        guard !Settings.shared.isApplyingCloudSync else { return }
        pendingProviderPushes[id]?.cancel()
        pendingProviderPushes[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.pendingProviderPushes.removeValue(forKey: id)
            self?.pushProvider(id: id)
        }
    }

    func pushProvider(id: String) {
        guard started else { return }
        let settings = Settings.shared
        guard !settings.isApplyingCloudSync else { return }
        pendingProviderPushes.removeValue(forKey: id)?.cancel()

        let context = ModelContainer.library.mainContext
        let timestamp = settings.aiProviderUpdatedAt[id] ?? .now
        if settings.aiProviderUpdatedAt[id] == nil {
            settings.performCloudSyncUpdate {
                settings.aiProviderUpdatedAt[id] = timestamp
            }
        }

        let target = providerRecord(id: id, in: context)

        if let custom = settings.aiCustomProviders.first(where: { $0.id == id }) {
            target.isCustom = true
            target.isDeleted = false
            target.name = custom.name
            target.wireProtocolRaw = custom.wireProtocol.rawValue
            target.baseURL = custom.baseURL
            target.endpointID = ""
            target.customModelsJSON = Self.encodeJSON(custom.models)
        } else {
            target.isCustom = false
            target.isDeleted = false
            target.name = ""
            target.wireProtocolRaw = AIWireProtocol.responses.rawValue
            target.baseURL = ""
            target.endpointID = settings.aiProviderEndpoints[id] ?? ""
            target.customModelsJSON = ""
        }

        target.isEnabled = !settings.aiDisabledProviderIDs.contains(id)
        target.hiddenModelsJSON = Self.encodeJSON(hiddenModelsMap(for: id, from: settings.aiHiddenModelIDs))
        target.updatedAt = timestamp
        save(context)
    }

    func pushDeletedCustomProvider(id: String) {
        guard started else { return }
        let settings = Settings.shared
        guard !settings.isApplyingCloudSync else { return }
        pendingProviderPushes.removeValue(forKey: id)?.cancel()

        let context = ModelContainer.library.mainContext
        let timestamp = Date.now
        settings.performCloudSyncUpdate {
            settings.aiProviderUpdatedAt[id] = timestamp
        }

        let target = providerRecord(id: id, in: context)
        target.isCustom = true
        target.isDeleted = true
        target.name = ""
        target.baseURL = ""
        target.customModelsJSON = ""
        target.hiddenModelsJSON = ""
        target.updatedAt = timestamp
        save(context)
    }

    func pullAndMerge() {
        guard started else { return }
        let context = ModelContainer.library.mainContext
        let settings = Settings.shared
        let catalog = AIModelCatalog.shared

        var needsContextSave = false

        if let (winner, pruned) = resolveUniqueSettingsRecord(in: context) {
            if pruned { needsContextSave = true }
            if winner.updatedAt > settings.aiSettingsUpdatedAt {
                settings.performCloudSyncUpdate {
                    settings.aiEnabled = winner.aiEnabled
                    settings.setAISelection(
                        providerID: winner.aiProviderID,
                        modelID: winner.aiModelID,
                        effort: AIReasoningEffort(rawValue: winner.aiReasoningEffortRaw)
                    )
                    settings.aiFontSize = AIFontSize(rawValue: winner.aiFontSizeRaw) ?? .follow
                    settings.aiSettingsUpdatedAt = winner.updatedAt
                }
            }
        }

        let (providerWinners, prunedProviders) = resolveUniqueProviderRecords(in: context)
        if prunedProviders { needsContextSave = true }

        var deletedCustomIDs: [String] = []

        for record in providerWinners {
            guard !record.id.isEmpty else { continue }
            let localUpdatedAt = settings.aiProviderUpdatedAt[record.id] ?? .distantPast
            guard record.updatedAt > localUpdatedAt else { continue }
            pendingProviderPushes.removeValue(forKey: record.id)?.cancel()

            if record.isCustom, record.isDeleted {
                deletedCustomIDs.append(record.id)
                settings.performCloudSyncUpdate {
                    settings.aiCustomProviders.removeAll { $0.id == record.id }
                    settings.aiDisabledProviderIDs.removeAll { $0 == record.id }
                    removeHiddenKeys(for: record.id, in: &settings.aiHiddenModelIDs)
                    settings.aiProviderUpdatedAt[record.id] = record.updatedAt
                }
                continue
            }

            settings.performCloudSyncUpdate {
                if record.isCustom {
                    let models = Self.decodeJSON([AICustomModelConfig].self, from: record.customModelsJSON) ?? []
                    let proto = AIWireProtocol(rawValue: record.wireProtocolRaw) ?? .responses
                    let updated = AICustomProviderConfig(
                        id: record.id,
                        name: record.name,
                        wireProtocol: proto,
                        baseURL: record.baseURL,
                        models: models
                    )
                    if let idx = settings.aiCustomProviders.firstIndex(where: { $0.id == record.id }) {
                        settings.aiCustomProviders[idx] = updated
                    } else {
                        settings.aiCustomProviders.append(updated)
                    }
                } else {
                    if record.endpointID.isEmpty {
                        settings.aiProviderEndpoints.removeValue(forKey: record.id)
                    } else {
                        settings.aiProviderEndpoints[record.id] = record.endpointID
                    }
                }

                if record.isEnabled {
                    settings.aiDisabledProviderIDs.removeAll { $0 == record.id }
                } else if !settings.aiDisabledProviderIDs.contains(record.id) {
                    settings.aiDisabledProviderIDs.append(record.id)
                }

                removeHiddenKeys(for: record.id, in: &settings.aiHiddenModelIDs)
                if let remoteHidden = Self.decodeJSON([String: [String]].self, from: record.hiddenModelsJSON) {
                    for (key, list) in remoteHidden where !list.isEmpty {
                        settings.aiHiddenModelIDs[key] = list
                    }
                }

                settings.aiProviderUpdatedAt[record.id] = record.updatedAt
            }
        }

        if needsContextSave {
            save(context)
        }

        for id in deletedCustomIDs {
            catalog.clearLocalCache(for: id)
        }

        catalog.reloadConfiguredKeys()
        if settings.aiEnabled {
            Task {
                await catalog.refreshMissingModelsForActiveProviders()
            }
        }
    }

    private func syncOnLaunch() {
        pullAndMerge()
        pushMissingOrNewerLocalRecords()
    }

    private func pushMissingOrNewerLocalRecords() {
        let context = ModelContainer.library.mainContext
        let settings = Settings.shared
        let seedTimestamp = Self.settingsFileTimestamp()

        let existingSettings = fetchUniqueSettingsRecord(in: context)
        let hasLocalGlobalState = settings.aiEnabled
            || !settings.aiCustomProviders.isEmpty
            || !settings.aiProviderEndpoints.isEmpty
            || !settings.aiDisabledProviderIDs.isEmpty
            || !settings.aiHiddenModelIDs.isEmpty
            || !settings.aiModelID.isEmpty
            || settings.aiProviderID != AIProviderRegistry.deepseek.id
            || settings.aiFontSize != .follow
        if existingSettings == nil, hasLocalGlobalState {
            if settings.aiSettingsUpdatedAt <= .distantPast {
                settings.performCloudSyncUpdate {
                    settings.aiSettingsUpdatedAt = seedTimestamp
                }
            }
            pushSettings()
        }

        guard let existingRecords = try? context.fetch(FetchDescriptor<AIProviderRecord>()) else { return }
        let existing = Dictionary(existingRecords.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: max)

        for custom in settings.aiCustomProviders {
            if let remote = existing[custom.id],
               remote >= (settings.aiProviderUpdatedAt[custom.id] ?? .distantPast) { continue }
            if settings.aiProviderUpdatedAt[custom.id] == nil {
                settings.performCloudSyncUpdate {
                    settings.aiProviderUpdatedAt[custom.id] = seedTimestamp
                }
            }
            pushProvider(id: custom.id)
        }

        for preset in AIProviderRegistry.presets where existing[preset.id] == nil {
            let hasLocalState = settings.aiProviderEndpoints[preset.id] != nil
                || settings.aiDisabledProviderIDs.contains(preset.id)
                || !hiddenModelsMap(for: preset.id, from: settings.aiHiddenModelIDs).isEmpty
            if hasLocalState {
                if settings.aiProviderUpdatedAt[preset.id] == nil {
                    settings.performCloudSyncUpdate {
                        settings.aiProviderUpdatedAt[preset.id] = seedTimestamp
                    }
                }
                pushProvider(id: preset.id)
            }
        }
    }

    private static func settingsFileTimestamp() -> Date {
        if let values = try? AppPaths.settings.resourceValues(forKeys: [.contentModificationDateKey]),
           let date = values.contentModificationDate {
            return date
        }
        return Date(timeIntervalSince1970: 1)
    }

    private func fetchUniqueSettingsRecord(in context: ModelContext) -> AISyncedSettings? {
        resolveUniqueSettingsRecord(in: context)?.0
    }

    private func resolveUniqueSettingsRecord(in context: ModelContext) -> (AISyncedSettings, Bool)? {
        let descriptor = FetchDescriptor<AISyncedSettings>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let all = try? context.fetch(descriptor), let winner = all.first else {
            return nil
        }
        var pruned = false
        for duplicate in all.dropFirst() {
            context.delete(duplicate)
            pruned = true
        }
        return (winner, pruned)
    }

    private func providerRecord(id: String, in context: ModelContext) -> AIProviderRecord {
        let targetID = id
        let descriptor = FetchDescriptor<AIProviderRecord>(
            predicate: #Predicate { $0.id == targetID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let matches = try? context.fetch(descriptor), let winner = matches.first else {
            let record = AIProviderRecord(id: id)
            context.insert(record)
            return record
        }
        for duplicate in matches.dropFirst() {
            context.delete(duplicate)
        }
        return winner
    }

    private func resolveUniqueProviderRecords(in context: ModelContext) -> ([AIProviderRecord], Bool) {
        let descriptor = FetchDescriptor<AIProviderRecord>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let all = try? context.fetch(descriptor) else {
            return ([], false)
        }
        var winners: [AIProviderRecord] = []
        var seen = Set<String>()
        var pruned = false
        for record in all {
            guard !record.id.isEmpty else { continue }
            if seen.insert(record.id).inserted {
                winners.append(record)
            } else {
                context.delete(record)
                pruned = true
            }
        }
        return (winners, pruned)
    }

    private func hiddenModelsMap(for providerID: String, from all: [String: [String]]) -> [String: [String]] {
        let prefix = "\(providerID)."
        var result: [String: [String]] = [:]
        for (key, value) in all where key == providerID || key.hasPrefix(prefix) {
            if !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private func removeHiddenKeys(for providerID: String, in all: inout [String: [String]]) {
        let prefix = "\(providerID)."
        for key in Array(all.keys) where key == providerID || key.hasPrefix(prefix) {
            all.removeValue(forKey: key)
        }
    }

    private func save(_ context: ModelContext) {
        do {
            try context.save()
        } catch {
            Self.log.error("保存 AI 同步配置失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
