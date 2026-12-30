import Foundation

nonisolated struct EditorDraftEntry: Codable, Equatable, Sendable {
    let entryID: EntryID
    let path: String
    let originalPath: String?
    let mediaType: String?
    let isDeleted: Bool
    let isText: Bool
    let encoding: TextEncoding?
    let hasBOM: Bool?
    let lineEnding: LineEnding?
    let payloadFileName: String?
}

nonisolated struct EditorDraftMetadata: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let bookID: String
    let baseDigest: String
    let originalBaseDigest: String?
    let isBaseMismatchRecovery: Bool
    let snapshotDigest: String
    let workspaceRevision: Int
    let createdAt: Date
    let updatedAt: Date
    let hasBaseBackup: Bool
    let entries: [EditorDraftEntry]

    init(
        schemaVersion: Int,
        bookID: String,
        baseDigest: String,
        originalBaseDigest: String? = nil,
        isBaseMismatchRecovery: Bool = false,
        snapshotDigest: String,
        workspaceRevision: Int,
        createdAt: Date,
        updatedAt: Date,
        hasBaseBackup: Bool,
        entries: [EditorDraftEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.bookID = bookID
        self.baseDigest = baseDigest
        self.originalBaseDigest = originalBaseDigest
        self.isBaseMismatchRecovery = isBaseMismatchRecovery
        self.snapshotDigest = snapshotDigest
        self.workspaceRevision = workspaceRevision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.hasBaseBackup = hasBaseBackup
        self.entries = entries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.bookID = try container.decode(String.self, forKey: .bookID)
        self.baseDigest = try container.decode(String.self, forKey: .baseDigest)
        self.originalBaseDigest = try container.decodeIfPresent(String.self, forKey: .originalBaseDigest)
        self.isBaseMismatchRecovery = try container.decodeIfPresent(Bool.self, forKey: .isBaseMismatchRecovery) ?? false
        self.snapshotDigest = try container.decode(String.self, forKey: .snapshotDigest)
        self.workspaceRevision = try container.decode(Int.self, forKey: .workspaceRevision)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.hasBaseBackup = try container.decode(Bool.self, forKey: .hasBaseBackup)
        self.entries = try container.decode([EditorDraftEntry].self, forKey: .entries)
    }
}

nonisolated struct EditorDraft: Equatable, Sendable {
    let metadata: EditorDraftMetadata
    let payloads: [EntryID: Data]
    let baseBackupData: Data?
}

nonisolated enum EditorDraftLoadResult: Sendable {
    case none
    case available(EditorDraft)
    case baseDigestMismatch(EditorDraft)
}

nonisolated enum EditorDraftError: LocalizedError, Sendable {
    case invalidDraft(String)
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDraft(let detail):
            return "恢复草稿损坏：\(detail)"
        case .persistenceFailed(let detail):
            return "本地恢复草稿保存失败：\(detail)"
        }
    }
}

