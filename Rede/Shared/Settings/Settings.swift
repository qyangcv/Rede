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

enum AIFontSize: String, CaseIterable, Identifiable, Codable {
    case follow, small, medium, large

    var id: Self { self }

    var name: String {
        switch self {
        case .follow: "跟随阅读"
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    func resolvedSize(fontScale: Int) -> CGFloat {
        #if os(macOS)
        switch self {
        case .follow:
            min(max((14 * CGFloat(fontScale) / 100 * 0.85).rounded(), 13), 20)
        case .small:
            14
        case .medium:
            16
        case .large:
            18
        }
        #else
        switch self {
        case .follow:
            min(max((16 * CGFloat(fontScale) / 100 * 0.95).rounded(), 16), 19)
        case .small:
            16
        case .medium:
            18
        case .large:
            20
        }
        #endif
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
    #if os(macOS)
    var showProgressBarBookmarks: Bool { didSet { save() } }
    static let defaultAIPanelWidth: Double = 380

    var readerTitle: ReaderTitle { didSet { save() } }
    var readerWindowMode: ReaderWindowMode { didSet { save() } }
    var restoreReaderWindows: Bool { didSet { save() } }
    var useMetadataTitle: Bool { didSet { save() } }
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
    @ObservationIgnored private(set) var isApplyingCloudSync = false
    @ObservationIgnored var aiSettingsUpdatedAt: Date
    @ObservationIgnored var aiProviderUpdatedAt: [String: Date]

    var aiEnabled: Bool {
        didSet {
            guard aiEnabled != oldValue else { return }
            if aiEnabled {
                Task { await AIModelCatalog.shared.refreshOnLaunchIfNeeded() }
            }
            aiSettingsDidChange()
        }
    }

    private struct AISelection: Equatable {
        let providerID: String
        let modelID: String
        var effort: AIReasoningEffort
    }

    private var aiSelection: AISelection {
        didSet { aiSettingsDidChange() }
    }

    var aiProviderID: String { aiSelection.providerID }
    var aiModelID: String { aiSelection.modelID }
    var aiReasoningEffort: AIReasoningEffort {
        get { aiSelection.effort }
        set {
            if newValue != aiSelection.effort { aiSelection.effort = newValue }
        }
    }

    func setAISelection(providerID: String, modelID: String, effort: AIReasoningEffort? = nil) {
        let selection = AISelection(providerID: providerID, modelID: modelID, effort: effort ?? aiReasoningEffort)
        if selection != aiSelection { aiSelection = selection }
    }

    var aiFontSize: AIFontSize {
        didSet {
            if aiFontSize != oldValue { aiSettingsDidChange() }
        }
    }
    var aiProviderEndpoints: [String: String] {
        didSet {
            guard aiProviderEndpoints != oldValue, !isApplyingCloudSync else { return }
            let keys = Set(aiProviderEndpoints.keys).union(oldValue.keys)
            aiProvidersDidChange(keys.filter { aiProviderEndpoints[$0] != oldValue[$0] })
        }
    }
    var aiHiddenModelIDs: [String: [String]] {
        didSet {
            guard aiHiddenModelIDs != oldValue, !isApplyingCloudSync else { return }
            let keys = Set(aiHiddenModelIDs.keys).union(oldValue.keys)
            var changedProviderIDs = Set<String>()
            for key in keys where aiHiddenModelIDs[key] != oldValue[key] {
                let providerID = String(key.split(separator: ".", maxSplits: 1).first ?? Substring(key))
                changedProviderIDs.insert(providerID)
            }
            aiProvidersDidChange(changedProviderIDs)
        }
    }
    var aiDisabledProviderIDs: [String] {
        didSet {
            guard aiDisabledProviderIDs != oldValue, !isApplyingCloudSync else { return }
            let changedIDs = Set(oldValue).symmetricDifference(Set(aiDisabledProviderIDs))
            aiProvidersDidChange(changedIDs)
        }
    }
    var aiCustomProviders: [AICustomProviderConfig] {
        didSet {
            guard aiCustomProviders != oldValue else { return }
            let oldByID = Dictionary(oldValue.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var changedIDs = Set<String>()
            for item in aiCustomProviders where oldByID[item.id] != item {
                if let previous = oldByID[item.id] {
                    if previous.parsedBaseURL != item.parsedBaseURL {
                        AIModelCatalog.shared.clearLocalCache(for: item.id)
                    }
                    if let previousHost = previous.serviceHostKey,
                       let currentHost = item.serviceHostKey,
                       previousHost != currentHost {
                        AIKeychain.delete(for: item.id)
                        AIModelCatalog.shared.markKeyUpdated(for: item.id, hasKey: false)
                    }
                }
                changedIDs.insert(item.id)
            }
            if !isApplyingCloudSync {
                aiProvidersDidChange(changedIDs, deferred: true)
            }
        }
    }

    private func aiSettingsDidChange() {
        guard !isApplyingCloudSync else { return }
        aiSettingsUpdatedAt = .now
        save()
        AIConfigSync.shared.pushSettings()
    }

    private func aiProvidersDidChange(_ ids: Set<String>, deferred: Bool = false) {
        for id in ids { aiProviderUpdatedAt[id] = .now }
        save()
        for id in ids {
            if deferred {
                AIConfigSync.shared.schedulePushProvider(id: id)
            } else {
                AIConfigSync.shared.pushProvider(id: id)
            }
        }
    }

    func performCloudSyncUpdate(_ block: () -> Void) {
        let previous = isApplyingCloudSync
        isApplyingCloudSync = true
        block()
        isApplyingCloudSync = previous
        if !previous {
            save()
        }
    }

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
        #if os(macOS)
        var showProgressBarBookmarks: Bool?
        var readerTitle: ReaderTitle?
        var readerWindowMode: ReaderWindowMode?
        var restoreReaderWindows: Bool?
        var useMetadataTitle: Bool?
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
        var aiEnabled: Bool?
        var aiProviderID: String?
        var aiModelID: String?
        var aiReasoningEffort: AIReasoningEffort?
        var aiFontSize: AIFontSize?
        var aiProviderEndpoints: [String: String]?
        var aiHiddenModelIDs: [String: [String]]?
        var aiDisabledProviderIDs: [String]?
        var aiCustomProviders: [AICustomProviderConfig]?
        var aiCustomProvider: AICustomProviderConfig?
        var aiSettingsUpdatedAt: Date?
        var aiProviderUpdatedAt: [String: Date]?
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
        #if os(macOS)
        showProgressBarBookmarks = snapshot?.showProgressBarBookmarks ?? true
        readerTitle = snapshot?.readerTitle ?? .chapter
        readerWindowMode = snapshot?.readerWindowMode ?? .single
        restoreReaderWindows = snapshot?.restoreReaderWindows ?? true
        useMetadataTitle = snapshot?.useMetadataTitle ?? false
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
        aiEnabled = snapshot?.aiEnabled ?? false
        aiSelection = AISelection(
            providerID: snapshot?.aiProviderID ?? AIProviderRegistry.deepseek.id,
            modelID: snapshot?.aiModelID ?? "",
            effort: snapshot?.aiReasoningEffort ?? .high
        )
        aiFontSize = snapshot?.aiFontSize ?? .follow
        aiProviderEndpoints = snapshot?.aiProviderEndpoints ?? [:]
        aiHiddenModelIDs = snapshot?.aiHiddenModelIDs ?? [:]
        aiDisabledProviderIDs = snapshot?.aiDisabledProviderIDs ?? []
        if let savedList = snapshot?.aiCustomProviders {
            aiCustomProviders = savedList
        } else if let legacy = snapshot?.aiCustomProvider, !legacy.isEmpty {
            aiCustomProviders = [legacy]
        } else {
            aiCustomProviders = []
        }
        aiSettingsUpdatedAt = snapshot?.aiSettingsUpdatedAt ?? .distantPast
        aiProviderUpdatedAt = snapshot?.aiProviderUpdatedAt ?? [:]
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
                                    aiReasoningEffort: aiReasoningEffort,
                                    aiFontSize: aiFontSize,
                                    aiProviderEndpoints: aiProviderEndpoints,
                                    aiHiddenModelIDs: aiHiddenModelIDs,
                                    aiDisabledProviderIDs: aiDisabledProviderIDs,
                                    aiCustomProviders: aiCustomProviders,
                                    aiSettingsUpdatedAt: aiSettingsUpdatedAt,
                                    aiProviderUpdatedAt: aiProviderUpdatedAt)
            snapshot.readerPageLayout = readerPageLayout
            snapshot.readerPageMargin = readerPageMargin
            snapshot.showMarginNotes = showMarginNotes
            #if os(macOS)
            snapshot.showProgressBarBookmarks = showProgressBarBookmarks
            snapshot.readerTitle = readerTitle
            snapshot.readerWindowMode = readerWindowMode
            snapshot.restoreReaderWindows = restoreReaderWindows
            snapshot.useMetadataTitle = useMetadataTitle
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
