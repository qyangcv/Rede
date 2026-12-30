import Foundation
import Observation

nonisolated struct PreparedWorkspaceBaseline: Sendable {
    let baseArchive: BaseArchive
    let package: EpubPackage
    let pathByEntryID: [EntryID: String]
    let entryIDByPath: [String: EntryID]
    let originalPathByEntryID: [EntryID: String]
    let entriesByID: [EntryID: WorkspaceEntry]
}

@Observable
@MainActor
final class EpubWorkspace {
    let workspaceID: UUID
    let bookID: String
    private(set) var baseArchive: BaseArchive
    private(set) var workspaceRevision: Int
    private(set) var snapshot: WorkspaceSnapshot

    private var pathByEntryID: [EntryID: String] = [:]
    private var entryIDByPath: [String: EntryID] = [:]
    private var originalPathByEntryID: [EntryID: String] = [:]
    private var overlays: [EntryID: OverlayEntry] = [:]
    private var baselineTextCache: [EntryID: TextDocument] = [:]
    private var currentContainerOPFPath: String

    var baseDigest: String { baseArchive.digest }
    var package: EpubPackage { snapshot.package }
    var packageParseError: String? { snapshot.packageParseError }
    var isDirty: Bool { snapshot.hasModifications }
    var changedEntryIDs: Set<EntryID> { snapshot.changedEntryIDs }
    var restrictions: [EpubRestriction] { baseArchive.inventory.restrictions }
    var isEditingBlocked: Bool { baseArchive.inventory.blocksEditing }

    nonisolated static func prepareBaselineArchive(
        from data: Data,
        precomputedDigest: String? = nil
    ) throws -> BaseArchive {
        try BaseArchive(data: data, precomputedDigest: precomputedDigest)
    }

    nonisolated static func prepareBaseline(
        from data: Data,
        precomputedDigest: String? = nil,
        existingEntryIDByPath: [String: EntryID] = [:]
    ) throws -> PreparedWorkspaceBaseline {
        let baseArchive = try BaseArchive(data: data, precomputedDigest: precomputedDigest)
        return try buildPreparedBaseline(
            baseArchive: baseArchive,
            existingEntryIDByPath: existingEntryIDByPath,
            precomputedPackage: nil
        )
    }

    nonisolated static func prepareBaseline(
        baseArchive: BaseArchive,
        existingEntryIDByPath: [String: EntryID] = [:],
        precomputedPackage: EpubPackage? = nil
    ) throws -> PreparedWorkspaceBaseline {
        try buildPreparedBaseline(
            baseArchive: baseArchive,
            existingEntryIDByPath: existingEntryIDByPath,
            precomputedPackage: precomputedPackage
        )
    }

    init(bookID: String, epubData: Data, precomputedDigest: String? = nil, workspaceID: UUID = UUID()) throws {
        let baseline = try Self.prepareBaseline(
            from: epubData,
            precomputedDigest: precomputedDigest
        )
        self.workspaceID = workspaceID
        self.bookID = bookID
        self.baseArchive = baseline.baseArchive
        self.workspaceRevision = 1
        self.pathByEntryID = baseline.pathByEntryID
        self.entryIDByPath = baseline.entryIDByPath
        self.originalPathByEntryID = baseline.originalPathByEntryID
        self.currentContainerOPFPath = baseline.baseArchive.inventory.primaryOPFPath
        self.snapshot = WorkspaceSnapshot(
            workspaceID: workspaceID,
            bookID: bookID,
            revision: 1,
            baseArchive: baseline.baseArchive,
            baseDigest: baseline.baseArchive.digest,
            entriesByID: baseline.entriesByID,
            entryIDByPath: baseline.entryIDByPath,
            overlays: [:],
            package: baseline.package,
            packageParseError: nil,
            changedEntryIDs: [],
            changedPaths: [],
            digest: baseline.baseArchive.digest
        )
    }

    init(bookID: String, preparedBaseline: PreparedWorkspaceBaseline, workspaceID: UUID = UUID()) {
        self.workspaceID = workspaceID
        self.bookID = bookID
        self.baseArchive = preparedBaseline.baseArchive
        self.workspaceRevision = 1
        self.pathByEntryID = preparedBaseline.pathByEntryID
        self.entryIDByPath = preparedBaseline.entryIDByPath
        self.originalPathByEntryID = preparedBaseline.originalPathByEntryID
        self.currentContainerOPFPath = preparedBaseline.baseArchive.inventory.primaryOPFPath
        self.snapshot = WorkspaceSnapshot(
            workspaceID: workspaceID,
            bookID: bookID,
            revision: 1,
            baseArchive: preparedBaseline.baseArchive,
            baseDigest: preparedBaseline.baseArchive.digest,
            entriesByID: preparedBaseline.entriesByID,
            entryIDByPath: preparedBaseline.entryIDByPath,
            overlays: [:],
            package: preparedBaseline.package,
            packageParseError: nil,
            changedEntryIDs: [],
            changedPaths: [],
            digest: preparedBaseline.baseArchive.digest
        )
    }

