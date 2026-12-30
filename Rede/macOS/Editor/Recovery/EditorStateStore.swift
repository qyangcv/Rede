import AppKit
import Foundation
import os

nonisolated struct EditorWindowFrameState: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: NSRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    var nsRect: NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0
        self.y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0
        self.width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 0
        self.height = try container.decodeIfPresent(Double.self, forKey: .height) ?? 0
    }
}

nonisolated struct EditorLayoutState: Codable, Equatable, Sendable {
    static let validSplitRatioRange: ClosedRange<Double> = 0.15...0.85

    var sidebarVisible: Bool
    var sidebarWidth: Double?
    var previewVisible: Bool
    var editorSplitRatio: Double?
    var diagnosticsVisible: Bool

    init(
        sidebarVisible: Bool = true,
        sidebarWidth: Double? = nil,
        previewVisible: Bool = true,
        editorSplitRatio: Double? = nil,
        diagnosticsVisible: Bool = false
    ) {
        self.sidebarVisible = sidebarVisible
        self.sidebarWidth = Self.sanitizedWidth(sidebarWidth)
        self.previewVisible = previewVisible
        self.editorSplitRatio = Self.clampedSplitRatio(editorSplitRatio)
        self.diagnosticsVisible = diagnosticsVisible
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sidebarVisible = try container.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? true
        let rawSidebarWidth = try container.decodeIfPresent(Double.self, forKey: .sidebarWidth)
        self.sidebarWidth = Self.sanitizedWidth(rawSidebarWidth)
        self.previewVisible = try container.decodeIfPresent(Bool.self, forKey: .previewVisible) ?? true
        let rawRatio = try container.decodeIfPresent(Double.self, forKey: .editorSplitRatio)
        self.editorSplitRatio = Self.clampedSplitRatio(rawRatio)
        self.diagnosticsVisible = try container.decodeIfPresent(Bool.self, forKey: .diagnosticsVisible) ?? false
    }

    static func clampedSplitRatio(_ ratio: Double?) -> Double? {
        guard let ratio, ratio.isFinite else { return nil }
        return min(max(ratio, validSplitRatioRange.lowerBound), validSplitRatioRange.upperBound)
    }

    private static func sanitizedWidth(_ width: Double?) -> Double? {
        guard let width, width.isFinite, width > 0 else { return nil }
        return width
    }
}

nonisolated struct EditorNavigatorState: Codable, Equatable, Sendable {
    static let defaultExpandedGroups: [String] = ["text", "styles", "images", "fonts", "other"]

    var selectedTabRaw: String
    var expandedGroups: [String]
    var collapsedTOC: [String]
    var filesScrollOffsetY: Double?
    var tocScrollOffsetY: Double?

    init(
        selectedTabRaw: String = "files",
        expandedGroups: [String] = EditorNavigatorState.defaultExpandedGroups,
        collapsedTOC: [String] = [],
        filesScrollOffsetY: Double? = nil,
        tocScrollOffsetY: Double? = nil
    ) {
        self.selectedTabRaw = selectedTabRaw
        self.expandedGroups = expandedGroups
        self.collapsedTOC = collapsedTOC
        self.filesScrollOffsetY = Self.sanitizedOffset(filesScrollOffsetY)
        self.tocScrollOffsetY = Self.sanitizedOffset(tocScrollOffsetY)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.selectedTabRaw = try container.decodeIfPresent(String.self, forKey: .selectedTabRaw) ?? "files"
        self.expandedGroups = try container.decodeIfPresent([String].self, forKey: .expandedGroups)
            ?? Self.defaultExpandedGroups
        self.collapsedTOC = try container.decodeIfPresent([String].self, forKey: .collapsedTOC) ?? []
        let rawFilesOffset = try container.decodeIfPresent(Double.self, forKey: .filesScrollOffsetY)
        self.filesScrollOffsetY = Self.sanitizedOffset(rawFilesOffset)
        let rawTOCOffset = try container.decodeIfPresent(Double.self, forKey: .tocScrollOffsetY)
        self.tocScrollOffsetY = Self.sanitizedOffset(rawTOCOffset)
    }

    private static func sanitizedOffset(_ offset: Double?) -> Double? {
        guard let offset, offset.isFinite else { return nil }
        return max(0, offset)
    }
}

