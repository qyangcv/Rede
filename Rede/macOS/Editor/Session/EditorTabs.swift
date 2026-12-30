import Foundation

nonisolated struct EditorTabState: Equatable, Sendable {
    let entryID: EntryID
    var generation: Int
    var confirmedRevision: Int
    var pendingRevision: Int
    var isLoadedInBridge: Bool

    var hasUnconfirmedEdits: Bool {
        pendingRevision > confirmedRevision
    }

    var confirmedVersion: EditorDocumentVersion {
        EditorDocumentVersion(generation: generation, revision: confirmedRevision)
    }
}

nonisolated struct EditorTabList: Equatable, Sendable {
    private(set) var order: [EntryID] = []
    private(set) var states: [EntryID: EditorTabState] = [:]
    private(set) var activeEntryID: EntryID?
    private var nextGenerationByEntryID: [EntryID: Int] = [:]

    var isEmpty: Bool { order.isEmpty }

    var hasUnconfirmedEdits: Bool {
        states.values.contains(where: \.hasUnconfirmedEdits)
    }

    func state(for entryID: EntryID) -> EditorTabState? {
        states[entryID]
    }

    func contains(_ entryID: EntryID) -> Bool {
        states[entryID] != nil
    }

    mutating func open(_ entryID: EntryID, activate: Bool = true) -> EditorTabState {
        if let existing = states[entryID] {
            if activate { activeEntryID = entryID }
            return existing
        }
        let generation = nextGenerationByEntryID[entryID] ?? 1
        nextGenerationByEntryID[entryID] = generation + 1
        let state = EditorTabState(
            entryID: entryID,
            generation: generation,
            confirmedRevision: 0,
            pendingRevision: 0,
            isLoadedInBridge: false
        )
        order.append(entryID)
        states[entryID] = state
        if activate { activeEntryID = entryID }
        return state
    }

    mutating func restore(order restoredOrder: [EntryID], activeEntryID restoredActive: EntryID?) {
        order.removeAll()
        states.removeAll()
        for entryID in restoredOrder where states[entryID] == nil {
            let generation = nextGenerationByEntryID[entryID] ?? 1
            nextGenerationByEntryID[entryID] = generation + 1
            order.append(entryID)
            states[entryID] = EditorTabState(
                entryID: entryID,
                generation: generation,
                confirmedRevision: 0,
                pendingRevision: 0,
                isLoadedInBridge: false
            )
        }
        if let restoredActive, states[restoredActive] != nil {
            activeEntryID = restoredActive
        } else {
            activeEntryID = order.first
        }
    }

    mutating func activate(_ entryID: EntryID) {
        guard states[entryID] != nil else { return }
        activeEntryID = entryID
    }

    @discardableResult
    mutating func close(_ entryID: EntryID) -> EntryID? {
        guard let index = order.firstIndex(of: entryID) else { return activeEntryID }
        order.remove(at: index)
        states.removeValue(forKey: entryID)
        if activeEntryID == entryID {
            if index < order.count {
                activeEntryID = order[index]
            } else {
                activeEntryID = order.last
            }
        }
        return activeEntryID
    }

    mutating func markLoaded(_ entryID: EntryID, generation: Int, revision: Int) {
        guard var state = states[entryID] else { return }
        state.generation = generation
        state.confirmedRevision = revision
        state.pendingRevision = max(state.pendingRevision, revision)
        state.isLoadedInBridge = true
        states[entryID] = state
        nextGenerationByEntryID[entryID] = max(nextGenerationByEntryID[entryID] ?? 1, generation + 1)
    }

    mutating func markPendingChange(_ entryID: EntryID, generation: Int, revision: Int) {
        guard var state = states[entryID], state.generation == generation else { return }
        if revision > state.pendingRevision {
            state.pendingRevision = revision
            states[entryID] = state
        }
    }

    mutating func markConfirmedSnapshot(_ entryID: EntryID, generation: Int, revision: Int) -> Bool {
        guard var state = states[entryID], state.generation == generation else { return false }
        guard revision >= state.confirmedRevision else { return false }
        state.confirmedRevision = revision
        state.pendingRevision = max(state.pendingRevision, revision)
        states[entryID] = state
        return true
    }

    mutating func bumpGeneration(for entryID: EntryID) -> EditorTabState? {
        guard var state = states[entryID] else { return nil }
        let nextGen = max(state.generation + 1, nextGenerationByEntryID[entryID] ?? (state.generation + 1))
        state.generation = nextGen
        state.confirmedRevision = 0
        state.pendingRevision = 0
        states[entryID] = state
        nextGenerationByEntryID[entryID] = nextGen + 1
        return state
    }

    mutating func markAllUnloaded() {
        for id in order {
            guard var state = states[id] else { continue }
            state.isLoadedInBridge = false
            states[id] = state
        }
    }

    func confirmedVersionsForBridge() -> [String: EditorDocumentVersion] {
        var result: [String: EditorDocumentVersion] = [:]
        for (id, state) in states where state.isLoadedInBridge {
            result[id.uuidString] = state.confirmedVersion
        }
        return result
    }
}