    func makeSnapshot() -> WorkspaceSnapshot {
        snapshot
    }

    func entry(for id: EntryID) -> WorkspaceEntry? {
        snapshot.entry(for: id)
    }

    func entry(at path: String) -> WorkspaceEntry? {
        snapshot.entry(at: path)
    }

    func entryID(at path: String) -> EntryID? {
        snapshot.entryID(at: path)
    }

    func textDocument(for id: EntryID) throws -> TextDocument {
        if let overlay = overlays[id] {
            switch overlay.payload {
            case .text(let document):
                return document
            case .binary(let bytes):
                return try TextDocument(data: bytes)
            case .deleted:
                throw WorkspaceError.entryNotFound(id)
            }
        }
        return try loadBaselineTextDocument(for: id)
    }

    @discardableResult
    func updateText(_ text: String, for id: EntryID) throws -> Bool {
        try apply(.updateText(entryID: id, text: text))
    }

    @discardableResult
    func apply(_ edit: WorkspaceEdit) throws -> Bool {
        if isEditingBlocked {
            throw WorkspaceError.editingBlocked(restrictions)
        }
        guard !edit.operations.isEmpty else { return false }

        var nextPathByID = pathByEntryID
        var nextIDByPath = entryIDByPath
        let nextOriginalByID = originalPathByEntryID
        var nextOverlays = overlays
        var didChange = false
        var requiresStructuralRebuild = false
        var touchedEntryIDs = Set<EntryID>()

        let structuralPaths = currentStructuralPaths()

        for operation in edit.operations {
            switch operation {
            case .replaceText(let id, let newText):
                guard let currentPath = nextPathByID[id] else {
                    throw WorkspaceError.entryNotFound(id)
                }
                if let entry = snapshot.entry(for: id), !entry.isEditable {
                    throw WorkspaceError.entryNotEditable(currentPath)
                }
                if let existing = nextOverlays[id] {
                    switch existing.payload {
                    case .deleted:
                        throw WorkspaceError.entryNotFound(id)
                    case .text(let existingDoc):
                        let updatedDoc = existingDoc.updatingText(newText)
                        if updatedDoc == existingDoc {
                            continue
                        }
                        if let originalPath = existing.originalPath,
                           originalPath == existing.currentPath,
                           !updatedDoc.isModified {
                            nextOverlays.removeValue(forKey: id)
                        } else {
                            nextOverlays[id] = OverlayEntry(
                                entryID: id,
                                originalPath: existing.originalPath,
                                currentPath: existing.currentPath,
                                mediaType: existing.mediaType,
                                payload: .text(updatedDoc)
                            )
                        }
                        didChange = true
                        touchedEntryIDs.insert(id)
                    case .binary(let bytes):
                        let baseDoc = try TextDocument(data: bytes)
                        let updatedDoc = baseDoc.updatingText(newText)
                        nextOverlays[id] = OverlayEntry(
                            entryID: id,
                            originalPath: existing.originalPath,
                            currentPath: existing.currentPath,
                            mediaType: existing.mediaType,
                            payload: .text(updatedDoc)
                        )
                        didChange = true
                        touchedEntryIDs.insert(id)
                    }
                } else {
                    let baseDoc = try loadBaselineTextDocument(for: id)
                    let updatedDoc = baseDoc.updatingText(newText)
                    guard updatedDoc.isModified else { continue }
                    nextOverlays[id] = OverlayEntry(
                        entryID: id,
                        originalPath: nextOriginalByID[id],
                        currentPath: currentPath,
                        mediaType: snapshot.entry(for: id)?.mediaType,
                        payload: .text(updatedDoc)
                    )
                    didChange = true
                    touchedEntryIDs.insert(id)
                }
                if structuralPaths.contains(currentPath) {
                    requiresStructuralRebuild = true
                }

            case .addText(let rawPath, let mediaType, let text, let encoding, let hasBOM, let lineEnding):
                let path = EpubPathResolver.normalize(rawPath)
                guard EpubPathResolver.isSafeArchivePath(path) else {
                    throw WorkspaceError.invalidPath(rawPath)
                }
                if baseArchive.inventory.restrictedEntryPaths.contains(path) || path == "mimetype" {
                    throw WorkspaceError.entryNotEditable(path)
                }
                if let existingID = nextIDByPath[path], nextOverlays[existingID]?.isDeleted != true {
                    throw WorkspaceError.pathAlreadyExists(path)
                }
                let id = EntryID()
                let doc = TextDocument(text: text, encoding: encoding, hasBOM: hasBOM, lineEnding: lineEnding)
                nextPathByID[id] = path
                nextIDByPath[path] = id
                nextOverlays[id] = OverlayEntry(
                    entryID: id,
                    originalPath: nil,
                    currentPath: path,
                    mediaType: mediaType,
                    payload: .text(doc)
                )
                didChange = true
                requiresStructuralRebuild = true
                touchedEntryIDs.insert(id)

            case .addBinary(let rawPath, let mediaType, let data):
                let path = EpubPathResolver.normalize(rawPath)
                guard EpubPathResolver.isSafeArchivePath(path) else {
                    throw WorkspaceError.invalidPath(rawPath)
                }
                if baseArchive.inventory.restrictedEntryPaths.contains(path) || path == "mimetype" {
                    throw WorkspaceError.entryNotEditable(path)
                }
                if let existingID = nextIDByPath[path], nextOverlays[existingID]?.isDeleted != true {
                    throw WorkspaceError.pathAlreadyExists(path)
                }
                let id = EntryID()
                nextPathByID[id] = path
                nextIDByPath[path] = id
                nextOverlays[id] = OverlayEntry(
                    entryID: id,
                    originalPath: nil,
                    currentPath: path,
                    mediaType: mediaType,
                    payload: .binary(data)
                )
                didChange = true
                requiresStructuralRebuild = true
                touchedEntryIDs.insert(id)

            case .replaceBinary(let id, let data):
                guard let currentPath = nextPathByID[id] else {
                    throw WorkspaceError.entryNotFound(id)
                }
                let originalPath = nextOriginalByID[id]
                if isPathRestricted(currentPath, originalPath: originalPath) || currentPath == "mimetype" {
                    throw WorkspaceError.entryNotEditable(currentPath)
                }
                if let originalPath,
                   originalPath == currentPath,
                   let baseBytes = try? baseArchive.data(at: originalPath),
                   baseBytes == data {
                    if nextOverlays.removeValue(forKey: id) != nil {
                        didChange = true
                        touchedEntryIDs.insert(id)
                        if structuralPaths.contains(currentPath) {
                            requiresStructuralRebuild = true
                        }
                    }
                    continue
                }
                let mediaType = nextOverlays[id]?.mediaType ?? snapshot.entry(for: id)?.mediaType
                let newOverlay = OverlayEntry(
                    entryID: id,
                    originalPath: originalPath,
                    currentPath: currentPath,
                    mediaType: mediaType,
                    payload: .binary(data)
                )
                if nextOverlays[id] != newOverlay {
                    nextOverlays[id] = newOverlay
                    didChange = true
                    touchedEntryIDs.insert(id)
                }
                if structuralPaths.contains(currentPath) {
                    requiresStructuralRebuild = true
                }

            case .remove(let id):
                guard let currentPath = nextPathByID[id] else {
                    throw WorkspaceError.entryNotFound(id)
                }
                let originalPath = nextOriginalByID[id]
                if currentPath == "mimetype"
                    || currentPath == baseArchive.inventory.containerPath
                    || isPathRestricted(currentPath, originalPath: originalPath) {
                    throw WorkspaceError.entryNotEditable(currentPath)
                }
                nextIDByPath.removeValue(forKey: currentPath)
                if let originalPath {
                    nextOverlays[id] = OverlayEntry(
                        entryID: id,
                        originalPath: originalPath,
                        currentPath: currentPath,
                        mediaType: snapshot.entry(for: id)?.mediaType,
                        payload: .deleted
                    )
                } else {
                    nextPathByID.removeValue(forKey: id)
                    nextOverlays.removeValue(forKey: id)
                }
                didChange = true
                requiresStructuralRebuild = true
                touchedEntryIDs.insert(id)

            case .rename(let id, let rawNewPath):
                guard let currentPath = nextPathByID[id] else {
                    throw WorkspaceError.entryNotFound(id)
                }
                let originalPath = nextOriginalByID[id]
                if currentPath == "mimetype"
                    || currentPath == baseArchive.inventory.containerPath
                    || isPathRestricted(currentPath, originalPath: originalPath) {
                    throw WorkspaceError.entryNotEditable(currentPath)
                }
                let newPath = EpubPathResolver.normalize(rawNewPath)
                guard EpubPathResolver.isSafeArchivePath(newPath) else {
                    throw WorkspaceError.invalidPath(rawNewPath)
                }
                if newPath == "mimetype"
                    || newPath == baseArchive.inventory.containerPath
                    || baseArchive.inventory.restrictedEntryPaths.contains(newPath) {
                    throw WorkspaceError.entryNotEditable(newPath)
                }
                if currentPath == newPath {
                    continue
                }
                if let occupiedID = nextIDByPath[newPath],
                   occupiedID != id,
                   nextOverlays[occupiedID]?.isDeleted != true {
                    throw WorkspaceError.pathAlreadyExists(newPath)
                }
                nextIDByPath.removeValue(forKey: currentPath)
                nextPathByID[id] = newPath
                nextIDByPath[newPath] = id

                if let existing = nextOverlays[id] {
                    if let originalPath, originalPath == newPath {
                        switch existing.payload {
                        case .text(let doc) where !doc.isModified:
                            nextOverlays.removeValue(forKey: id)
                        case .binary(let bytes) where (try? baseArchive.data(at: originalPath)) == bytes:
                            nextOverlays.removeValue(forKey: id)
                        default:
                            nextOverlays[id] = OverlayEntry(
                                entryID: id,
                                originalPath: originalPath,
                                currentPath: newPath,
                                mediaType: existing.mediaType,
                                payload: existing.payload,
                                payloadDigest: existing.payloadDigest
                            )
                        }
                    } else {
                        nextOverlays[id] = OverlayEntry(
                            entryID: id,
                            originalPath: originalPath,
                            currentPath: newPath,
                            mediaType: existing.mediaType,
                            payload: existing.payload,
                            payloadDigest: existing.payloadDigest
                        )
                    }
                } else if let originalPath {
                    let rawData = try baseArchive.data(at: originalPath)
                    let mediaType = snapshot.entry(for: id)?.mediaType
                    let kind = WorkspaceEntryKind.detect(path: newPath, mediaType: mediaType)
                    let payload: OverlayPayload
                    if kind.isTextEditable, let doc = try? TextDocument(data: rawData) {
                        payload = .text(doc)
                    } else {
                        payload = .binary(rawData)
                    }
                    nextOverlays[id] = OverlayEntry(
                        entryID: id,
                        originalPath: originalPath,
                        currentPath: newPath,
                        mediaType: mediaType,
                        payload: payload
                    )
                }
                didChange = true
                requiresStructuralRebuild = true
                touchedEntryIDs.insert(id)
            }
        }

        guard didChange else { return false }

        pathByEntryID = nextPathByID
        entryIDByPath = nextIDByPath
        originalPathByEntryID = nextOriginalByID
        overlays = nextOverlays
        workspaceRevision += 1

        if !requiresStructuralRebuild {
            snapshot = buildIncrementalSnapshot(
                revision: workspaceRevision,
                touchedEntryIDs: touchedEntryIDs
            )
        } else {
            let built = try Self.buildSnapshot(
                workspaceID: workspaceID,
                bookID: bookID,
                revision: workspaceRevision,
                baseArchive: baseArchive,
                pathByEntryID: pathByEntryID,
                entryIDByPath: entryIDByPath,
                originalPathByEntryID: originalPathByEntryID,
                overlays: overlays,
                fallbackPackage: snapshot.package
            )
            snapshot = built.snapshot
            currentContainerOPFPath = built.containerOPFPath
        }
        return true
    }