nonisolated struct EditorFoldRange: Codable, Equatable, Hashable, Sendable {
    var from: Int
    var to: Int

    init(from: Int = 0, to: Int = 0) {
        self.from = from
        self.to = to
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.from = try container.decodeIfPresent(Int.self, forKey: .from) ?? 0
        self.to = try container.decodeIfPresent(Int.self, forKey: .to) ?? 0
    }
}

nonisolated struct EditorDocumentViewState: Codable, Equatable, Sendable {
    var selectionAnchor: Int
    var selectionHead: Int
    var scrollTop: Double
    var scrollLeft: Double
    var foldedRanges: [EditorFoldRange]

    init(
        selectionAnchor: Int = 0,
        selectionHead: Int = 0,
        scrollTop: Double = 0,
        scrollLeft: Double = 0,
        foldedRanges: [EditorFoldRange] = []
    ) {
        self.selectionAnchor = max(0, selectionAnchor)
        self.selectionHead = max(0, selectionHead)
        self.scrollTop = scrollTop.isFinite ? max(0, scrollTop) : 0
        self.scrollLeft = scrollLeft.isFinite ? max(0, scrollLeft) : 0
        self.foldedRanges = foldedRanges
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.selectionAnchor = max(0, try container.decodeIfPresent(Int.self, forKey: .selectionAnchor) ?? 0)
        self.selectionHead = max(0, try container.decodeIfPresent(Int.self, forKey: .selectionHead) ?? 0)
        let rawTop = try container.decodeIfPresent(Double.self, forKey: .scrollTop) ?? 0
        let rawLeft = try container.decodeIfPresent(Double.self, forKey: .scrollLeft) ?? 0
        self.scrollTop = rawTop.isFinite ? max(0, rawTop) : 0
        self.scrollLeft = rawLeft.isFinite ? max(0, rawLeft) : 0
        self.foldedRanges = try container.decodeIfPresent([EditorFoldRange].self, forKey: .foldedRanges) ?? []
    }
}

nonisolated struct EditorPreviewState: Codable, Equatable, Sendable {
    var previewPath: String?
    var scrollY: Double
    var activeBlockID: String?

    init(
        previewPath: String? = nil,
        scrollY: Double = 0,
        activeBlockID: String? = nil
    ) {
        self.previewPath = previewPath
        self.scrollY = scrollY.isFinite ? max(0, scrollY) : 0
        self.activeBlockID = activeBlockID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.previewPath = try container.decodeIfPresent(String.self, forKey: .previewPath)
        let rawScrollY = try container.decodeIfPresent(Double.self, forKey: .scrollY) ?? 0
        self.scrollY = rawScrollY.isFinite ? max(0, rawScrollY) : 0
        self.activeBlockID = try container.decodeIfPresent(String.self, forKey: .activeBlockID)
    }
}