nonisolated struct EditorDraftStore: Sendable {
    private static let manifestFileName = "manifest.json"
    private static let entriesDirectoryName = "entries"
    private static let baseBackupFileName = "base.epub"

    let rootDirectory: URL

    init(rootDirectory: URL = AppPaths.root.appending(component: ".editor-drafts", directoryHint: .isDirectory)) {
        self.rootDirectory = rootDirectory
    }

    func draftDirectory(for bookID: String) -> URL {
        rootDirectory.appending(component: Self.sanitizedDirectoryName(for: bookID), directoryHint: .isDirectory)
    }

    func hasDraft(for bookID: String) -> Bool {
        let manifestURL = draftDirectory(for: bookID).appending(component: Self.manifestFileName)
        return FileManager.default.fileExists(atPath: manifestURL.path)
    }

    func loadMetadata(for bookID: String) throws -> EditorDraftMetadata? {
        let manifestURL = draftDirectory(for: bookID).appending(component: Self.manifestFileName)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        let data = try Data(contentsOf: manifestURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let metadata = try decoder.decode(EditorDraftMetadata.self, from: data)
        guard metadata.schemaVersion == EditorDraftMetadata.currentSchemaVersion else {
            throw EditorDraftError.invalidDraft("不支持的草稿版本 \(metadata.schemaVersion)")
        }
        return metadata
    }

    func load(for bookID: String, expectedBaseDigest: String) throws -> EditorDraftLoadResult {
        guard let metadata = try loadMetadata(for: bookID) else {
            return .none
        }

        let directory = draftDirectory(for: bookID)
        let entriesDir = directory.appending(component: Self.entriesDirectoryName, directoryHint: .isDirectory)
        var payloads: [EntryID: Data] = [:]

        for entry in metadata.entries where !entry.isDeleted {
            guard let fileName = entry.payloadFileName else {
                throw EditorDraftError.invalidDraft("缺少条目负载文件名：\(entry.path)")
            }
            let fileURL = entriesDir.appending(component: fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw EditorDraftError.invalidDraft("缺少条目数据文件：\(fileName)")
            }
            payloads[entry.entryID] = try Data(contentsOf: fileURL)
        }

        let baseBackupURL = directory.appending(component: Self.baseBackupFileName)
        let baseBackupData: Data?
        if metadata.hasBaseBackup, FileManager.default.fileExists(atPath: baseBackupURL.path) {
            baseBackupData = try Data(contentsOf: baseBackupURL)
        } else {
            baseBackupData = nil
        }

        let draft = EditorDraft(
            metadata: metadata,
            payloads: payloads,
            baseBackupData: baseBackupData
        )

        if metadata.isBaseMismatchRecovery {
            return .baseDigestMismatch(draft)
        }
        if metadata.baseDigest == expectedBaseDigest {
            return .available(draft)
        }
        return .baseDigestMismatch(draft)
    }

    func save(
        snapshot: WorkspaceSnapshot,
        includeBaseBackup: Bool = false,
        isBaseMismatchRecovery: Bool = false,
        originalBaseDigest: String? = nil
    ) throws {
        if !snapshot.hasModifications {
            try clear(for: snapshot.bookID)
            return
        }

        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)

        let destination = draftDirectory(for: snapshot.bookID)
        let existingMetadata = try? loadMetadata(for: snapshot.bookID)
        let existingBaseBackupURL = destination.appending(component: Self.baseBackupFileName)
        let reusableExistingBackup = existingMetadata?.baseDigest == snapshot.baseDigest
            && existingMetadata?.hasBaseBackup == true
            && fm.fileExists(atPath: existingBaseBackupURL.path)

        let effectiveMismatchRecovery = isBaseMismatchRecovery || (existingMetadata?.isBaseMismatchRecovery == true)
        let effectiveOriginalBaseDigest: String?
        if effectiveMismatchRecovery {
            effectiveOriginalBaseDigest = originalBaseDigest
                ?? existingMetadata?.originalBaseDigest
                ?? existingMetadata?.baseDigest
        } else {
            effectiveOriginalBaseDigest = originalBaseDigest
        }

        let staging = rootDirectory.appending(
            component: ".staging-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let stagingEntries = staging.appending(component: Self.entriesDirectoryName, directoryHint: .isDirectory)

        do {
            try fm.createDirectory(at: stagingEntries, withIntermediateDirectories: true)

            let sortedOverlays = snapshot.overlays.values.sorted { lhs, rhs in
                lhs.currentPath < rhs.currentPath
            }

            var draftEntries: [EditorDraftEntry] = []
            for overlay in sortedOverlays {
                switch overlay.payload {
                case .deleted:
                    draftEntries.append(
                        EditorDraftEntry(
                            entryID: overlay.entryID,
                            path: overlay.currentPath,
                            originalPath: overlay.originalPath,
                            mediaType: overlay.mediaType,
                            isDeleted: true,
                            isText: false,
                            encoding: nil,
                            hasBOM: nil,
                            lineEnding: nil,
                            payloadFileName: nil
                        )
                    )
                case .text(let document):
                    let fileName = "\(overlay.entryID.uuidString).bin"
                    let payloadURL = stagingEntries.appending(component: fileName)
                    try document.serializedData().write(to: payloadURL, options: .atomic)
                    draftEntries.append(
                        EditorDraftEntry(
                            entryID: overlay.entryID,
                            path: overlay.currentPath,
                            originalPath: overlay.originalPath,
                            mediaType: overlay.mediaType,
                            isDeleted: false,
                            isText: true,
                            encoding: document.originalEncoding,
                            hasBOM: document.hasBOM,
                            lineEnding: document.lineEnding,
                            payloadFileName: fileName
                        )
                    )
                case .binary(let bytes):
                    let fileName = "\(overlay.entryID.uuidString).bin"
                    let payloadURL = stagingEntries.appending(component: fileName)
                    try bytes.write(to: payloadURL, options: .atomic)
                    draftEntries.append(
                        EditorDraftEntry(
                            entryID: overlay.entryID,
                            path: overlay.currentPath,
                            originalPath: overlay.originalPath,
                            mediaType: overlay.mediaType,
                            isDeleted: false,
                            isText: false,
                            encoding: nil,
                            hasBOM: nil,
                            lineEnding: nil,
                            payloadFileName: fileName
                        )
                    )
                }
            }

            let hasBaseBackup = includeBaseBackup || reusableExistingBackup
            if hasBaseBackup {
                let stagingBackupURL = staging.appending(component: Self.baseBackupFileName)
                if reusableExistingBackup {
                    try fm.copyItem(at: existingBaseBackupURL, to: stagingBackupURL)
                } else {
                    try snapshot.baseArchive.data.write(to: stagingBackupURL, options: .atomic)
                }
            }

            let now = Date.now
            let metadata = EditorDraftMetadata(
                schemaVersion: EditorDraftMetadata.currentSchemaVersion,
                bookID: snapshot.bookID,
                baseDigest: snapshot.baseDigest,
                originalBaseDigest: effectiveOriginalBaseDigest,
                isBaseMismatchRecovery: effectiveMismatchRecovery,
                snapshotDigest: snapshot.digest,
                workspaceRevision: snapshot.revision,
                createdAt: existingMetadata?.createdAt ?? now,
                updatedAt: now,
                hasBaseBackup: hasBaseBackup,
                entries: draftEntries
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let manifestData = try encoder.encode(metadata)
            try manifestData.write(to: staging.appending(component: Self.manifestFileName), options: .atomic)

            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw EditorDraftError.persistenceFailed(error.localizedDescription)
        }
    }

    func clear(for bookID: String) throws {
        let directory = draftDirectory(for: bookID)
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            try fm.removeItem(at: directory)
        }
    }

    func clearAll() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: rootDirectory.path) {
            try fm.removeItem(at: rootDirectory)
        }
    }

    func listDraftBookIDs() throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return [] }
        let contents = try fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)
        var bookIDs: [String] = []
        for url in contents {
            let name = url.lastPathComponent
            guard !name.hasPrefix(".") else { continue }
            let manifestURL = url.appending(component: Self.manifestFileName)
            guard fm.fileExists(atPath: manifestURL.path),
                  let data = try? Data(contentsOf: manifestURL) else { continue }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let metadata = try? decoder.decode(EditorDraftMetadata.self, from: data) {
                bookIDs.append(metadata.bookID)
            }
        }
        return bookIDs.sorted()
    }

    private static func sanitizedDirectoryName(for bookID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = bookID.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? String(scalar) : "_"
        }.joined()
        return sanitized.isEmpty ? "unknown" : sanitized
    }
}

