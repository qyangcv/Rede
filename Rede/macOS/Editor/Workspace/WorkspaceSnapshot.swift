import CryptoKit
import Foundation

nonisolated enum OverlayPayload: Equatable, Sendable {
    case text(TextDocument)
    case binary(Data)
    case deleted
}

nonisolated struct OverlayEntry: Equatable, Sendable {
    let entryID: EntryID
    let originalPath: String?
    let currentPath: String
    let mediaType: String?
    let payload: OverlayPayload
    let payloadDigest: String

    init(
        entryID: EntryID,
        originalPath: String?,
        currentPath: String,
        mediaType: String?,
        payload: OverlayPayload,
        payloadDigest: String? = nil
    ) {
        self.entryID = entryID
        self.originalPath = originalPath
        self.currentPath = currentPath
        self.mediaType = mediaType
        self.payload = payload
        if let payloadDigest {
            self.payloadDigest = payloadDigest
        } else {
            self.payloadDigest = Self.computePayloadDigest(payload)
        }
    }

    var isDeleted: Bool {
        if case .deleted = payload { return true }
        return false
    }

    var isAdded: Bool {
        originalPath == nil && !isDeleted
    }

    var isRenamed: Bool {
        guard let originalPath else { return false }
        return originalPath != currentPath && !isDeleted
    }

    func serializedBytes() -> Data? {
        switch payload {
        case .text(let document):
            return document.serializedData()
        case .binary(let data):
            return data
        case .deleted:
            return nil
        }
    }

    private static func computePayloadDigest(_ payload: OverlayPayload) -> String {
        switch payload {
        case .text(let document):
            return "T:" + BaseArchive.sha256Hex(document.serializedData())
        case .binary(let data):
            return "B:" + BaseArchive.sha256Hex(data)
        case .deleted:
            return "D"
        }
    }
}

nonisolated struct WorkspaceSnapshot: Sendable {
    let workspaceID: UUID
    let bookID: String
    let revision: Int
    let baseArchive: BaseArchive
    let baseDigest: String
    let entriesByID: [EntryID: WorkspaceEntry]
    let entryIDByPath: [String: EntryID]
    let overlays: [EntryID: OverlayEntry]
    let package: EpubPackage
    let packageParseError: String?
    let changedEntryIDs: Set<EntryID>
    let changedPaths: Set<String>
    let digest: String

    var hasModifications: Bool { !changedEntryIDs.isEmpty }

    func entry(for id: EntryID) -> WorkspaceEntry? {
        entriesByID[id]
    }

    func entry(at path: String) -> WorkspaceEntry? {
        let normalized = EpubPathResolver.normalize(path)
        guard let id = entryIDByPath[normalized] ?? entryIDByPath[path] else { return nil }
        return entriesByID[id]
    }

    func entryID(at path: String) -> EntryID? {
        entryIDByPath[path] ?? entryIDByPath[EpubPathResolver.normalize(path)]
    }

    func path(for id: EntryID) -> String? {
        guard let entry = entriesByID[id], entry.state != .removed else { return nil }
        return entry.path
    }

    func contains(path: String) -> Bool {
        guard let id = entryID(at: path), let entry = entriesByID[id] else { return false }
        return entry.state != .removed
    }

    func isModified(_ id: EntryID) -> Bool {
        changedEntryIDs.contains(id)
    }

    func mediaType(at path: String) -> String {
        if let entry = entry(at: path) {
            return entry.mediaType
        }
        return EpubMediaType.infer(for: path)
    }

    func allActivePaths() -> [String] {
        var result: [String] = []
        result.reserveCapacity(baseArchive.inventory.entries.count + overlays.count)
        var included = Set<String>()

        var overlayByOriginalPath: [String: OverlayEntry] = [:]
        for overlay in overlays.values {
            if let originalPath = overlay.originalPath {
                overlayByOriginalPath[originalPath] = overlay
            }
        }

        for record in baseArchive.inventory.entries {
            if let overlay = overlayByOriginalPath[record.path] {
                if overlay.isDeleted {
                    continue
                }
                if included.insert(overlay.currentPath).inserted {
                    result.append(overlay.currentPath)
                }
            } else if let id = entryIDByPath[record.path],
                      let entry = entriesByID[id],
                      entry.state != .removed {
                if included.insert(entry.path).inserted {
                    result.append(entry.path)
                }
            }
        }

        let addedPaths = overlays.values
            .filter { $0.isAdded && !included.contains($0.currentPath) }
            .map(\.currentPath)
            .sorted()
        result.append(contentsOf: addedPaths)
        return result
    }

    func data(at path: String) throws -> Data {
        guard let id = entryID(at: path) else {
            throw EpubArchiveError.entryNotFound(path)
        }
        return try data(for: id)
    }

    func data(for id: EntryID) throws -> Data {
        guard let entry = entriesByID[id], entry.state != .removed else {
            throw WorkspaceError.entryNotFound(id)
        }
        if let overlay = overlays[id] {
            switch overlay.payload {
            case .text(let document):
                return document.serializedData()
            case .binary(let bytes):
                return bytes
            case .deleted:
                throw WorkspaceError.entryNotFound(id)
            }
        }
        guard let originalPath = entry.originalPath else {
            throw WorkspaceError.entryNotFound(id)
        }
        return try baseArchive.data(at: originalPath)
    }

    func textDocument(for id: EntryID) throws -> TextDocument {
        guard let entry = entriesByID[id], entry.state != .removed else {
            throw WorkspaceError.entryNotFound(id)
        }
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
        let raw = try data(for: id)
        return try TextDocument(data: raw)
    }

    func textDocument(at path: String) throws -> TextDocument {
        guard let id = entryID(at: path) else {
            throw EpubArchiveError.entryNotFound(path)
        }
        return try textDocument(for: id)
    }

    static func computeDigest(baseDigest: String, overlays: [EntryID: OverlayEntry]) -> String {
        guard !overlays.isEmpty else { return baseDigest }
        var hasher = SHA256()
        hasher.update(data: Data(baseDigest.utf8))
        let sorted = overlays.values.sorted { lhs, rhs in
            if lhs.currentPath != rhs.currentPath { return lhs.currentPath < rhs.currentPath }
            return (lhs.originalPath ?? "") < (rhs.originalPath ?? "")
        }
        for overlay in sorted {
            hasher.update(data: Data([0]))
            hasher.update(data: Data(overlay.currentPath.utf8))
            hasher.update(data: Data([0]))
            if let originalPath = overlay.originalPath {
                hasher.update(data: Data(originalPath.utf8))
            }
            hasher.update(data: Data([0]))
            hasher.update(data: Data(overlay.payloadDigest.utf8))
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