    func revert(entryID id: EntryID) throws {
        guard let overlay = overlays[id] else { return }

        let structuralPaths = currentStructuralPaths()
        let isStructuralChange = overlay.isAdded
            || overlay.isDeleted
            || overlay.isRenamed
            || structuralPaths.contains(overlay.currentPath)
            || (overlay.originalPath.map { structuralPaths.contains($0) } ?? false)

        if let originalPath = overlay.originalPath {
            if let occupiedID = entryIDByPath[originalPath], occupiedID != id {
                throw WorkspaceError.pathAlreadyExists(originalPath)
            }
            if let currentPath = pathByEntryID[id] {
                entryIDByPath.removeValue(forKey: currentPath)
            }
            pathByEntryID[id] = originalPath
            entryIDByPath[originalPath] = id
            overlays.removeValue(forKey: id)
        } else {
            if let currentPath = pathByEntryID[id] {
                entryIDByPath.removeValue(forKey: currentPath)
            }
            pathByEntryID.removeValue(forKey: id)
            overlays.removeValue(forKey: id)
        }

        workspaceRevision += 1
        if !isStructuralChange {
            snapshot = buildIncrementalSnapshot(
                revision: workspaceRevision,
                touchedEntryIDs: [id]
            )
        } else {
            let built = try Self.buildSnapshot(
                workspaceID: workspaceID,
                bookID: bookID,
                revision: workspaceRevision,
                baseArchive: baseArchive,
                pathByEntryID: pathByEntryID,
                entryIDByPath: entryIDByPath,
                originalPathByEntryID: originalPathByEntryID,
                overlays: overlays,
                fallbackPackage: snapshot.package
            )
            snapshot = built.snapshot
            currentContainerOPFPath = built.containerOPFPath
        }
    }