actor EditorDraftWriter {
    let store: EditorDraftStore
    private var generationByBookID: [String: Int] = [:]
    private var lastAppliedRevisionByWorkspace: [UUID: Int] = [:]
    private var minAllowedRevisionByWorkspace: [UUID: Int] = [:]
    private var invalidatedWorkspaces: Set<UUID> = []

    init(store: EditorDraftStore = EditorDraftStore()) {
        self.store = store
    }

    func currentGeneration(for bookID: String) -> Int {
        generationByBookID[bookID, default: 0]
    }

    func hasDraft(for bookID: String) -> Bool {
        store.hasDraft(for: bookID)
    }

    func loadMetadata(for bookID: String) throws -> EditorDraftMetadata? {
        try store.loadMetadata(for: bookID)
    }

    func load(for bookID: String, expectedBaseDigest: String) throws -> EditorDraftLoadResult {
        try store.load(for: bookID, expectedBaseDigest: expectedBaseDigest)
    }

    @discardableResult
    func save(
        snapshot: WorkspaceSnapshot,
        generation: Int? = nil,
        includeBaseBackup: Bool = false,
        isBaseMismatchRecovery: Bool = false,
        originalBaseDigest: String? = nil
    ) throws -> Bool {
        let workspaceID = snapshot.workspaceID
        guard !invalidatedWorkspaces.contains(workspaceID) else {
            return false
        }
        if let generation, generation != generationByBookID[snapshot.bookID, default: 0] {
            return false
        }
        if let floor = minAllowedRevisionByWorkspace[workspaceID], snapshot.revision <= floor {
            return false
        }
        if let lastApplied = lastAppliedRevisionByWorkspace[workspaceID], snapshot.revision <= lastApplied {
            return false
        }
        try store.save(
            snapshot: snapshot,
            includeBaseBackup: includeBaseBackup,
            isBaseMismatchRecovery: isBaseMismatchRecovery,
            originalBaseDigest: originalBaseDigest
        )
        lastAppliedRevisionByWorkspace[workspaceID] = snapshot.revision
        return true
    }

    func clear(
        for bookID: String,
        workspaceID: UUID? = nil,
        throughRevision: Int? = nil,
        invalidateWorkspace: Bool = false
    ) throws {
        generationByBookID[bookID, default: 0] += 1
        if let workspaceID {
            if invalidateWorkspace {
                invalidatedWorkspaces.insert(workspaceID)
            }
            if let throughRevision {
                let currentFloor = minAllowedRevisionByWorkspace[workspaceID] ?? Int.min
                minAllowedRevisionByWorkspace[workspaceID] = max(currentFloor, throughRevision)
                let currentLast = lastAppliedRevisionByWorkspace[workspaceID] ?? Int.min
                lastAppliedRevisionByWorkspace[workspaceID] = max(currentLast, throughRevision)
            }
        }
        try store.clear(for: bookID)
    }

    func invalidate(workspaceID: UUID) {
        invalidatedWorkspaces.insert(workspaceID)
    }

    func drain() {}
}
