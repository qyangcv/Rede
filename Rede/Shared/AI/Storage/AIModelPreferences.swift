import Foundation
import Observation
import SwiftData
import os

@Model
final class AIModelPreferenceRecord {
    var payload: Data = Data()

    init(payload: Data = Data()) {
        self.payload = payload
    }
}

@MainActor
@Observable
final class AIModelPreferences {
    static let shared = AIModelPreferences(writer: localWriter())
    private static let log = Logger(subsystem: "Rede", category: "AIModelPreferences")

    private static func localWriter() -> String {
        let directory = AppPaths.settingsDirectory
        let url = directory.appending(component: "ai-preference-writer")
        let legacyURL = AppPaths.caches.appending(component: "ai-preference-writer")
        if let saved = try? String(contentsOf: url, encoding: .utf8), UUID(uuidString: saved) != nil {
            try? FileManager.default.removeItem(at: legacyURL)
            return saved
        }
        if let legacy = try? String(contentsOf: legacyURL, encoding: .utf8), UUID(uuidString: legacy) != nil {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? legacy.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: legacyURL)
            return legacy
        }
        let id = UUID().uuidString
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try id.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            log.error("保存模型偏好设备标识失败：\(error.localizedDescription, privacy: .public)")
        }
        return id
    }

    private enum MigrationStage: Int, Codable {
        case imported, edited
    }

    private enum Change: Codable {
        case baseline(key: String, ids: Set<String>, stage: MigrationStage)
        case set(key: String, ids: Set<String>, selected: Bool)
        case preferred(providerID: String, modelID: String, seed: Bool)
        case delete(providerID: String)

        var valid: Bool {
            switch self {
            case let .baseline(key, ids, _): !key.isEmpty && !ids.contains("")
            case let .set(key, ids, _): !key.isEmpty && !ids.isEmpty && !ids.contains("")
            case let .preferred(providerID, modelID, _): !providerID.isEmpty && !modelID.isEmpty
            case let .delete(providerID): !providerID.isEmpty
            }
        }
    }

    private struct Event: Codable {
        let writer: String
        let clock: [String: Int]
        let timestamp: Date
        let change: Change

        var valid: Bool {
            clock[writer] != nil && change.valid && clock.allSatisfy {
                UUID(uuidString: $0.key) != nil && $0.value > 0 && $0.value < Int.max
            }
        }

        func observes(_ other: Self) -> Bool {
            clock[other.writer, default: 0] >= other.clock[other.writer, default: 0]
        }

        func precedes(_ other: Self) -> Bool {
            if case let .baseline(_, _, stage) = change,
               case let .baseline(_, _, next) = other.change, stage != next {
                return stage.rawValue < next.rawValue
            }
            return (timestamp, writer) < (other.timestamp, other.writer)
        }

        func merge(into concurrent: inout [Event]) {
            guard !concurrent.contains(where: { $0.observes(self) }) else { return }
            concurrent.removeAll(where: observes)
            concurrent.append(self)
        }
    }

    private struct State {
        var clock: [String: Int] = [:]
        var seeds: [String: Event] = [:]
        var changes: [String: [String: [Event]]] = [:]
        var selections: [String: Set<String>] = [:]
        var defaultSeed: Event?
        var defaults: [Event] = []
        var deleted: Set<String> = []

        mutating func apply(_ event: Event) {
            clock.merge(event.clock, uniquingKeysWith: max)
            switch event.change {
            case let .baseline(key, ids, _):
                guard seeds[key]?.precedes(event) != false else { return }
                seeds[key] = event
                selections[key] = ids
                for (id, events) in changes[key] ?? [:] {
                    resolve(key: key, id: id, events: events)
                }
            case let .set(key, ids, _):
                for id in ids {
                    event.merge(into: &changes[key, default: [:]][id, default: []])
                    resolve(key: key, id: id, events: changes[key]?[id] ?? [])
                }
            case let .preferred(_, _, seed):
                if seed {
                    if defaultSeed?.precedes(event) != false { defaultSeed = event }
                } else {
                    event.merge(into: &defaults)
                }
            case let .delete(providerID):
                deleted.insert(providerID)
            }
        }

        private mutating func resolve(key: String, id: String, events: [Event]) {
            for event in events {
                if case .set(_, _, false) = event.change {
                    selections[key]?.remove(id)
                    return
                }
            }
            selections[key, default: []].insert(id)
        }
    }

    private let writer: String
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var payloads = Set<Data>()
    private var state = State()
    private(set) var isLoaded = false
    var deletedProviderIDs: Set<String> { state.deleted }

    init(writer: String = UUID().uuidString) {
        self.writer = writer
    }

    func load(in context: ModelContext) {
        let sameContext = self.context === context
        self.context = context
        do {
            let records = try context.fetch(FetchDescriptor<AIModelPreferenceRecord>())
            let incoming = Set(records.map(\.payload))
            if isLoaded, sameContext, incoming == payloads { return }
            var loaded = State()
            let decoder = JSONDecoder()
            for payload in incoming {
                guard let event = try? decoder.decode(Event.self, from: payload), event.valid else {
                    Self.log.error("模型偏好记录无效")
                    continue
                }
                loaded.apply(event)
            }
            payloads = incoming
            state = loaded
            isLoaded = true
        } catch {
            isLoaded = false
            Self.log.error("读取模型偏好失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    func seed(key: String, selected: Set<String>, timestamp: Date) {
        guard state.changes[key] == nil, !state.deleted.contains(key) else { return }
        if let existing = state.seeds[key] {
            guard case .baseline(_, _, .imported) = existing.change, existing.timestamp < timestamp else { return }
        }
        append(.baseline(key: key, ids: selected, stage: .imported), timestamp: timestamp)
    }

    func set(key: String, ids: Set<String>, selected: Bool) {
        guard !ids.isEmpty, !state.deleted.contains(key) else { return }
        if case .baseline(_, _, .imported) = state.seeds[key]?.change {
            append(.baseline(key: key, ids: self.selected(key: key), stage: .edited))
            guard isLoaded else { return }
        }
        append(.set(key: key, ids: ids, selected: selected))
    }

    func selected(key: String) -> Set<String> {
        guard !state.deleted.contains(key) else { return [] }
        return state.selections[key] ?? []
    }

    func seedDefault(providerID: String, modelID: String, timestamp: Date) {
        guard state.defaults.isEmpty else { return }
        if let existing = state.defaultSeed, existing.timestamp >= timestamp { return }
        append(.preferred(providerID: providerID, modelID: modelID, seed: true), timestamp: timestamp)
    }

    func setDefault(providerID: String, modelID: String) {
        guard !state.deleted.contains(providerID) else { return }
        append(.preferred(providerID: providerID, modelID: modelID, seed: false))
    }

    func deleteProvider(id: String) {
        guard !state.deleted.contains(id) else { return }
        append(.delete(providerID: id))
    }

    var preferred: (providerID: String, modelID: String)? {
        let event = state.defaults.max { $0.precedes($1) } ?? state.defaultSeed
        if case let .preferred(id, model, _) = event?.change, !state.deleted.contains(id) {
            return (id, model)
        }
        if event == nil { return nil }
        return ("deepseek", "")
    }

    private func append(_ change: Change, timestamp: Date = .now) {
        guard let context, change.valid else { return }
        if !isLoaded { load(in: context) }
        guard isLoaded else { return }
        var clock = state.clock
        clock[writer, default: 0] += 1
        let event = Event(writer: writer, clock: clock, timestamp: timestamp, change: change)
        do {
            let record = AIModelPreferenceRecord(payload: try JSONEncoder().encode(event))
            context.insert(record)
            do {
                try context.save()
            } catch {
                context.delete(record)
                throw error
            }
            payloads.insert(record.payload)
            state.apply(event)
        } catch {
            isLoaded = false
            Self.log.error("保存模型偏好失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