    func revertAll() throws {
        guard !overlays.isEmpty else { return }

        let structuralPaths = currentStructuralPaths()
        let hasStructuralChange = overlays.values.contains { overlay in
            overlay.isAdded
                || overlay.isDeleted
                || overlay.isRenamed
                || structuralPaths.contains(overlay.currentPath)
                || (overlay.originalPath.map { structuralPaths.contains($0) } ?? false)
        }
        let touchedIDs = Set(overlays.keys)

        var restoredPathByID: [EntryID: String] = [:]
        var restoredIDByPath: [String: EntryID] = [:]
        var restoredOriginalByID: [EntryID: String] = [:]

        for (id, originalPath) in originalPathByEntryID {
            restoredPathByID[id] = originalPath
            restoredIDByPath[originalPath] = id
            restoredOriginalByID[id] = originalPath
        }

        pathByEntryID = restoredPathByID
        entryIDByPath = restoredIDByPath
        originalPathByEntryID = restoredOriginalByID
        overlays = [:]
        workspaceRevision += 1

        if !hasStructuralChange {
            snapshot = buildIncrementalSnapshot(
                revision: workspaceRevision,
                touchedEntryIDs: touchedIDs
            )
        } else {
            let built = try Self.buildSnapshot(
                workspaceID: workspaceID,
                bookID: bookID,
                revision: workspaceRevision,
                baseArchive: baseArchive,
                pathByEntryID: pathByEntryID,
                entryIDByPath: entryIDByPath,
                originalPathByEntryID: originalPathByEntryID,
                overlays: overlays,
                fallbackPackage: snapshot.package
            )
            snapshot = built.snapshot
            currentContainerOPFPath = built.containerOPFPath
        }
    }

