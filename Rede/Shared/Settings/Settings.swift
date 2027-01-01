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
        case .system: "circle.lefthalf.striped.horizontal"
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

    var readerPageLayout: ReaderPageLayout { didSet { save() } }
    var readerPageMargin: Int {
        didSet { if readerPageMargin != oldValue { save() } }
    }
    static let readerPageMarginRange = 3...30
    #if os(iOS)
    static let defaultReaderPageMargin = 6
    #else
    static let defaultReaderPageMargin = 4
    #endif
    static let readerPageMarginMinPx = 24

    var showMarginNotes: Bool { didSet { save() } }
    var essayEnabled: Bool { didSet { save() } }
    var essayFontSize: CompanionFontSize { didSet { save() } }
    #if os(macOS)
    var showProgressBarBookmarks: Bool { didSet { save() } }
    static let defaultAIPanelWidth: Double = 380

    var libraryCardSize: LibraryCardSize { didSet { save() } }
    var readerTitle: ReaderTitle { didSet { save() } }
    var readerWindowMode: ReaderWindowMode { didSet { save() } }
    var restoreReaderWindows: Bool { didSet { save() } }
    var useMetadataTitle: Bool { didSet { save() } }
    var pdfConversionEnabled: Bool { didSet { save() } }
    var epubEditorEnabled: Bool { didSet { save() } }
    var aiPanelOpen: Bool {
        didSet { if aiPanelOpen != oldValue { save() } }
    }
    var aiPanelWidth: Double {
        didSet { if aiPanelWidth != oldValue { save() } }
    }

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
    var tapLeftToTurnNext: Bool { didSet { save() } }
    #endif

    var libraryLayout: LibraryLayout { didSet { save() } }

    var librarySorting: LibrarySorting {
        didSet { if librarySorting != oldValue { save() } }
    }

    var iCloudSync: Bool { didSet { save() } }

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
        var readerPageLayout: ReaderPageLayout?
        var readerPageMargin: Int?
        var showMarginNotes: Bool?
        var essayEnabled: Bool?
        var essayFontSize: CompanionFontSize?
        #if os(macOS)
        var libraryCardSize: LibraryCardSize?
        var showProgressBarBookmarks: Bool?
        var readerTitle: ReaderTitle?
        var readerWindowMode: ReaderWindowMode?
        var restoreReaderWindows: Bool?
        var useMetadataTitle: Bool?
        var pdfConversionEnabled: Bool?
        var epubEditorEnabled: Bool?
        var aiPanelOpen: Bool?
        var aiPanelWidth: Double?
        #endif
        #if os(iOS)
        var brightness: Double?
        var showsStatus: Bool?
        var tapLeftToTurnNext: Bool?
        #endif
        var libraryLayout: LibraryLayout?
        var librarySort: LibrarySort?
        var libraryOrder: SortOrder?
        var iCloudSync: Bool?
    }

    private init() {
        let snapshot = (try? Data(contentsOf: AppPaths.settings))
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        readerStyle = snapshot?.readerStyle ?? .default
        appearance = snapshot?.appearance ?? .system
        pageTransition = snapshot?.pageTransition ?? .default
        highlightColor = snapshot?.highlightColor ?? .yellow
        readerPageLayout = snapshot?.readerPageLayout ?? .default
        let savedMargin = snapshot?.readerPageMargin ?? Self.defaultReaderPageMargin
        readerPageMargin = min(max(savedMargin, Self.readerPageMarginRange.lowerBound), Self.readerPageMarginRange.upperBound)
        showMarginNotes = snapshot?.showMarginNotes ?? true
        essayEnabled = snapshot?.essayEnabled ?? false
        essayFontSize = snapshot?.essayFontSize ?? .follow
        #if os(macOS)
        libraryCardSize = snapshot?.libraryCardSize ?? .medium
        showProgressBarBookmarks = snapshot?.showProgressBarBookmarks ?? true
        readerTitle = snapshot?.readerTitle ?? .chapter
        readerWindowMode = snapshot?.readerWindowMode ?? .single
        restoreReaderWindows = snapshot?.restoreReaderWindows ?? true
        useMetadataTitle = snapshot?.useMetadataTitle ?? false
        pdfConversionEnabled = snapshot?.pdfConversionEnabled ?? false
        epubEditorEnabled = snapshot?.epubEditorEnabled ?? false
        aiPanelOpen = snapshot?.aiPanelOpen ?? false
        aiPanelWidth = max(snapshot?.aiPanelWidth ?? Self.defaultAIPanelWidth, 300)
        #endif
        #if os(iOS)
        brightness = snapshot?.brightness ?? 1
        showsStatus = snapshot?.showsStatus ?? true
        tapLeftToTurnNext = snapshot?.tapLeftToTurnNext ?? false
        #endif
        libraryLayout = snapshot?.libraryLayout ?? .grid
        librarySorting = LibrarySorting(key: snapshot?.librarySort ?? .imported, order: snapshot?.libraryOrder)
        iCloudSync = snapshot?.iCloudSync ?? Self.defaultICloudSync
    }

    func save() {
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
                                    iCloudSync: iCloudSync)
            snapshot.readerPageLayout = readerPageLayout
            snapshot.readerPageMargin = readerPageMargin
            snapshot.showMarginNotes = showMarginNotes
            snapshot.essayEnabled = essayEnabled
            snapshot.essayFontSize = essayFontSize
            #if os(macOS)
            snapshot.libraryCardSize = libraryCardSize
            snapshot.showProgressBarBookmarks = showProgressBarBookmarks
            snapshot.readerTitle = readerTitle
            snapshot.readerWindowMode = readerWindowMode
            snapshot.restoreReaderWindows = restoreReaderWindows
            snapshot.useMetadataTitle = useMetadataTitle
            snapshot.pdfConversionEnabled = pdfConversionEnabled
            snapshot.epubEditorEnabled = epubEditorEnabled
            snapshot.aiPanelOpen = aiPanelOpen
            snapshot.aiPanelWidth = aiPanelWidth
            #endif
            #if os(iOS)
            snapshot.brightness = brightness
            snapshot.showsStatus = showsStatus
            snapshot.tapLeftToTurnNext = tapLeftToTurnNext
            #endif
            try encoder.encode(snapshot)
                .write(to: AppPaths.settings, options: .atomic)
        } catch {
            Self.log.error("保存设置失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
