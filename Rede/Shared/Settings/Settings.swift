import SwiftUI
import os

enum Appearance: String, CaseIterable, Identifiable, Codable {
    case system, light, dark

    var id: Self { self }

    var name: String {
        switch self {
        case .system: "系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var icon: String {
           switch self {
           case .system: "circle.lefthalf.filled"
           case .light: "sun.max"
           case .dark: "moon"
           }
       }
}

struct LibrarySorting: Equatable {
    let key: LibrarySort
    var order: SortOrder

    init(key: LibrarySort, order: SortOrder? = nil) {
        self.key = key
        self.order = order ?? key.defaultOrder
    }
}

@Observable
final class Settings {
    static let shared = Settings()
    private static let log = Logger(subsystem: "Rede", category: "Settings")

    var readerStyle: ReaderStyle { didSet { save() } }

    var appearance: Appearance {
        didSet {
            appearance.apply()
            save()
        }
    }

    var pageTransition: PageTransition { didSet { save() } }
    var highlightColor: HighlightColor { didSet { save() } }

    #if os(macOS)
    static let readerPageMarginRange = 3...30
    static let defaultReaderPageMargin = 4
    static let readerPageMarginMinPx = 24

    var readerTitle: ReaderTitle { didSet { save() } }
    var readerWindowMode: ReaderWindowMode { didSet { save() } }
    var restoreReaderWindows: Bool { didSet { save() } }
    var showProgressBarBookmarks: Bool { didSet { save() } }
    var showMarginNotes: Bool { didSet { save() } }
    var readerPageLayout: ReaderPageLayout { didSet { save() } }
    var readerPageMargin: Int {
        didSet { if readerPageMargin != oldValue { save() } }
    }
    var useMetadataTitle: Bool { didSet { save() } }

    var isDefaultReaderStyle: Bool {
        readerStyle == .default
            && readerPageLayout == .default
            && readerPageMargin == Self.defaultReaderPageMargin
    }

    func resetReaderStyle() {
        readerStyle = .default
        readerPageLayout = .default
        readerPageMargin = Self.defaultReaderPageMargin
    }
    #endif

    #if os(iOS)
    var brightness: Double { didSet { save() } }

    var showsStatus: Bool { didSet { save() } }
    #endif

    var libraryLayout: LibraryLayout { didSet { save() } }

    var librarySorting: LibrarySorting {
        didSet { if librarySorting != oldValue { save() } }
    }

    var iCloudSync: Bool { didSet { save() } }
    var aiEnabled: Bool {
        didSet {
            save()
            if aiEnabled {
                Task { await AIModelCatalog.shared.refreshOnLaunchIfNeeded() }
            }
        }
    }
    var aiProviderID: String { didSet { save() } }
    var aiModelID: String { didSet { save() } }
    var aiReasoningEffort: AIReasoningEffort { didSet { save() } }

    #if DEBUG
    private static let defaultICloudSync = true
    #else
    private static let defaultICloudSync = false
    #endif

    private struct Snapshot: Codable {
        var readerStyle: ReaderStyle?
        var appearance: Appearance?
        var pageTransition: PageTransition?
        var highlightColor: HighlightColor?
        #if os(macOS)
        var readerTitle: ReaderTitle?
        var readerWindowMode: ReaderWindowMode?
        var restoreReaderWindows: Bool?
        var showProgressBarBookmarks: Bool?
        var showMarginNotes: Bool?
        var readerPageLayout: ReaderPageLayout?
        var readerPageMargin: Int?
        var useMetadataTitle: Bool?
        #endif
        #if os(iOS)
        var brightness: Double?
        var showsStatus: Bool?
        #endif
        var libraryLayout: LibraryLayout?
        var librarySort: LibrarySort?
        var libraryOrder: SortOrder?
        var iCloudSync: Bool?
        var aiEnabled: Bool?
        var aiProviderID: String?
        var aiModelID: String?
        var aiReasoningEffort: AIReasoningEffort?
    }

    private init() {
        let snapshot = (try? Data(contentsOf: AppPaths.settings))
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        readerStyle = snapshot?.readerStyle ?? .default
        appearance = snapshot?.appearance ?? .system
        pageTransition = snapshot?.pageTransition ?? .default
        highlightColor = snapshot?.highlightColor ?? .yellow
        #if os(macOS)
        readerTitle = snapshot?.readerTitle ?? .chapter
        readerWindowMode = snapshot?.readerWindowMode ?? .single
        restoreReaderWindows = snapshot?.restoreReaderWindows ?? true
        showProgressBarBookmarks = snapshot?.showProgressBarBookmarks ?? true
        showMarginNotes = snapshot?.showMarginNotes ?? true
        readerPageLayout = snapshot?.readerPageLayout ?? .default
        let savedMargin = snapshot?.readerPageMargin ?? Self.defaultReaderPageMargin
        readerPageMargin = min(max(savedMargin, Self.readerPageMarginRange.lowerBound), Self.readerPageMarginRange.upperBound)
        useMetadataTitle = snapshot?.useMetadataTitle ?? false
        #endif
        #if os(iOS)
        brightness = snapshot?.brightness ?? 1
        showsStatus = snapshot?.showsStatus ?? true
        #endif
        libraryLayout = snapshot?.libraryLayout ?? .grid
        librarySorting = LibrarySorting(key: snapshot?.librarySort ?? .imported, order: snapshot?.libraryOrder)
        iCloudSync = snapshot?.iCloudSync ?? Self.defaultICloudSync
        aiEnabled = snapshot?.aiEnabled ?? false
        aiProviderID = snapshot?.aiProviderID ?? AIProviderProfile.deepseek.id
        aiModelID = snapshot?.aiModelID ?? ""
        aiReasoningEffort = snapshot?.aiReasoningEffort ?? AIProviderProfile.deepseek.defaultReasoningEffort
        if aiEnabled {
            Task { await AIModelCatalog.shared.refreshOnLaunchIfNeeded() }
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: AppPaths.settings.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var snapshot = Snapshot(readerStyle: readerStyle, appearance: appearance,
                                    pageTransition: pageTransition,
                                    highlightColor: highlightColor,
                                    libraryLayout: libraryLayout, librarySort: librarySorting.key,
                                    libraryOrder: librarySorting.order,
                                    iCloudSync: iCloudSync,
                                    aiEnabled: aiEnabled,
                                    aiProviderID: aiProviderID,
                                    aiModelID: aiModelID,
                                    aiReasoningEffort: aiReasoningEffort)
            #if os(macOS)
            snapshot.readerTitle = readerTitle
            snapshot.readerWindowMode = readerWindowMode
            snapshot.restoreReaderWindows = restoreReaderWindows
            snapshot.showProgressBarBookmarks = showProgressBarBookmarks
            snapshot.showMarginNotes = showMarginNotes
            snapshot.readerPageLayout = readerPageLayout
            snapshot.readerPageMargin = readerPageMargin
            snapshot.useMetadataTitle = useMetadataTitle
            #endif
            #if os(iOS)
            snapshot.brightness = brightness
            snapshot.showsStatus = showsStatus
            #endif
            try encoder.encode(snapshot)
                .write(to: AppPaths.settings, options: .atomic)
        } catch {
            Self.log.error("保存设置失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