    func advanceBaseline(to newEpubData: Data, precomputedDigest: String? = nil) throws {
        let prepared = try Self.prepareBaseline(
            from: newEpubData,
            precomputedDigest: precomputedDigest,
            existingEntryIDByPath: entryIDByPath
        )
        installPreparedBaseline(prepared)
    }

    func installPreparedBaseline(_ baseline: PreparedWorkspaceBaseline) {
        let nextRevision = workspaceRevision + 1
        self.baseArchive = baseline.baseArchive
        self.pathByEntryID = baseline.pathByEntryID
        self.entryIDByPath = baseline.entryIDByPath
        self.originalPathByEntryID = baseline.originalPathByEntryID
        self.currentContainerOPFPath = baseline.baseArchive.inventory.primaryOPFPath
        self.overlays = [:]
        self.baselineTextCache = [:]
        self.currentContainerOPFPath = baseline.baseArchive.inventory.primaryOPFPath
        self.workspaceRevision = nextRevision
        self.snapshot = WorkspaceSnapshot(
            workspaceID: workspaceID,
            bookID: bookID,
            revision: nextRevision,
            baseArchive: baseline.baseArchive,
            baseDigest: baseline.baseArchive.digest,
            entriesByID: baseline.entriesByID,
            entryIDByPath: baseline.entryIDByPath,
            overlays: [:],
            package: baseline.package,
            packageParseError: nil,
            changedEntryIDs: [],
            changedPaths: [],
            digest: baseline.baseArchive.digest
        )
    }

    func installPreparedBaseline(_ newBaseArchive: BaseArchive, precomputedPackage: EpubPackage) {
        let existingIDByCurrentPath = entryIDByPath
        var nextPathByID: [EntryID: String] = [:]
        var nextIDByPath: [String: EntryID] = [:]
        var nextOriginalByID: [EntryID: String] = [:]

        for record in newBaseArchive.inventory.entries {
            guard nextIDByPath[record.path] == nil else { continue }
            let id = existingIDByCurrentPath[record.path] ?? EntryID()
            nextPathByID[id] = record.path
            nextIDByPath[record.path] = id
            nextOriginalByID[id] = record.path
        }

        let reboundPackage = precomputedPackage.rebindingEntryIDs { path in
            nextIDByPath[path] ?? nextIDByPath[EpubPathResolver.normalize(path)]
        }
        let entriesByID = Self.buildUnmodifiedEntries(
            baseArchive: newBaseArchive,
            pathByEntryID: nextPathByID,
            package: reboundPackage
        )
        let baseline = PreparedWorkspaceBaseline(
            baseArchive: newBaseArchive,
            package: reboundPackage,
            pathByEntryID: nextPathByID,
            entryIDByPath: nextIDByPath,
            originalPathByEntryID: nextOriginalByID,
            entriesByID: entriesByID
        )
        installPreparedBaseline(baseline)
    }