nonisolated struct EditorWorkspaceUIState: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var bookID: String
    var updatedAt: Date
    var windowFrame: EditorWindowFrameState?
    var layout: EditorLayoutState
    var navigator: EditorNavigatorState
    var openTabPaths: [String]
    var activeTabPath: String?
    var documents: [String: EditorDocumentViewState]
    var preview: EditorPreviewState

    init(
        schemaVersion: Int = EditorWorkspaceUIState.currentSchemaVersion,
        bookID: String,
        updatedAt: Date = .now,
        windowFrame: EditorWindowFrameState? = nil,
        layout: EditorLayoutState = EditorLayoutState(),
        navigator: EditorNavigatorState = EditorNavigatorState(),
        openTabPaths: [String] = [],
        activeTabPath: String? = nil,
        documents: [String: EditorDocumentViewState] = [:],
        preview: EditorPreviewState = EditorPreviewState()
    ) {
        self.schemaVersion = schemaVersion
        self.bookID = bookID
        self.updatedAt = updatedAt
        self.windowFrame = windowFrame
        self.layout = layout
        self.navigator = navigator
        self.openTabPaths = openTabPaths
        self.activeTabPath = activeTabPath
        self.documents = documents
        self.preview = preview
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? Self.currentSchemaVersion
        self.bookID = try container.decodeIfPresent(String.self, forKey: .bookID) ?? ""
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        self.windowFrame = try container.decodeIfPresent(EditorWindowFrameState.self, forKey: .windowFrame)
        self.layout = try container.decodeIfPresent(EditorLayoutState.self, forKey: .layout)
            ?? EditorLayoutState()
        self.navigator = try container.decodeIfPresent(EditorNavigatorState.self, forKey: .navigator)
            ?? EditorNavigatorState()
        self.openTabPaths = try container.decodeIfPresent([String].self, forKey: .openTabPaths) ?? []
        self.activeTabPath = try container.decodeIfPresent(String.self, forKey: .activeTabPath)
        self.documents = try container.decodeIfPresent([String: EditorDocumentViewState].self, forKey: .documents) ?? [:]
        self.preview = try container.decodeIfPresent(EditorPreviewState.self, forKey: .preview)
            ?? EditorPreviewState()
    }
}

nonisolated final class EditorStateStore: @unchecked Sendable {
    static let shared = EditorStateStore()

    private static let log = Logger(subsystem: "Rede", category: "EditorStateStore")

    let directory: URL
    private let queue: DispatchQueue
    private var terminationObserver: NSObjectProtocol?

    init(directory: URL = AppPaths.root.appending(component: ".editor-state", directoryHint: .isDirectory)) {
        self.directory = directory
        let serialQueue = DispatchQueue(label: "Rede.Editor.State", qos: .utility)
        self.queue = serialQueue
        self.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            serialQueue.sync {}
        }
    }

    deinit {
        if let observer = terminationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func fileURL(for bookID: String) -> URL {
        directory.appending(component: "\(Self.sanitizedFileName(for: bookID)).json")
    }

    func load(for bookID: String) -> EditorWorkspaceUIState? {
        guard !bookID.isEmpty else { return nil }
        let url = fileURL(for: bookID)
        return queue.sync {
            do {
                let data = try Data(contentsOf: url)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let state = try decoder.decode(EditorWorkspaceUIState.self, from: data)
                guard state.schemaVersion == EditorWorkspaceUIState.currentSchemaVersion else {
                    Self.log.warning("忽略不支持的编辑器状态版本：\(state.schemaVersion)")
                    return nil
                }
                return state
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            } catch {
                Self.log.error("读取编辑器界面状态失败：\(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    func save(_ state: EditorWorkspaceUIState, synchronous: Bool = false) {
        guard !state.bookID.isEmpty else { return }
        var normalized = state
        normalized.schemaVersion = EditorWorkspaceUIState.currentSchemaVersion
        normalized.layout.editorSplitRatio = EditorLayoutState.clampedSplitRatio(state.layout.editorSplitRatio)
        let snapshot = normalized
        let url = fileURL(for: snapshot.bookID)
        let work: @Sendable () -> Void = {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {
                Self.log.error("保存编辑器界面状态失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        if synchronous {
            queue.sync(execute: work)
        } else {
            queue.async(execute: work)
        }
    }

    func remove(for bookID: String) {
        guard !bookID.isEmpty else { return }
        let url = fileURL(for: bookID)
        queue.sync {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
            } catch {
                Self.log.error("删除编辑器界面状态失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    private static func sanitizedFileName(for bookID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = bookID.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? String(scalar) : "_"
        }.joined()
        return sanitized.isEmpty ? "unknown" : sanitized
    }
}