    @discardableResult
    func restoreDraft(_ draft: EditorDraft) throws -> Set<EntryID> {
        if isEditingBlocked {
            throw WorkspaceError.editingBlocked(restrictions)
        }
        var operations: [WorkspaceEditOperation] = []
        var restoredPaths = Set<String>()

        for item in draft.metadata.entries {
            let lookupPath = item.originalPath ?? item.path
            if item.isDeleted {
                if let existingID = entryID(at: lookupPath) {
                    operations.append(.remove(entryID: existingID))
                    restoredPaths.insert(lookupPath)
                }
                continue
            }

            guard let bytes = draft.payloads[item.entryID] else {
                throw WorkspaceError.draftRestoreFailed("缺少条目数据：\(item.path)")
            }

            if let existingID = entryID(at: lookupPath) {
                if let originalPath = item.originalPath, originalPath != item.path {
                    operations.append(.rename(entryID: existingID, newPath: item.path))
                }
                if item.isText {
                    let doc = try TextDocument(data: bytes)
                    operations.append(.replaceText(entryID: existingID, text: doc.currentText))
                } else {
                    operations.append(.replaceBinary(entryID: existingID, data: bytes))
                }
                restoredPaths.insert(item.path)
            } else {
                let mediaType = item.mediaType ?? EpubMediaType.infer(for: item.path)
                if item.isText {
                    let doc = try TextDocument(data: bytes)
                    operations.append(
                        .addText(
                            path: item.path,
                            mediaType: mediaType,
                            text: doc.currentText,
                            encoding: item.encoding ?? doc.originalEncoding,
                            hasBOM: item.hasBOM ?? doc.hasBOM,
                            lineEnding: item.lineEnding ?? doc.lineEnding
                        )
                    )
                } else {
                    operations.append(.addBinary(path: item.path, mediaType: mediaType, data: bytes))
                }
                restoredPaths.insert(item.path)
            }
        }

        if !operations.isEmpty {
            try apply(WorkspaceEdit(label: "恢复草稿", operations: operations))
        }

        var restoredIDs = Set<EntryID>()
        for path in restoredPaths {
            if let id = entryID(at: path) {
                restoredIDs.insert(id)
            }
        }
        return restoredIDs
    }

    private func isPathRestricted(_ currentPath: String, originalPath: String?) -> Bool {
        let restricted = baseArchive.inventory.restrictedEntryPaths
        if restricted.contains(currentPath) { return true }
        if let originalPath, restricted.contains(originalPath) { return true }
        return false
    }

    private func currentStructuralPaths() -> Set<String> {
        var paths: Set<String> = [
            baseArchive.inventory.containerPath,
            snapshot.package.opfPath,
            currentContainerOPFPath
        ]
        if let navPath = snapshot.package.navPath { paths.insert(navPath) }
        if let ncxPath = snapshot.package.ncxPath { paths.insert(ncxPath) }
        if let tocSourcePath = snapshot.package.tocSourcePath { paths.insert(tocSourcePath) }
        return paths
    }

    private func buildIncrementalSnapshot(
        revision: Int,
        touchedEntryIDs: Set<EntryID>
    ) -> WorkspaceSnapshot {
        var entriesByID = snapshot.entriesByID
        var changedEntryIDs = snapshot.changedEntryIDs

        for id in touchedEntryIDs {
            guard let existing = entriesByID[id] else { continue }
            let state: WorkspaceEntryState
            if let overlay = overlays[id] {
                changedEntryIDs.insert(id)
                if overlay.isDeleted {
                    state = .removed
                } else if overlay.isAdded {
                    state = .added
                } else if let orig = overlay.originalPath, orig != overlay.currentPath {
                    state = .renamed(from: orig)
                } else {
                    state = .modified
                }
            } else {
                changedEntryIDs.remove(id)
                state = .unmodified
            }

            entriesByID[id] = WorkspaceEntry(
                id: existing.id,
                path: existing.path,
                originalPath: existing.originalPath,
                mediaType: existing.mediaType,
                kind: existing.kind,
                state: state,
                isManifested: existing.isManifested,
                isRestricted: existing.isRestricted
            )
        }

        var changedPaths = Set<String>()
        for overlay in overlays.values {
            changedPaths.insert(overlay.currentPath)
            if let orig = overlay.originalPath {
                changedPaths.insert(orig)
            }
        }

        let digest = WorkspaceSnapshot.computeDigest(baseDigest: baseArchive.digest, overlays: overlays)

        return WorkspaceSnapshot(
            workspaceID: workspaceID,
            bookID: bookID,
            revision: revision,
            baseArchive: baseArchive,
            baseDigest: baseArchive.digest,
            entriesByID: entriesByID,
            entryIDByPath: entryIDByPath,
            overlays: overlays,
            package: snapshot.package,
            packageParseError: snapshot.packageParseError,
            changedEntryIDs: changedEntryIDs,
            changedPaths: changedPaths,
            digest: digest
        )
    }

    private func loadBaselineTextDocument(for id: EntryID) throws -> TextDocument {
        if let cached = baselineTextCache[id] {
            return cached
        }
        guard let originalPath = originalPathByEntryID[id] else {
            throw WorkspaceError.entryNotFound(id)
        }
        let rawData = try baseArchive.data(at: originalPath)
        let doc = try TextDocument(data: rawData)
        baselineTextCache[id] = doc
        return doc
    }

    nonisolated private static func buildPreparedBaseline(
        baseArchive: BaseArchive,
        existingEntryIDByPath: [String: EntryID],
        precomputedPackage: EpubPackage?
    ) throws -> PreparedWorkspaceBaseline {
        var pathByID: [EntryID: String] = [:]
        var idByPath: [String: EntryID] = [:]
        var originalByID: [EntryID: String] = [:]
        var activePaths: [String] = []
        activePaths.reserveCapacity(baseArchive.inventory.entries.count)

        for record in baseArchive.inventory.entries {
            guard idByPath[record.path] == nil else { continue }
            let id = existingEntryIDByPath[record.path] ?? EntryID()
            pathByID[id] = record.path
            idByPath[record.path] = id
            originalByID[id] = record.path
            activePaths.append(record.path)
        }

        let resolveID: (String) -> EntryID? = { path in
            idByPath[path] ?? idByPath[EpubPathResolver.normalize(path)]
        }

        let package: EpubPackage
        if let precomputedPackage {
            package = precomputedPackage.rebindingEntryIDs(resolveID)
        } else {
            package = try EpubPackage.parse(
                containerPath: baseArchive.inventory.containerPath,
                rootfiles: baseArchive.inventory.rootfiles,
                opfPath: baseArchive.inventory.primaryOPFPath,
                allPaths: activePaths,
                entryIDForPath: resolveID,
                readData: { path in try baseArchive.data(at: path) }
            )
        }

        let entriesByID = buildUnmodifiedEntries(
            baseArchive: baseArchive,
            pathByEntryID: pathByID,
            package: package
        )

        return PreparedWorkspaceBaseline(
            baseArchive: baseArchive,
            package: package,
            pathByEntryID: pathByID,
            entryIDByPath: idByPath,
            originalPathByEntryID: originalByID,
            entriesByID: entriesByID
        )
    }

    nonisolated private static func buildUnmodifiedEntries(
        baseArchive: BaseArchive,
        pathByEntryID: [EntryID: String],
        package: EpubPackage
    ) -> [EntryID: WorkspaceEntry] {
        let restrictedPaths = baseArchive.inventory.restrictedEntryPaths
        var entriesByID: [EntryID: WorkspaceEntry] = [:]
        entriesByID.reserveCapacity(pathByEntryID.count)

        for (id, currentPath) in pathByEntryID {
            let manifestItem = package.manifestByPath[currentPath]
            let mediaType = manifestItem?.mediaType ?? EpubMediaType.infer(for: currentPath)
            let kind = WorkspaceEntryKind.detect(path: currentPath, mediaType: mediaType)
            let isRestricted = restrictedPaths.contains(currentPath)

            entriesByID[id] = WorkspaceEntry(
                id: id,
                path: currentPath,
                originalPath: currentPath,
                mediaType: mediaType,
                kind: kind,
                state: .unmodified,
                isManifested: manifestItem != nil,
                isRestricted: isRestricted
            )
        }
        return entriesByID
    }

    private static func buildSnapshot(
        workspaceID: UUID,
        bookID: String,
        revision: Int,
        baseArchive: BaseArchive,
        pathByEntryID: [EntryID: String],
        entryIDByPath: [String: EntryID],
        originalPathByEntryID: [EntryID: String],
        overlays: [EntryID: OverlayEntry],
        fallbackPackage: EpubPackage?
    ) throws -> (snapshot: WorkspaceSnapshot, containerOPFPath: String) {
        var activePaths: [String] = []
        activePaths.reserveCapacity(baseArchive.inventory.entries.count + overlays.count)
        var included = Set<String>()

        var overlayByOriginalPath: [String: OverlayEntry] = [:]
        for overlay in overlays.values {
            if let originalPath = overlay.originalPath {
                overlayByOriginalPath[originalPath] = overlay
            }
        }

        for record in baseArchive.inventory.entries {
            if let overlay = overlayByOriginalPath[record.path] {
                if overlay.isDeleted { continue }
                if included.insert(overlay.currentPath).inserted {
                    activePaths.append(overlay.currentPath)
                }
            } else if included.insert(record.path).inserted {
                activePaths.append(record.path)
            }
        }

        let addedPaths = overlays.values
            .filter { $0.isAdded && !included.contains($0.currentPath) }
            .map(\.currentPath)
            .sorted()
        activePaths.append(contentsOf: addedPaths)

        let readData: (String) throws -> Data = { path in
            let normalized = EpubPathResolver.normalize(path)
            guard let id = entryIDByPath[path] ?? entryIDByPath[normalized] else {
                throw EpubArchiveError.entryNotFound(path)
            }
            if let overlay = overlays[id] {
                switch overlay.payload {
                case .text(let doc):
                    return doc.serializedData()
                case .binary(let data):
                    return data
                case .deleted:
                    throw EpubArchiveError.entryNotFound(path)
                }
            }
            guard let originalPath = originalPathByEntryID[id] else {
                throw EpubArchiveError.entryNotFound(path)
            }
            return try baseArchive.data(at: originalPath)
        }

        let resolveID: (String) -> EntryID? = { path in
            entryIDByPath[path] ?? entryIDByPath[EpubPathResolver.normalize(path)]
        }

        let parsedPackage: EpubPackage
        let packageParseError: String?
        let containerPath = baseArchive.inventory.containerPath
        var resolvedContainerOPFPath = baseArchive.inventory.primaryOPFPath
        do {
            let liveRootfiles: [ContainerRootfile]
            if let containerID = resolveID(containerPath), overlays[containerID] != nil {
                let containerData = try readData(containerPath)
                let parsedRootfiles = try EpubArchiveInventory.parseRootfiles(from: containerData)
                guard let primary = parsedRootfiles.first else {
                    throw EpubArchiveError.missingRootfile
                }
                liveRootfiles = parsedRootfiles
                resolvedContainerOPFPath = EpubPathResolver.normalize(primary.fullPath)
            } else {
                liveRootfiles = baseArchive.inventory.rootfiles
            }
            parsedPackage = try EpubPackage.parse(
                containerPath: containerPath,
                rootfiles: liveRootfiles,
                opfPath: resolvedContainerOPFPath,
                allPaths: activePaths,
                entryIDForPath: resolveID,
                readData: readData
            )
            packageParseError = nil
        } catch {
            if let fallbackPackage {
                parsedPackage = fallbackPackage
                packageParseError = error.localizedDescription
            } else {
                throw error
            }
        }

        let restrictedPaths = baseArchive.inventory.restrictedEntryPaths
        var entriesByID: [EntryID: WorkspaceEntry] = [:]
        entriesByID.reserveCapacity(pathByEntryID.count)
        var changedEntryIDs = Set<EntryID>()
        var changedPaths = Set<String>()

        for (id, currentPath) in pathByEntryID {
            let originalPath = originalPathByEntryID[id]
            let overlay = overlays[id]
            let state: WorkspaceEntryState
            if let overlay {
                changedEntryIDs.insert(id)
                changedPaths.insert(overlay.currentPath)
                if let orig = overlay.originalPath {
                    changedPaths.insert(orig)
                }
                if overlay.isDeleted {
                    state = .removed
                } else if overlay.isAdded {
                    state = .added
                } else if let orig = overlay.originalPath, orig != overlay.currentPath {
                    state = .renamed(from: orig)
                } else {
                    state = .modified
                }
            } else {
                state = .unmodified
            }

            let manifestItem = parsedPackage.manifestByPath[currentPath]
            let mediaType = overlay?.mediaType
                ?? manifestItem?.mediaType
                ?? EpubMediaType.infer(for: currentPath)
            let kind = WorkspaceEntryKind.detect(path: currentPath, mediaType: mediaType)
            let isRestricted = restrictedPaths.contains(currentPath)
                || (originalPath.map { restrictedPaths.contains($0) } ?? false)

            entriesByID[id] = WorkspaceEntry(
                id: id,
                path: currentPath,
                originalPath: originalPath,
                mediaType: mediaType,
                kind: kind,
                state: state,
                isManifested: manifestItem != nil,
                isRestricted: isRestricted
            )
        }

        let digest = WorkspaceSnapshot.computeDigest(baseDigest: baseArchive.digest, overlays: overlays)

        let builtSnapshot = WorkspaceSnapshot(
            workspaceID: workspaceID,
            bookID: bookID,
            revision: revision,
            baseArchive: baseArchive,
            baseDigest: baseArchive.digest,
            entriesByID: entriesByID,
            entryIDByPath: entryIDByPath,
            overlays: overlays,
            package: parsedPackage,
            packageParseError: packageParseError,
            changedEntryIDs: changedEntryIDs,
            changedPaths: changedPaths,
            digest: digest
        )
        return (builtSnapshot, resolvedContainerOPFPath)
    }
}
