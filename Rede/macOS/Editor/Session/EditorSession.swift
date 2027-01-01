import AppKit
import Foundation
import Observation
import SwiftData
import os

@Observable
@MainActor
final class EditorSession {
    private static let log = Logger(subsystem: "Rede", category: "EditorSession")

    enum CloseLockOutcome {
        case lockedClean
        case dirtyNeedsConfirmation
    }

    private struct NavigatorTemplateItem {
        let entryID: EntryID
        let id: String
        let path: String
        let name: String
        let icon: String
    }

    private struct NavigatorTemplateGroup {
        let id: String
        let title: String
        let items: [NavigatorTemplateItem]
    }

    private struct NavigatorBadgeSignature: Equatable {
        let dirty: Set<EntryID>
        let errors: Set<EntryID>
        let warnings: Set<EntryID>
    }

    private struct LatestSelectionState {
        let entryID: EntryID
        let docGeneration: Int?
        let docRevision: Int?
        let offset: Int
        let blockID: String?
    }

    let bookID: Book.ID
    let bookName: String
    let bookAuthor: String
    let bookExportName: String
    let bookCategoryID: UUID?
    let workspace: EpubWorkspace
    let bridge: CodeMirrorBridge
    let preview: EditorPreview
    let draftStore: EditorDraftStore
    let draftWriter: EditorDraftWriter
    let stateStore: EditorStateStore

    private let modelContext: ModelContext
    private let readers: ReaderWindowStore

    private(set) var tabs = EditorTabList()
    private(set) var diagnostics: [EditorDiagnostic] = []
    private(set) var baselineDiagnosticIDs: Set<String> = []
    private(set) var cachedNavigatorGroups: [NavigatorFileGroup] = []
    private(set) var cachedTOCItems: [NavigatorTOCItem] = []
    private(set) var previewStatus: PreviewStatus = .idle
    private(set) var currentProjection: PreviewProjection?
    private(set) var lastPreviewedEntryID: EntryID?

    private(set) var cursorLine: Int?
    private(set) var cursorColumn: Int?
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isComposing = false
    private(set) var isSaving = false
    private(set) var isSavingCopy = false
    private(set) var fontSize: Double = EditorTheme.storedFontSize

    var sidebarVisible = true {
        didSet {
            if sidebarVisible != oldValue { scheduleUIStateSave() }
        }
    }
    var previewVisible = true {
        didSet {
            if previewVisible != oldValue { scheduleUIStateSave() }
        }
    }
    var diagnosticsVisible = false {
        didSet {
            if diagnosticsVisible != oldValue { scheduleUIStateSave() }
        }
    }

    var navigatorTab: FileNavigatorTab = .files {
        didSet {
            if navigatorTab != oldValue { scheduleUIStateSave() }
        }
    }
    var expandedGroups: Set<String> = Set(EditorNavigatorState.defaultExpandedGroups) {
        didSet {
            if expandedGroups != oldValue { scheduleUIStateSave() }
        }
    }
    var collapsedTOC: Set<String> = [] {
        didSet {
            if collapsedTOC != oldValue { scheduleUIStateSave() }
        }
    }
    private(set) var filesScrollOffsetY: Double?
    private(set) var tocScrollOffsetY: Double?
    private(set) var restoredWindowFrame: NSRect?
    private(set) var restoredSidebarWidth: Double?
    private(set) var restoredEditorSplitRatio: Double?

    private(set) var pendingRecoveryDraft: EditorDraft?
    private(set) var recoveryBaseDigestMismatch = false
    private(set) var isBaseMismatchRecoveryMode = false
    var saveCopyRequest: SaveCopyRequest?
    var saveBlockedInfo: SaveBlockedInfo?
    var positionShiftInfo: PositionShiftInfo?
    var remoteConflictInfo: RemoteConflictInfo?
    var errorMessage: String?

    var onStateChange: (() -> Void)?

    private var navigatorTemplate: [NavigatorTemplateGroup] = []
    private var lastNavigatorBadgeSignature: NavigatorBadgeSignature?
    private var recoveryOriginalBaseDigest: String?
    private var positionConfirmationContinuation: CheckedContinuation<Bool, Never>?
    private var pendingNavigationAction: (() -> Void)?
    private var validationTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var draftSaveTask: Task<Void, Never>?
    private var uiStateSaveTask: Task<Void, Never>?
    private var activeSaveTask: Task<Bool, Never>?
    private var activeSaveCopyTask: Task<Void, Error>?
    private var importObserver: NSObjectProtocol?
    private var previewRevisionCounter = 0
    private var desiredPreviewEntryID: EntryID?
    private var latestSelection: LatestSelectionState?
    private var lastSyncedBlock: (projectionRevision: Int, blockID: String)?
    private var suppressNextSelectionPreviewSync = false
    private var pendingValidationEntryIDs: Set<EntryID> = []
    private var pendingStructuralValidation = false
    private var diagnosticCycleIndex = -1
    private var lastKnownAppearance: NSAppearance?
    private var isClosed = false
    private var saveTransactionID = 0
    private var isInitializingState = true
    private var currentWindowFrame: NSRect?
    private var currentSidebarWidth: Double?
    private var currentEditorSplitRatio: Double?
    private var pendingViewStatesByPath: [String: EditorDocumentViewState] = [:]
    private var lastCapturedViewStatesByPath: [String: EditorDocumentViewState] = [:]
    private var pendingRestoredPreviewScrollY: Double?
    private var pendingRestoredPreviewBlockID: String?
    private var suppressInitialSelectionPreviewSync = false
    private var initialHydratedSelectionOffset: Int?
    private var didPersistUIStateOnClose = false
    private(set) var suppressUIStatePersistence = false

    var showsTopBanner: Bool {
        pendingRecoveryDraft != nil || isBaseMismatchRecoveryMode
    }

    var activeEntryID: EntryID? { tabs.activeEntryID }

    var activeEntry: WorkspaceEntry? {
        activeEntryID.flatMap { workspace.entry(for: $0) }
    }

    var activeBinaryData: Data? {
        guard let entry = activeEntry, !entry.kind.isTextEditable else { return nil }
        return try? workspace.snapshot.data(for: entry.id)
    }

    var activeEncodingLabel: String? {
        guard let entry = activeEntry, entry.kind.isTextEditable,
              let doc = try? workspace.textDocument(for: entry.id) else { return nil }
        let bom = doc.hasBOM ? " BOM" : ""
        return "\(doc.originalEncoding.displayName)\(bom) · \(doc.lineEnding.displayName)"
    }

    var isDirty: Bool {
        workspace.isDirty || tabs.hasUnconfirmedEdits
    }

    var hasInFlightOperations: Bool {
        isSaving || isSavingCopy || activeSaveTask != nil || activeSaveCopyTask != nil
    }

    var canSave: Bool {
        !workspace.isEditingBlocked
            && !isSaving
            && !isSavingCopy
            && pendingRecoveryDraft == nil
            && !isBaseMismatchRecoveryMode
    }

    var canSaveCopy: Bool {
        !isSaving && !isSavingCopy && pendingRecoveryDraft == nil
    }

    var errorCount: Int {
        diagnostics.filter { $0.severity == .error }.count
    }

    var warningCount: Int {
        diagnostics.filter { $0.severity == .warning }.count
    }

    var restrictionSummary: String? {
        if isBaseMismatchRecoveryMode {
            return "恢复模式（仅保存副本）"
        }
        guard !workspace.restrictions.isEmpty else { return nil }
        if workspace.isEditingBlocked {
            return "只读（受限 EPUB）"
        }
        return "包含加密资源"
    }

    var windowSubtitle: String {
        activeEntry?.path ?? ""
    }

    init(
        book: Book,
        initialTarget: EditorOpenTarget? = nil,
        context: ModelContext,
        readers: ReaderWindowStore,
        draftStore: EditorDraftStore = EditorDraftStore(),
        stateStore: EditorStateStore = .shared
    ) throws {
        let epubData = try book.epubData()
        let workspace = try EpubWorkspace(
            bookID: book.id,
            epubData: epubData,
            precomputedDigest: book.file?.contentDigest
        )

        self.bookID = book.id
        self.bookName = book.name
        self.bookAuthor = book.author
        self.bookExportName = book.exportName
        self.bookCategoryID = book.category?.id
        self.workspace = workspace
        self.bridge = CodeMirrorBridge()
        self.preview = EditorPreview(workspaceID: workspace.workspaceID.uuidString)
        self.draftStore = draftStore
        self.draftWriter = EditorDraftWriter(store: draftStore)
        self.stateStore = stateStore
        self.modelContext = context
        self.readers = readers

        rebuildNavigatorStructure()
        setupBridgeCallbacks()
        setupPreviewCallbacks()
        setupSyncObserver()
        loadInitialDraftState()
        restorePersistedUIState(initialTarget: initialTarget)

        isInitializingState = false
        runInitialValidation()
        bridge.loadIfNeeded()
    }

    isolated deinit {
        cleanup()
    }

    func cleanup() {
        isClosed = true
        saveTransactionID += 1
        activeSaveTask?.cancel()
        activeSaveCopyTask?.cancel()
        validationTask?.cancel()
        previewTask?.cancel()
        draftSaveTask?.cancel()
        uiStateSaveTask?.cancel()
        if let importObserver {
            NotificationCenter.default.removeObserver(importObserver)
            self.importObserver = nil
        }
        resolvePositionConfirmation(false)
    }

    func cancelInFlightOperations() async {
        saveTransactionID += 1
        resolvePositionConfirmation(false)
        if let task = activeSaveTask {
            task.cancel()
            _ = await task.value
        }
        if let copyTask = activeSaveCopyTask {
            copyTask.cancel()
            _ = try? await copyTask.value
        }
    }

    func suppressUIStatePersistenceForDeletion() {
        suppressUIStatePersistence = true
        didPersistUIStateOnClose = true
        uiStateSaveTask?.cancel()
    }

    func acquireLockForClose() async -> CloseLockOutcome {
        guard bridge.isReady else {
            return isDirty ? .dirtyNeedsConfirmation : .lockedClean
        }
        let result = await bridge.lockForSave(confirmedRevisions: tabs.confirmedVersionsForBridge())
        switch result {
        case .failure:
            return .dirtyNeedsConfirmation
        case .success(let response):
            if response.composing || !response.locked {
                return .dirtyNeedsConfirmation
            }
            guard applyBridgeSnapshots(response.snapshots) else {
                _ = await bridge.releaseSaveLock()
                return .dirtyNeedsConfirmation
            }
            if isDirty {
                _ = await bridge.releaseSaveLock()
                return .dirtyNeedsConfirmation
            }
            return .lockedClean
        }
    }

    func releaseCloseLock() async {
        guard bridge.isReady else { return }
        _ = await bridge.releaseSaveLock()
    }

    func prepareForClose(discardDraft: Bool, skipUIStatePersist: Bool = false) async {
        if skipUIStatePersist {
            suppressUIStatePersistenceForDeletion()
        } else if !didPersistUIStateOnClose && !suppressUIStatePersistence {
            await persistUIStateSynchronously()
        } else {
            didPersistUIStateOnClose = true
            uiStateSaveTask?.cancel()
        }
        isClosed = true
        await cancelInFlightOperations()
        validationTask?.cancel()
        previewTask?.cancel()
        draftSaveTask?.cancel()
        if let importObserver {
            NotificationCenter.default.removeObserver(importObserver)
            self.importObserver = nil
        }
        if discardDraft {
            do {
                try await draftWriter.clear(
                    for: bookID,
                    workspaceID: workspace.workspaceID,
                    throughRevision: workspace.workspaceRevision,
                    invalidateWorkspace: true
                )
            } catch {
                Self.log.error("Failed to clear draft on close: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            await draftWriter.invalidate(workspaceID: workspace.workspaceID)
            await draftWriter.drain()
        }
    }

    func persistUIStateFromCacheIfNeeded() {
        guard !didPersistUIStateOnClose, !suppressUIStatePersistence else { return }
        didPersistUIStateOnClose = true
        uiStateSaveTask?.cancel()
        let state = buildUIStateSnapshot(capturedBridgeStates: nil, capturedPreviewScrollY: nil)
        guard !suppressUIStatePersistence else { return }
        stateStore.save(state, synchronous: true)
    }

    func updateWindowGeometry(frame: NSRect?, sidebarWidth: Double?, editorSplitRatio: Double?) {
        var changed = false
        if let frame {
            if currentWindowFrame != frame {
                currentWindowFrame = frame
                changed = true
            }
        }
        if let sidebarWidth, sidebarWidth > 0 {
            if currentSidebarWidth == nil || abs((currentSidebarWidth ?? 0) - sidebarWidth) >= 1 {
                currentSidebarWidth = sidebarWidth
                changed = true
            }
        }
        if let ratio = EditorLayoutState.clampedSplitRatio(editorSplitRatio) {
            if currentEditorSplitRatio == nil || abs((currentEditorSplitRatio ?? 0) - ratio) >= 0.005 {
                currentEditorSplitRatio = ratio
                changed = true
            }
        }
        if changed {
            scheduleUIStateSave()
        }
    }

    func updateFilesScrollOffset(_ y: Double) {
        let clamped = max(0, y)
        guard filesScrollOffsetY == nil || abs((filesScrollOffsetY ?? 0) - clamped) >= 1 else { return }
        filesScrollOffsetY = clamped
        scheduleUIStateSave()
    }

    func updateTOCScrollOffset(_ y: Double) {
        let clamped = max(0, y)
        guard tocScrollOffsetY == nil || abs((tocScrollOffsetY ?? 0) - clamped) >= 1 else { return }
        tocScrollOffsetY = clamped
        scheduleUIStateSave()
    }

    private func restorePersistedUIState(initialTarget: EditorOpenTarget?) {
        let saved = stateStore.load(for: bookID)

        if let saved {
            restoredWindowFrame = saved.windowFrame?.nsRect
            currentWindowFrame = restoredWindowFrame
            sidebarVisible = saved.layout.sidebarVisible
            restoredSidebarWidth = saved.layout.sidebarWidth
            currentSidebarWidth = restoredSidebarWidth
            previewVisible = saved.layout.previewVisible
            restoredEditorSplitRatio = EditorLayoutState.clampedSplitRatio(saved.layout.editorSplitRatio)
            currentEditorSplitRatio = restoredEditorSplitRatio
            diagnosticsVisible = saved.layout.diagnosticsVisible

            navigatorTab = FileNavigatorTab(storageKey: saved.navigator.selectedTabRaw)
            expandedGroups = Set(saved.navigator.expandedGroups)
            collapsedTOC = Set(saved.navigator.collapsedTOC)
            filesScrollOffsetY = saved.navigator.filesScrollOffsetY
            tocScrollOffsetY = saved.navigator.tocScrollOffsetY

            var validDocs: [String: EditorDocumentViewState] = [:]
            for (path, viewState) in saved.documents {
                let normalized = EpubPathResolver.normalize(path)
                if workspace.entryID(at: normalized) != nil {
                    validDocs[normalized] = viewState
                }
            }
            pendingViewStatesByPath = validDocs
            lastCapturedViewStatesByPath = validDocs

            let restoredTabIDs = saved.openTabPaths.compactMap { workspace.entryID(at: EpubPathResolver.normalize($0)) }

            if let initialTarget {
                if !restoredTabIDs.isEmpty {
                    tabs.restore(order: restoredTabIDs, activeEntryID: nil)
                }
                if let targetPath = resolveTargetPath(initialTarget) {
                    pendingViewStatesByPath.removeValue(forKey: targetPath)
                    lastCapturedViewStatesByPath.removeValue(forKey: targetPath)
                }
                open(target: initialTarget)
                return
            }

            let resolvedActiveID = saved.activeTabPath
                .flatMap { workspace.entryID(at: EpubPathResolver.normalize($0)) }
                ?? restoredTabIDs.first
                ?? defaultInitialEntry()

            if !restoredTabIDs.isEmpty {
                tabs.restore(order: restoredTabIDs, activeEntryID: resolvedActiveID)
            } else if let resolvedActiveID {
                _ = tabs.open(resolvedActiveID, activate: true)
            }

            let savedPreviewEntryID: EntryID? = saved.preview.previewPath.flatMap { rawPath in
                let normalized = EpubPathResolver.normalize(rawPath)
                guard let id = workspace.entryID(at: normalized),
                      let entry = workspace.entry(for: id),
                      entry.kind == .xhtml || entry.kind == .html
                else { return nil }
                return id
            }

            if let savedPreviewEntryID {
                lastPreviewedEntryID = savedPreviewEntryID
                desiredPreviewEntryID = savedPreviewEntryID
                pendingRestoredPreviewScrollY = saved.preview.scrollY
                pendingRestoredPreviewBlockID = saved.preview.activeBlockID
                suppressInitialSelectionPreviewSync = true
            }

            if let active = activeEntry {
                if active.kind == .xhtml || active.kind == .html {
                    if savedPreviewEntryID != active.id {
                        pendingRestoredPreviewScrollY = nil
                        pendingRestoredPreviewBlockID = nil
                        suppressInitialSelectionPreviewSync = false
                    }
                } else if savedPreviewEntryID == nil, !active.kind.isTextEditable {
                    previewStatus = .unsupported(mediaType: active.mediaType)
                }
            }
            return
        }

        if let initialTarget {
            open(target: initialTarget)
        } else if let firstTextEntry = defaultInitialEntry() {
            openEntry(firstTextEntry)
        }
    }

    private func resolveTargetPath(_ target: EditorOpenTarget) -> String? {
        switch target {
        case .chapter(let index, _):
            let spinePaths = workspace.package.spinePaths()
            guard index >= 0, index < spinePaths.count else { return nil }
            return spinePaths[index]
        case .path(let path, _):
            return EpubPathResolver.normalize(path)
        }
    }

    private func scheduleUIStateSave() {
        guard !isInitializingState, !isClosed, !didPersistUIStateOnClose, !suppressUIStatePersistence else { return }
        uiStateSaveTask?.cancel()
        uiStateSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.isClosed, !self.didPersistUIStateOnClose, !self.suppressUIStatePersistence else { return }
            let capturedBridge = await self.captureLiveBridgeViewStates()
            let capturedPreviewY = await self.preview.captureScrollY()
            guard !Task.isCancelled, !self.isClosed, !self.didPersistUIStateOnClose, !self.suppressUIStatePersistence else { return }
            let state = self.buildUIStateSnapshot(
                capturedBridgeStates: capturedBridge,
                capturedPreviewScrollY: capturedPreviewY
            )
            self.stateStore.save(state, synchronous: false)
        }
    }

    func persistUIStateSynchronously() async {
        guard !didPersistUIStateOnClose, !suppressUIStatePersistence else { return }
        didPersistUIStateOnClose = true
        uiStateSaveTask?.cancel()
        let capturedBridge = await captureLiveBridgeViewStates()
        let capturedPreviewY = await preview.captureScrollY()
        guard !suppressUIStatePersistence else { return }
        let state = buildUIStateSnapshot(
            capturedBridgeStates: capturedBridge,
            capturedPreviewScrollY: capturedPreviewY
        )
        stateStore.save(state, synchronous: true)
    }

    private func captureLiveBridgeViewStates() async -> [String: EditorDocumentViewState]? {
        guard bridge.isReady else { return nil }
        let result = await bridge.captureViewStates()
        guard case .success(let response) = result else { return nil }
        var byPath: [String: EditorDocumentViewState] = [:]
        for (entryIDString, viewState) in response.states {
            guard let id = EntryID(uuidString: entryIDString),
                  let path = workspace.entry(for: id)?.path
            else { continue }
            byPath[path] = viewState
            lastCapturedViewStatesByPath[path] = viewState
        }
        return byPath
    }

    private func buildUIStateSnapshot(
        capturedBridgeStates: [String: EditorDocumentViewState]?,
        capturedPreviewScrollY: Double?
    ) -> EditorWorkspaceUIState {
        let openTabPaths = tabs.order.compactMap { workspace.entry(for: $0)?.path }
        let openPathSet = Set(openTabPaths)

        var mergedDocuments: [String: EditorDocumentViewState] = [:]
        for (path, viewState) in pendingViewStatesByPath where openPathSet.contains(path) {
            mergedDocuments[path] = viewState
        }
        for (path, viewState) in lastCapturedViewStatesByPath where openPathSet.contains(path) {
            if mergedDocuments[path] == nil {
                mergedDocuments[path] = viewState
            }
        }
        if let capturedBridgeStates {
            for (path, viewState) in capturedBridgeStates where openPathSet.contains(path) {
                mergedDocuments[path] = viewState
            }
        }

        let previewPath = currentProjection?.path
            ?? lastPreviewedEntryID.flatMap { workspace.entry(for: $0)?.path }
        let previewScrollY = capturedPreviewScrollY ?? pendingRestoredPreviewScrollY ?? preview.lastKnownScrollY
        let previewActiveBlockID = lastSyncedBlock?.blockID ?? pendingRestoredPreviewBlockID

        return EditorWorkspaceUIState(
            schemaVersion: EditorWorkspaceUIState.currentSchemaVersion,
            bookID: bookID,
            updatedAt: .now,
            windowFrame: currentWindowFrame.map(EditorWindowFrameState.init),
            layout: EditorLayoutState(
                sidebarVisible: sidebarVisible,
                sidebarWidth: currentSidebarWidth,
                previewVisible: previewVisible,
                editorSplitRatio: currentEditorSplitRatio,
                diagnosticsVisible: diagnosticsVisible
            ),
            navigator: EditorNavigatorState(
                selectedTabRaw: navigatorTab.storageKey,
                expandedGroups: Array(expandedGroups).sorted(),
                collapsedTOC: Array(collapsedTOC).sorted(),
                filesScrollOffsetY: filesScrollOffsetY,
                tocScrollOffsetY: tocScrollOffsetY
            ),
            openTabPaths: openTabPaths,
            activeTabPath: activeEntry?.path,
            documents: mergedDocuments,
            preview: EditorPreviewState(
                previewPath: previewPath,
                scrollY: max(0, previewScrollY),
                activeBlockID: previewActiveBlockID
            )
        )
    }

    func refreshDirtyStateFromBridge() async {
        guard bridge.isReady, !isSaving, pendingRecoveryDraft == nil else { return }
        let confirmed = tabs.confirmedVersionsForBridge()
        guard !confirmed.isEmpty else { return }
        let result = await bridge.requestSnapshot(confirmedRevisions: confirmed)
        if case .success(let response) = result, !response.composing, !response.snapshots.isEmpty {
            _ = applyBridgeSnapshots(response.snapshots)
        }
    }

    func tabPresentations() -> [EditorTabPresentation] {
        let errorEntries = Set(diagnostics.compactMap { $0.severity == .error ? $0.entryID : nil })
        let dirtyEntries = dirtyEntryIDs()

        let entries = tabs.order.compactMap { workspace.entry(for: $0) }
        var nameCounts: [String: Int] = [:]
        for entry in entries {
            nameCounts[entry.displayName, default: 0] += 1
        }

        return entries.map { entry in
            let duplicate = (nameCounts[entry.displayName] ?? 0) > 1
            let disambiguator: String?
            if duplicate {
                let dir = EpubPathResolver.directory(of: entry.path)
                disambiguator = dir.isEmpty ? nil : (dir as NSString).lastPathComponent
            } else {
                disambiguator = nil
            }
            let section = EpubMediaType.section(for: entry.path, mediaType: entry.mediaType)
            return EditorTabPresentation(
                id: entry.id.uuidString,
                title: entry.displayName,
                path: entry.path,
                disambiguator: disambiguator,
                icon: iconName(for: section, mediaType: entry.mediaType, path: entry.path),
                isDirty: dirtyEntries.contains(entry.id),
                hasError: errorEntries.contains(entry.id)
            )
        }
    }

    func diagnosticRowItems() -> [DiagnosticRowItem] {
        diagnostics.map { diag in
            let severity: DiagnosticRowItem.Severity
            switch diag.severity {
            case .error: severity = .error
            case .warning: severity = .warning
            case .info: severity = .info
            }
            return DiagnosticRowItem(
                id: diag.id,
                severity: severity,
                entryID: diag.entryID?.uuidString,
                path: diag.path,
                line: diag.line,
                column: diag.column,
                message: diag.message,
                isPreexisting: baselineDiagnosticIDs.contains(diag.id)
            )
        }
    }

    func open(target: EditorOpenTarget) {
        switch target {
        case .chapter(let index, let offset):
            let spinePaths = workspace.package.spinePaths()
            guard index >= 0, index < spinePaths.count,
                  let entryID = workspace.entryID(at: spinePaths[index]) else {
                if let fallback = defaultInitialEntry() {
                    openEntry(fallback)
                }
                return
            }
            let targetPath = spinePaths[index]
            pendingViewStatesByPath.removeValue(forKey: targetPath)
            lastCapturedViewStatesByPath.removeValue(forKey: targetPath)
            pendingRestoredPreviewScrollY = nil
            pendingRestoredPreviewBlockID = nil
            suppressInitialSelectionPreviewSync = false
            openEntry(entryID, restoreViewState: false)
            if let offset {
                scheduleJumpToApproximateTextOffset(max(0, offset), in: entryID)
            }

        case .path(let path, let fragment):
            let normalized = EpubPathResolver.normalize(path)
            guard let entryID = workspace.entryID(at: normalized) else { return }
            if let fragment, !fragment.isEmpty {
                pendingViewStatesByPath.removeValue(forKey: normalized)
                lastCapturedViewStatesByPath.removeValue(forKey: normalized)
                pendingRestoredPreviewScrollY = nil
                pendingRestoredPreviewBlockID = nil
                suppressInitialSelectionPreviewSync = false
                openEntry(entryID, restoreViewState: false)
                scheduleJumpToFragment(fragment, in: entryID)
            } else {
                openEntry(entryID)
            }
        }
    }

    func openEntry(idString: String) {
        guard let entryID = EntryID(uuidString: idString) else { return }
        openEntry(entryID)
    }

    func openEntry(_ entryID: EntryID, restoreViewState: Bool = true) {
        guard let entry = workspace.entry(for: entryID) else { return }
        let wasLoadedInBridge = tabs.state(for: entryID)?.isLoadedInBridge ?? false
        let state = tabs.open(entryID, activate: true)
        notifyStateChange()
        scheduleUIStateSave()

        if entry.kind.isTextEditable {
            if bridge.isReady {
                Task {
                    await syncTabToBridge(
                        entry: entry,
                        state: state,
                        wasAlreadyOpen: wasLoadedInBridge,
                        restoreViewState: restoreViewState
                    )
                }
            }
            if bridge.isReady {
                updatePreviewForActiveEntry(entry)
            }
        } else {
            cursorLine = nil
            cursorColumn = nil
            canUndo = false
            canRedo = false
            if currentProjection == nil {
                previewStatus = .unsupported(mediaType: entry.mediaType)
            }
        }
    }

    func closeTab(idString: String) {
        guard let entryID = EntryID(uuidString: idString) else { return }
        closeTab(entryID)
    }

    func closeActiveTab() {
        guard let activeEntryID else { return }
        closeTab(activeEntryID)
    }

    func closeTab(_ entryID: EntryID) {
        guard pendingRecoveryDraft == nil, !isSaving else { return }
        guard let closingState = tabs.state(for: entryID) else { return }

        Task {
            if closingState.isLoadedInBridge && bridge.isReady {
                let confirmed = tabs.confirmedVersionsForBridge()
                let snapshotRes = await bridge.requestSnapshot(confirmedRevisions: confirmed)
                switch snapshotRes {
                case .failure(let error):
                    errorMessage = error.localizedDescription
                    return
                case .success(let response):
                    if response.composing {
                        errorMessage = "请先完成中文输入法候选词上屏后再关闭标签页。"
                        return
                    }
                    guard applyBridgeSnapshots(response.snapshots) else {
                        return
                    }
                }
                let closeRes = await bridge.closeDocument(
                    entryID: entryID.uuidString,
                    generation: closingState.generation
                )
                if case .failure(let error) = closeRes {
                    errorMessage = error.localizedDescription
                    return
                }
            }

            if let closingPath = workspace.entry(for: entryID)?.path {
                pendingViewStatesByPath.removeValue(forKey: closingPath)
                lastCapturedViewStatesByPath.removeValue(forKey: closingPath)
            }
            let nextActive = tabs.close(entryID)
            refreshNavigatorBadges()
            notifyStateChange()
            scheduleUIStateSave()

            if let nextActive, let entry = workspace.entry(for: nextActive) {
                if entry.kind.isTextEditable {
                    if let state = tabs.state(for: nextActive), bridge.isReady {
                        await syncTabToBridge(entry: entry, state: state, wasAlreadyOpen: state.isLoadedInBridge)
                    }
                    updatePreviewForActiveEntry(entry)
                }
            } else {
                cursorLine = nil
                cursorColumn = nil
                canUndo = false
                canRedo = false
            }
        }
    }

    func jumpToDiagnostic(_ item: DiagnosticRowItem) {
        let entryID: EntryID?
        if let idString = item.entryID {
            entryID = EntryID(uuidString: idString)
        } else {
            entryID = workspace.entryID(at: item.path)
        }
        guard let entryID else { return }
        openEntry(entryID)
        if let line = item.line {
            let column = item.column ?? 1
            executeJump { [weak self] in
                Task { [weak self] in
                    guard let self else { return }
                    _ = await self.bridge.executeCommand(
                        "goToLine",
                        payload: ["line": line, "column": column, "focus": true]
                    )
                }
            }
        }
    }

    func jumpToNextDiagnostic() {
        let rows = diagnosticRowItems()
        guard !rows.isEmpty else { return }
        if diagnosticCycleIndex < 0 || diagnosticCycleIndex >= rows.count {
            diagnosticCycleIndex = 0
        } else {
            diagnosticCycleIndex = (diagnosticCycleIndex + 1) % rows.count
        }
        jumpToDiagnostic(rows[diagnosticCycleIndex])
    }

    func jumpToPreviousDiagnostic() {
        let rows = diagnosticRowItems()
        guard !rows.isEmpty else { return }
        if diagnosticCycleIndex <= 0 || diagnosticCycleIndex >= rows.count {
            diagnosticCycleIndex = rows.count - 1
        } else {
            diagnosticCycleIndex -= 1
        }
        jumpToDiagnostic(rows[diagnosticCycleIndex])
    }

    func executeEditorCommand(_ command: String, payload: [String: Any] = [:]) {
        guard bridge.isReady, pendingRecoveryDraft == nil else { return }
        Task {
            _ = await bridge.executeCommand(command, payload: payload)
        }
    }

    func adjustFontSize(delta: Double) {
        setFontSize(fontSize + delta)
    }

    func resetFontSize() {
        setFontSize(EditorTheme.defaultFontSize)
    }

    func setFontSize(_ size: Double) {
        let clamped = min(max(size, EditorTheme.minFontSize), EditorTheme.maxFontSize)
        guard clamped != fontSize else { return }
        fontSize = clamped
        EditorTheme.saveFontSize(clamped)
        applyTheme(for: lastKnownAppearance)
    }

    func applyTheme(for appearance: NSAppearance?) {
        lastKnownAppearance = appearance
        guard bridge.isReady else { return }
        let theme = EditorTheme.current(for: appearance, fontSize: fontSize)
        Task {
            _ = await bridge.setTheme(theme)
        }
    }

    func revalidateNow() {
        validationTask?.cancel()
        pendingValidationEntryIDs.removeAll()
        pendingStructuralValidation = false
        let snapshot = workspace.makeSnapshot()
        validationTask = Task { [weak self] in
            let results = await Self.validateAllOffMain(snapshot: snapshot)
            guard !Task.isCancelled, let self else { return }
            self.updateDiagnostics(results)
            self.pushDiagnosticsToBridge()
            self.notifyStateChange()
        }
    }

    func restorePendingDraft() {
        guard let draft = pendingRecoveryDraft else { return }
        let wasMismatch = recoveryBaseDigestMismatch || draft.metadata.isBaseMismatchRecovery
        let originalDigest = draft.metadata.originalBaseDigest ?? draft.metadata.baseDigest
        do {
            let affectedIDs = try workspace.restoreDraft(draft)
            pendingRecoveryDraft = nil
            recoveryBaseDigestMismatch = false
            isBaseMismatchRecoveryMode = wasMismatch
            recoveryOriginalBaseDigest = wasMismatch ? originalDigest : nil

            rebuildNavigatorStructure()

            Task {
                let capturedStates = await captureLiveBridgeViewStates() ?? [:]
                await rehydrateAllOpenTabsEditability(updatedEntries: affectedIDs, preservedViewStates: capturedStates)
                if let activeEntry, activeEntry.kind.isTextEditable {
                    updatePreviewForActiveEntry(activeEntry)
                }
            }
            scheduleSaveScopeValidation()
            notifyStateChange()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func discardPendingDraft() {
        guard pendingRecoveryDraft != nil else { return }
        pendingRecoveryDraft = nil
        recoveryBaseDigestMismatch = false
        recoveryOriginalBaseDigest = nil
        notifyStateChange()

        Task {
            let capturedStates = await captureLiveBridgeViewStates() ?? [:]
            do {
                try await draftWriter.clear(
                    for: bookID,
                    workspaceID: workspace.workspaceID,
                    throughRevision: workspace.workspaceRevision,
                    invalidateWorkspace: false
                )
            } catch {
                errorMessage = error.localizedDescription
            }
            await rehydrateAllOpenTabsEditability(updatedEntries: [], preservedViewStates: capturedStates)
            if let activeEntry, activeEntry.kind.isTextEditable {
                updatePreviewForActiveEntry(activeEntry)
            }
        }
    }

    @discardableResult
    func save() async -> Bool {
        if let existing = activeSaveTask {
            return await existing.value
        }
        guard !isClosed, !isSavingCopy else { return false }

        if pendingRecoveryDraft != nil {
            errorMessage = "请先决定恢复或丢弃本地恢复草稿后再保存。"
            return false
        }
        if isBaseMismatchRecoveryMode {
            errorMessage = "当前处于版本不匹配恢复模式，无法原地覆盖原书，请使用“保存副本”。"
            return false
        }
        if workspace.isEditingBlocked {
            errorMessage = EpubArchiveError.editingRestricted(workspace.restrictions).localizedDescription
            return false
        }
        if isComposing {
            errorMessage = "请先完成中文输入法候选词上屏后再保存。"
            return false
        }

        saveTransactionID += 1
        let txID = saveTransactionID
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            return await self.performSaveTransaction(transactionID: txID)
        }
        activeSaveTask = task
        let outcome = await task.value
        if activeSaveTask == task {
            activeSaveTask = nil
        }
        return outcome
    }

    private func performSaveTransaction(transactionID: Int) async -> Bool {
        isSaving = true
        notifyStateChange()

        var lockAcquired = false
        defer {
            isSaving = false
            notifyStateChange()
            if lockAcquired {
                Task { [bridge] in
                    _ = await bridge.releaseSaveLock()
                }
            }
        }

        if bridge.isReady {
            let lockResult = await bridge.lockForSave(confirmedRevisions: tabs.confirmedVersionsForBridge())
            switch lockResult {
            case .failure(let error):
                errorMessage = error.localizedDescription
                return false
            case .success(let response):
                if response.composing || !response.locked {
                    errorMessage = "请先完成中文输入法候选词上屏后再保存。"
                    return false
                }
                lockAcquired = true
                guard applyBridgeSnapshots(response.snapshots) else {
                    await releaseBridgeSaveLock(&lockAcquired)
                    return false
                }
            }
        }

        guard !isClosed, !Task.isCancelled, transactionID == saveTransactionID else {
            await releaseBridgeSaveLock(&lockAcquired)
            return false
        }

        let snapshot = workspace.makeSnapshot()
        let statsBaseline = currentBookStatsBaseline()
        let prepared: PreparedBookRevision
        do {
            prepared = try await BookRevisionCoordinator.prepare(
                snapshot: snapshot,
                statsBaseline: statsBaseline
            )
        } catch is CancellationError {
            await releaseBridgeSaveLock(&lockAcquired)
            return false
        } catch let error as BookRevisionError {
            await releaseBridgeSaveLock(&lockAcquired)
            handleBookRevisionError(error, snapshot: snapshot)
            return false
        } catch {
            await releaseBridgeSaveLock(&lockAcquired)
            errorMessage = error.localizedDescription
            return false
        }

        guard !isClosed, !Task.isCancelled, transactionID == saveTransactionID else {
            await releaseBridgeSaveLock(&lockAcquired)
            return false
        }

        updateDiagnostics(prepared.diagnostics)
        pushDiagnosticsToBridge()

        let eligibility = BookRevisionCoordinator.evaluateEligibility(for: prepared, in: modelContext)
        switch eligibility {
        case .allowed:
            let committed = await commitPreparedRevision(
                prepared,
                snapshotRevision: snapshot.revision,
                allowPositionReset: false,
                confirmedResetChapter: nil,
                transactionID: transactionID
            )
            await releaseBridgeSaveLock(&lockAcquired)
            return committed

        case .requiresPositionConfirmation(let chapter, _):
            let confirmed = await requestPositionShiftConfirmation(chapter: chapter)
            guard confirmed, !isClosed, !Task.isCancelled, transactionID == saveTransactionID else {
                await releaseBridgeSaveLock(&lockAcquired)
                return false
            }
            let committed = await commitPreparedRevision(
                prepared,
                snapshotRevision: snapshot.revision,
                allowPositionReset: true,
                confirmedResetChapter: chapter,
                transactionID: transactionID
            )
            await releaseBridgeSaveLock(&lockAcquired)
            return committed

        case .blocked(let reason):
            await releaseBridgeSaveLock(&lockAcquired)
            handleBlockReason(reason, snapshot: snapshot)
            return false
        }
    }

    private func currentBookStatsBaseline() -> BookStatsBaseline? {
        let id = bookID
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        guard let books = try? modelContext.fetch(descriptor),
              let book = books.first(where: { $0.file != nil }) ?? books.first
        else { return nil }
        return BookStatsBaseline(book: book)
    }

    private func releaseBridgeSaveLock(_ lockAcquired: inout Bool) async {
        guard lockAcquired else { return }
        lockAcquired = false
        _ = await bridge.releaseSaveLock()
    }

    func beginSaveCopy() {
        guard canSaveCopy else { return }
        Task {
            guard await synchronizeAllTabs() else { return }
            let snapshot = workspace.makeSnapshot()
            saveCopyRequest = SaveCopyRequest(
                defaultBookName: bookName,
                defaultFileName: bookExportName,
                snapshot: snapshot
            )
        }
    }

    func exportCopy(snapshot: WorkspaceSnapshot, to url: URL) async throws {
        isSavingCopy = true
        notifyStateChange()
        let task = Task<Void, Error> {
            _ = try await BookRevisionCoordinator.exportCopy(from: snapshot, to: url)
        }
        activeSaveCopyTask = task
        defer {
            activeSaveCopyTask = nil
            isSavingCopy = false
            notifyStateChange()
        }
        try await task.value
    }

    func saveCopyAsNewBook(snapshot: WorkspaceSnapshot, name: String) async throws {
        isSavingCopy = true
        notifyStateChange()
        let category: BookCategory?
        if let bookCategoryID {
            let descriptor = FetchDescriptor<BookCategory>(predicate: #Predicate { $0.id == bookCategoryID })
            category = try? modelContext.fetch(descriptor).first
        } else {
            category = nil
        }
        let author = bookAuthor
        let context = modelContext
        let task = Task<Void, Error> {
            _ = try await BookRevisionCoordinator.saveCopyAsNewBook(
                from: snapshot,
                name: name,
                author: author,
                category: category,
                in: context
            )
        }
        activeSaveCopyTask = task
        defer {
            activeSaveCopyTask = nil
            isSavingCopy = false
            notifyStateChange()
        }
        try await task.value
    }

    func resolvePositionConfirmation(_ confirmed: Bool) {
        positionShiftInfo = nil
        let continuation = positionConfirmationContinuation
        positionConfirmationContinuation = nil
        continuation?.resume(returning: confirmed)
    }

    private func requestPositionShiftConfirmation(chapter: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            positionConfirmationContinuation = continuation
            positionShiftInfo = PositionShiftInfo(
                message: "第 \(chapter + 1) 章的正文内容或章节结构发生变化。当前阅读位置将自动调整至该章开头，不会影响其他数据。是否继续保存？"
            )
        }
    }

    private func commitPreparedRevision(
        _ prepared: PreparedBookRevision,
        snapshotRevision: Int,
        allowPositionReset: Bool,
        confirmedResetChapter: Int?,
        transactionID: Int
    ) async -> Bool {
        guard !isClosed, !Task.isCancelled, transactionID == saveTransactionID else {
            return false
        }

        do {
            let options = BookRevisionCommitOptions(
                allowReadingPositionReset: allowPositionReset,
                confirmedResetChapter: confirmedResetChapter,
                syncLibraryMetadata: false
            )
            let result = try BookRevisionCoordinator.commit(
                prepared,
                options: options,
                in: modelContext,
                flushActiveReader: { [weak self] id in
                    self?.readers.flush(bookID: id)
                },
                onPublish: { [weak self] book in
                    guard let self else { return }
                    self.readers.replaceContentRevision(
                        for: book.id,
                        context: self.modelContext,
                        preparsedEpub: prepared.preparedEpub
                    )
                }
            )

            let previousOPFText: String?
            if let opfID = workspace.entryID(at: workspace.package.opfPath) {
                previousOPFText = try? workspace.textDocument(for: opfID).currentText
            } else {
                previousOPFText = nil
            }
            workspace.installPreparedBaseline(prepared.preparedBaseline)
            if let opfID = workspace.entryID(at: workspace.package.opfPath),
               let newOPFText = try? workspace.textDocument(for: opfID).currentText,
               newOPFText != previousOPFText,
               tabs.state(for: opfID)?.isLoadedInBridge == true,
               let bumped = tabs.bumpGeneration(for: opfID),
               bridge.isReady {
                _ = await bridge.applyExternalText(
                    entryID: opfID.uuidString,
                    generation: bumped.generation,
                    revision: 0,
                    text: newOPFText
                )
            }

            draftSaveTask?.cancel()
            do {
                try await draftWriter.clear(
                    for: bookID,
                    workspaceID: workspace.workspaceID,
                    throughRevision: snapshotRevision,
                    invalidateWorkspace: false
                )
            } catch {
                Self.log.error("Failed to clear draft after save: \(error.localizedDescription, privacy: .public)")
            }

            pendingRecoveryDraft = nil
            recoveryBaseDigestMismatch = false
            isBaseMismatchRecoveryMode = false
            recoveryOriginalBaseDigest = nil
            remoteConflictInfo = nil
            baselineDiagnosticIDs = Set(diagnostics.map(\.id))
            rebuildNavigatorStructure()
            Self.log.info("Saved book revision \(result.contentDigest, privacy: .public)")
            notifyStateChange()
            return true
        } catch let error as BookRevisionError {
            handleBookRevisionError(error, snapshot: workspace.makeSnapshot())
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func handleBookRevisionError(_ error: BookRevisionError, snapshot: WorkspaceSnapshot) {
        switch error {
        case .blocked(let reason):
            handleBlockReason(reason, snapshot: snapshot)
        case .confirmationRequired(let chapter):
            errorMessage = "第 \(chapter + 1) 章需要确认阅读位置重置后保存。"
        case .bookNotFound:
            remoteConflictInfo = RemoteConflictInfo(
                title: "书籍已不存在",
                message: "这本书已从书库中删除，无法原地保存。您可以将当前修改保存为副本。"
            )
        }
    }

    private func handleBlockReason(_ reason: BookRevisionBlockReason, snapshot: WorkspaceSnapshot) {
        switch reason {
        case .validationErrors(let errors):
            updateDiagnostics(errors)
            diagnosticsVisible = true
            pushDiagnosticsToBridge()
            errorMessage = reason.message

        case .conflict(let conflict):
            remoteConflictInfo = RemoteConflictInfo(
                title: "无法原地保存",
                message: conflict.message
            )

        case .affectedRelatedData:
            let spinePaths = snapshot.package.spinePaths()
            let affected = workspace.snapshot.changedPaths.filter { spinePaths.contains($0) }.sorted()
            saveBlockedInfo = SaveBlockedInfo(
                title: "此修改会影响已有标注或 AI 记录",
                message: reason.message,
                affectedChapters: affected
            )

        case .relatedDataUnavailable:
            saveBlockedInfo = SaveBlockedInfo(
                title: "无法核验关联数据",
                message: reason.message,
                affectedChapters: []
            )
        }
    }

    private func synchronizeAllTabs() async -> Bool {
        guard bridge.isReady else { return true }
        let confirmed = tabs.confirmedVersionsForBridge()
        let result = await bridge.requestSnapshot(confirmedRevisions: confirmed)
        switch result {
        case .success(let response):
            if response.composing {
                errorMessage = "请先完成中文输入法候选词上屏后再继续。"
                return false
            }
            return applyBridgeSnapshots(response.snapshots)
        case .failure(let error):
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    private func applyBridgeSnapshots(_ snapshots: [EditorSnapshotItem]) -> Bool {
        var allSucceeded = true
        for item in snapshots {
            guard let entryID = EntryID(uuidString: item.entryID) else { continue }
            let applied = applyConfirmedText(
                item.text,
                entryID: entryID,
                generation: item.generation,
                revision: item.revision,
                updatePreview: true
            )
            if !applied {
                allSucceeded = false
            }
        }
        return allSucceeded
    }

    @discardableResult
    private func applyConfirmedText(
        _ text: String,
        entryID: EntryID,
        generation: Int,
        revision: Int,
        updatePreview: Bool
    ) -> Bool {
        guard let state = tabs.state(for: entryID),
              state.generation == generation,
              revision >= state.confirmedRevision
        else { return true }

        do {
            let changed = try workspace.updateText(text, for: entryID)
            _ = tabs.markConfirmedSnapshot(entryID, generation: generation, revision: revision)
            let isStructural = isStructuralEntry(entryID)
            if changed && isStructural {
                rebuildNavigatorStructure()
            } else {
                refreshNavigatorBadges()
            }
            notifyStateChange()
            if changed || workspace.isDirty {
                scheduleIncrementalValidation(for: entryID, includeStructural: isStructural)
                scheduleDraftPersistence()
            }
            if updatePreview, let entry = workspace.entry(for: entryID) {
                updatePreviewAfterEdit(entry: entry, text: text, docGeneration: generation, docRevision: revision)
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func isStructuralEntry(_ entryID: EntryID) -> Bool {
        guard let path = workspace.entry(for: entryID)?.path else { return false }
        let pkg = workspace.package
        return path == pkg.containerPath
            || path == pkg.opfPath
            || path == pkg.navPath
            || path == pkg.ncxPath
            || path == pkg.tocSourcePath
    }

    private func setupBridgeCallbacks() {
        bridge.onEvent = { [weak self] event in
            self?.handleBridgeEvent(event)
        }
        bridge.onWebProcessTerminated = { [weak self] in
            guard let self else { return }
            self.tabs.markAllUnloaded()
            self.bridge.reload()
        }
        bridge.webView.onAppearanceChange = { [weak self] appearance in
            self?.applyTheme(for: appearance)
        }
        bridge.webView.onUndoAction = { [weak self] in
            self?.executeEditorCommand("undo")
        }
        bridge.webView.onRedoAction = { [weak self] in
            self?.executeEditorCommand("redo")
        }
        bridge.webView.canPerformEditorUndo = { [weak self] in
            guard let self, self.pendingRecoveryDraft == nil else { return false }
            return self.canUndo
        }
        bridge.webView.canPerformEditorRedo = { [weak self] in
            guard let self, self.pendingRecoveryDraft == nil else { return false }
            return self.canRedo
        }
        bridge.webView.onFindAction = { [weak self] action in
            switch action {
            case .showFindPanel:
                self?.executeEditorCommand("find")
            case .next:
                self?.executeEditorCommand("findNext")
            case .previous:
                self?.executeEditorCommand("findPrev")
            case .replace, .replaceAll, .replaceAndFind:
                self?.executeEditorCommand("replace")
            default:
                self?.executeEditorCommand("find")
            }
        }
    }

    private func setupPreviewCallbacks() {
        preview.onBlockClick = { [weak self] blockID, previewRevision in
            self?.handlePreviewBlockClick(blockID: blockID, previewRevision: previewRevision)
        }
        preview.onNavigateInternalLink = { [weak self] path, fragment in
            self?.open(target: .path(path, fragment: fragment))
        }
        preview.onScrollChange = { [weak self] _ in
            self?.scheduleUIStateSave()
        }
        preview.onRestoredLoadFinished = { [weak self] in
            self?.suppressInitialSelectionPreviewSync = false
            self?.initialHydratedSelectionOffset = nil
        }
    }

    private func setupSyncObserver() {
        importObserver = NotificationCenter.default.addObserver(
            forName: SyncMonitor.didImport,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkRemoteConflict()
            }
        }
    }

    private func checkRemoteConflict() {
        guard remoteConflictInfo == nil else { return }
        if let conflict = try? EditorConflictDetector.detect(
            bookID: bookID,
            baseDigest: workspace.baseDigest,
            in: modelContext
        ) {
            remoteConflictInfo = RemoteConflictInfo(
                title: "检测到远端变更",
                message: conflict.message
            )
        }
    }

    private func loadInitialDraftState() {
        do {
            switch try draftStore.load(for: bookID, expectedBaseDigest: workspace.baseDigest) {
            case .none:
                break
            case .available(let draft):
                pendingRecoveryDraft = draft
                recoveryBaseDigestMismatch = false
            case .baseDigestMismatch(let draft):
                pendingRecoveryDraft = draft
                recoveryBaseDigestMismatch = true
            }
        } catch {
            Self.log.error("Failed to load editor draft: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func runInitialValidation() {
        let snapshot = workspace.makeSnapshot()
        let initialEntryID = activeEntryID
        validationTask = Task { [weak self] in
            let results = await Self.validateInitialOffMain(snapshot: snapshot, activeEntryID: initialEntryID)
            guard !Task.isCancelled, let self else { return }
            self.updateDiagnostics(results)
            self.baselineDiagnosticIDs = Set(results.map(\.id))
            self.pushDiagnosticsToBridge()
            self.notifyStateChange()
        }
    }

    private func updateDiagnostics(_ newDiagnostics: [EditorDiagnostic]) {
        diagnostics = newDiagnostics
        diagnosticCycleIndex = -1
        refreshNavigatorBadges()
        refreshStalePreviewBannerFromDiagnostics()
    }

    private func refreshStalePreviewBannerFromDiagnostics() {
        guard case .staleSyntaxError(let lastValidPath, _) = previewStatus else { return }
        let targetEntryID = desiredPreviewEntryID ?? activeEntryID ?? lastPreviewedEntryID
        if let targetEntryID, let specific = firstSyntaxErrorMessage(for: targetEntryID) {
            previewStatus = .staleSyntaxError(lastValidPath: lastValidPath, message: specific)
        }
    }

    private func handleBridgeEvent(_ event: EditorBridgeEvent) {
        switch event {
        case .ready:
            applyTheme(for: bridge.webView.effectiveAppearance)
            Task {
                await hydrateOpenTabsInBridge()
                if let action = pendingNavigationAction {
                    pendingNavigationAction = nil
                    action()
                }
            }

        case .documentChanged(_, let entryIDString, let generation, let revision):
            guard pendingRecoveryDraft == nil else { return }
            guard let entryID = EntryID(uuidString: entryIDString) else { return }
            tabs.markPendingChange(entryID, generation: generation, revision: revision)
            refreshNavigatorBadges()
            notifyStateChange()

        case .documentSnapshot(_, let entryIDString, let generation, let revision, let text):
            guard pendingRecoveryDraft == nil else { return }
            guard let entryID = EntryID(uuidString: entryIDString) else { return }
            _ = applyConfirmedText(
                text,
                entryID: entryID,
                generation: generation,
                revision: revision,
                updatePreview: true
            )

        case .selectionChanged(_, let entryIDString, let docGeneration, let docRevision, let line, let column, let offset, let blockID):
            guard entryIDString == activeEntryID?.uuidString,
                  let entryID = EntryID(uuidString: entryIDString)
            else { return }
            cursorLine = line
            cursorColumn = column
            latestSelection = LatestSelectionState(
                entryID: entryID,
                docGeneration: docGeneration,
                docRevision: docRevision,
                offset: offset,
                blockID: blockID
            )
            scheduleUIStateSave()

            if suppressInitialSelectionPreviewSync {
                if let initialOffset = initialHydratedSelectionOffset {
                    if offset == initialOffset {
                        return
                    }
                    suppressInitialSelectionPreviewSync = false
                    initialHydratedSelectionOffset = nil
                } else {
                    initialHydratedSelectionOffset = offset
                    return
                }
            }

            if suppressNextSelectionPreviewSync {
                suppressNextSelectionPreviewSync = false
                return
            }

            if let projection = currentProjection,
               projection.entryIDString == entryIDString,
               projectionMatchesSelectionVersion(projection, docGeneration: docGeneration, docRevision: docRevision) {
                let resolvedBlockID = blockID ?? projection.block(atOffset: offset)?.id
                if let resolvedBlockID,
                   lastSyncedBlock?.projectionRevision != projection.revision || lastSyncedBlock?.blockID != resolvedBlockID {
                    lastSyncedBlock = (projection.revision, resolvedBlockID)
                    preview.scrollToBlock(resolvedBlockID)
                }
            }

        case .viewportChanged:
            scheduleUIStateSave()

        case .historyChanged(_, let entryIDString, let canUndo, let canRedo):
            guard entryIDString == activeEntryID?.uuidString else { return }
            self.canUndo = canUndo
            self.canRedo = canRedo
            notifyStateChange()

        case .compositionChanged(_, _, let composing):
            isComposing = composing
        }
    }

    private func projectionMatchesSelectionVersion(
        _ projection: PreviewProjection,
        docGeneration: Int?,
        docRevision: Int?
    ) -> Bool {
        if let projGen = projection.docGeneration, let selGen = docGeneration, projGen != selGen {
            return false
        }
        if let projRev = projection.docRevision, let selRev = docRevision, projRev != selRev {
            return false
        }
        return true
    }

    private func handlePreviewBlockClick(blockID: String, previewRevision: Int) {
        guard let projection = currentProjection,
              projection.revision == previewRevision,
              let block = projection.block(id: blockID),
              let entryID = EntryID(uuidString: projection.entryIDString)
        else { return }

        lastSyncedBlock = (projection.revision, blockID)
        suppressNextSelectionPreviewSync = true
        if activeEntryID != entryID {
            openEntry(entryID)
        }
        Task {
            _ = await bridge.executeCommand(
                "goToOffset",
                payload: ["offset": block.from, "focus": true]
            )
        }
    }

    private func effectiveReadOnly(for entry: WorkspaceEntry) -> Bool {
        workspace.isEditingBlocked || !entry.isEditable || pendingRecoveryDraft != nil
    }

    private func hydrateOpenTabsInBridge() async {
        guard let active = tabs.activeEntryID,
              let entry = workspace.entry(for: active),
              entry.kind.isTextEditable,
              let state = tabs.state(for: active)
        else { return }

        await syncTabToBridge(entry: entry, state: state, wasAlreadyOpen: false, activate: true)
        pushDiagnosticsToBridge(for: active)
        if entry.kind == .xhtml || entry.kind == .html {
            updatePreviewForActiveEntry(entry)
        } else if let previewID = lastPreviewedEntryID,
                  let previewEntry = workspace.entry(for: previewID),
                  currentProjection == nil,
                  let doc = try? workspace.textDocument(for: previewID) {
            let previewTabState = tabs.state(for: previewID)
            schedulePreviewProjection(
                entry: previewEntry,
                text: doc.currentText,
                docGeneration: previewTabState?.generation,
                docRevision: previewTabState?.confirmedRevision,
                preserveScroll: false
            )
        }
    }

    private func rehydrateAllOpenTabsEditability(
        updatedEntries: Set<EntryID>,
        preservedViewStates: [String: EditorDocumentViewState]
    ) async {
        guard bridge.isReady else { return }
        let active = tabs.activeEntryID
        for id in tabs.order {
            guard let entry = workspace.entry(for: id),
                  entry.kind.isTextEditable,
                  let existingState = tabs.state(for: id),
                  existingState.isLoadedInBridge || id == active,
                  let doc = try? workspace.textDocument(for: id)
            else { continue }
            let state = tabs.bumpGeneration(for: id) ?? tabs.open(id, activate: id == active)
            let restoredViewState = preservedViewStates[entry.path]
                ?? pendingViewStatesByPath.removeValue(forKey: entry.path)
                ?? lastCapturedViewStatesByPath[entry.path]
            let res = await bridge.openDocument(
                entryID: id.uuidString,
                generation: state.generation,
                revision: 0,
                path: entry.path,
                language: entry.kind.editorLanguage,
                text: doc.currentText,
                activate: id == active,
                readOnly: effectiveReadOnly(for: entry),
                viewState: restoredViewState
            )
            if case .success = res {
                tabs.markLoaded(id, generation: state.generation, revision: 0)
                pushDiagnosticsToBridge(for: id)
            }
        }
    }

    private func syncTabToBridge(
        entry: WorkspaceEntry,
        state: EditorTabState,
        wasAlreadyOpen: Bool,
        activate: Bool = true,
        restoreViewState: Bool = true
    ) async {
        if wasAlreadyOpen && state.isLoadedInBridge {
            if activate {
                _ = await bridge.activateDocument(entryID: entry.id.uuidString)
            }
            pushDiagnosticsToBridge(for: entry.id)
            return
        }
        guard let doc = try? workspace.textDocument(for: entry.id) else { return }
        let restoredViewState: EditorDocumentViewState?
        if restoreViewState {
            restoredViewState = pendingViewStatesByPath.removeValue(forKey: entry.path)
                ?? lastCapturedViewStatesByPath[entry.path]
        } else {
            pendingViewStatesByPath.removeValue(forKey: entry.path)
            lastCapturedViewStatesByPath.removeValue(forKey: entry.path)
            restoredViewState = nil
        }
        let res = await bridge.openDocument(
            entryID: entry.id.uuidString,
            generation: state.generation,
            revision: state.confirmedRevision,
            path: entry.path,
            language: entry.kind.editorLanguage,
            text: doc.currentText,
            activate: activate,
            readOnly: effectiveReadOnly(for: entry),
            viewState: restoredViewState
        )
        if case .success = res {
            tabs.markLoaded(entry.id, generation: state.generation, revision: state.confirmedRevision)
            pushDiagnosticsToBridge(for: entry.id)
        }
    }

    private func updatePreviewForActiveEntry(_ entry: WorkspaceEntry) {
        switch entry.kind {
        case .xhtml, .html:
            desiredPreviewEntryID = entry.id
            lastPreviewedEntryID = entry.id
            guard let doc = try? workspace.textDocument(for: entry.id) else { return }
            let tabState = tabs.state(for: entry.id)
            schedulePreviewProjection(
                entry: entry,
                text: doc.currentText,
                docGeneration: tabState?.generation,
                docRevision: tabState?.confirmedRevision,
                preserveScroll: currentProjection?.entryIDString == entry.id.uuidString
            )
        case .css:
            if let lastID = lastPreviewedEntryID,
               let lastEntry = workspace.entry(for: lastID),
               let projection = currentProjection {
                desiredPreviewEntryID = lastID
                reloadPreviewForStylesheet(entry: lastEntry, projection: projection)
            } else if currentProjection == nil {
                previewStatus = .empty
            }
        default:
            if currentProjection == nil {
                previewStatus = .unsupported(mediaType: entry.mediaType)
            }
        }
    }

    private func updatePreviewAfterEdit(
        entry: WorkspaceEntry,
        text: String,
        docGeneration: Int,
        docRevision: Int
    ) {
        switch entry.kind {
        case .xhtml, .html:
            guard desiredPreviewEntryID == nil || desiredPreviewEntryID == entry.id else { return }
            desiredPreviewEntryID = entry.id
            lastPreviewedEntryID = entry.id
            schedulePreviewProjection(
                entry: entry,
                text: text,
                docGeneration: docGeneration,
                docRevision: docRevision,
                preserveScroll: true
            )
        case .css:
            if let lastID = lastPreviewedEntryID,
               desiredPreviewEntryID == nil || desiredPreviewEntryID == lastID,
               let lastEntry = workspace.entry(for: lastID),
               let projection = currentProjection {
                reloadPreviewForStylesheet(entry: lastEntry, projection: projection)
            }
        default:
            break
        }
    }

    private func schedulePreviewProjection(
        entry: WorkspaceEntry,
        text: String,
        docGeneration: Int?,
        docRevision: Int?,
        preserveScroll: Bool
    ) {
        previewTask?.cancel()
        previewRevisionCounter += 1
        let targetRevision = previewRevisionCounter
        let expectedEntryID = entry.id
        let snapshot = workspace.makeSnapshot()
        let isXHTML = entry.kind == .xhtml

        previewTask = Task { [weak self] in
            guard let self else { return }
            await self.bridge.waitUntilReady()
            guard !Task.isCancelled, self.desiredPreviewEntryID == expectedEntryID else { return }

            let result = await self.bridge.buildPreviewProjection(
                entryID: entry.id.uuidString,
                projectionRevision: targetRevision,
                docGeneration: docGeneration,
                docRevision: docRevision,
                text: text,
                isXHTML: isXHTML
            )
            guard !Task.isCancelled, self.desiredPreviewEntryID == expectedEntryID else { return }

            switch result {
            case .success(let payload):
                if payload.hasSyntaxError {
                    let message = self.firstSyntaxErrorMessage(for: entry.id) ?? "文档标记尚未闭合"
                    let lastPath = self.currentProjection?.path ?? entry.path
                    self.previewStatus = .staleSyntaxError(lastValidPath: lastPath, message: message)
                    return
                }
                let projection = PreviewProjection(
                    entryIDString: entry.id.uuidString,
                    path: entry.path,
                    revision: payload.projectionRevision ?? targetRevision,
                    docGeneration: payload.docGeneration ?? docGeneration,
                    docRevision: payload.docRevision ?? docRevision,
                    isXHTML: isXHTML,
                    html: payload.html,
                    blocks: payload.blocks
                )
                self.currentProjection = projection
                self.previewStatus = .ready(path: entry.path)

                let restoredScrollY = self.pendingRestoredPreviewScrollY
                let restoredBlockID = self.pendingRestoredPreviewBlockID
                self.pendingRestoredPreviewScrollY = nil
                self.pendingRestoredPreviewBlockID = nil

                var highlightBlockID: String?
                if restoredScrollY == nil,
                   let sel = self.latestSelection,
                   sel.entryID == entry.id,
                   self.projectionMatchesSelectionVersion(projection, docGeneration: sel.docGeneration, docRevision: sel.docRevision) {
                    highlightBlockID = sel.blockID ?? projection.block(atOffset: sel.offset)?.id
                    if let highlightBlockID {
                        self.lastSyncedBlock = (projection.revision, highlightBlockID)
                    }
                } else if let restoredBlockID {
                    self.lastSyncedBlock = (projection.revision, restoredBlockID)
                }

                self.preview.updateRevision(
                    workspaceRevision: snapshot.revision,
                    projection: projection,
                    resolveResource: Self.resourceResolver(for: snapshot),
                    preserveScroll: preserveScroll,
                    highlightBlockID: highlightBlockID,
                    initialScrollY: restoredScrollY,
                    restoreHighlightBlockID: restoredScrollY != nil ? restoredBlockID : nil
                )

            case .failure(let error):
                let lastPath = self.currentProjection?.path ?? entry.path
                self.previewStatus = .staleSyntaxError(lastValidPath: lastPath, message: error.localizedDescription)
            }
        }
    }

    private func reloadPreviewForStylesheet(entry: WorkspaceEntry, projection: PreviewProjection) {
        let snapshot = workspace.makeSnapshot()
        preview.reloadForStylesheetChange(
            workspaceRevision: snapshot.revision,
            projection: projection,
            resolveResource: Self.resourceResolver(for: snapshot)
        )
    }

    private static func resourceResolver(for snapshot: WorkspaceSnapshot) -> (String) -> (data: Data, mimeType: String)? {
        { path in
            let normalized = EpubPathResolver.normalize(path)
            guard let data = try? snapshot.data(at: normalized) else { return nil }
            let mime = PreviewSchemeHandler.inferredMIMEType(
                for: normalized,
                manifestType: snapshot.mediaType(at: normalized)
            )
            return (data, mime)
        }
    }

    private func firstSyntaxErrorMessage(for entryID: EntryID) -> String? {
        diagnostics.first { $0.entryID == entryID && $0.severity == .error }?.message
    }

    private func scheduleIncrementalValidation(for entryID: EntryID, includeStructural: Bool) {
        pendingValidationEntryIDs.insert(entryID)
        if includeStructural {
            pendingStructuralValidation = true
        }
        validationTask?.cancel()
        validationTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            let entriesToValidate = self.pendingValidationEntryIDs
            let validateStructural = self.pendingStructuralValidation
            self.pendingValidationEntryIDs.removeAll()
            self.pendingStructuralValidation = false
            let snapshot = self.workspace.makeSnapshot()
            let updated = await Self.validateIncrementalOffMain(
                snapshot: snapshot,
                entryIDs: entriesToValidate,
                includeStructural: validateStructural
            )
            if Task.isCancelled {
                self.pendingValidationEntryIDs.formUnion(entriesToValidate)
                if validateStructural {
                    self.pendingStructuralValidation = true
                }
                return
            }
            self.mergeIncrementalDiagnostics(
                updated,
                entryIDs: entriesToValidate,
                replacedStructural: validateStructural
            )
            if validateStructural || entriesToValidate.count > 1 {
                self.pushDiagnosticsToBridge()
            } else if let onlyID = entriesToValidate.first {
                self.pushDiagnosticsToBridge(for: onlyID)
            }
            self.notifyStateChange()
        }
    }

    private func scheduleSaveScopeValidation() {
        validationTask?.cancel()
        pendingValidationEntryIDs.removeAll()
        pendingStructuralValidation = false
        let snapshot = workspace.makeSnapshot()
        validationTask = Task { [weak self] in
            let results = await Self.validateForSaveOffMain(snapshot: snapshot)
            guard !Task.isCancelled, let self else { return }
            self.updateDiagnostics(results)
            self.pushDiagnosticsToBridge()
            self.notifyStateChange()
        }
    }

    private func mergeIncrementalDiagnostics(
        _ fresh: [EditorDiagnostic],
        entryIDs: Set<EntryID>,
        replacedStructural: Bool
    ) {
        let structuralOrigins: Set<DiagnosticOrigin> = [.restriction, .archive, .opfStructure, .manifest, .spine, .toc]
        var kept = diagnostics.filter { diag in
            if let diagEntryID = diag.entryID, entryIDs.contains(diagEntryID) { return false }
            if replacedStructural && structuralOrigins.contains(diag.origin) { return false }
            return true
        }
        kept.append(contentsOf: fresh)
        var seen: Set<String> = []
        let deduped = kept.filter { seen.insert($0.id).inserted }
        let sorted = deduped.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity < rhs.severity }
            if lhs.path != rhs.path { return lhs.path < rhs.path }
            if (lhs.line ?? 0) != (rhs.line ?? 0) { return (lhs.line ?? 0) < (rhs.line ?? 0) }
            return lhs.message < rhs.message
        }
        updateDiagnostics(sorted)
    }

    @concurrent
    nonisolated private static func validateInitialOffMain(
        snapshot: WorkspaceSnapshot,
        activeEntryID: EntryID?
    ) async -> [EditorDiagnostic] {
        guard !Task.isCancelled else { return [] }
        var results = EpubPackageValidator.validateStructural(snapshot: snapshot)
        guard !Task.isCancelled else { return [] }
        if let activeEntryID {
            results.append(contentsOf: EpubPackageValidator.validateEntry(entryID: activeEntryID, in: snapshot))
        }
        var seen: Set<String> = []
        return results.filter { seen.insert($0.id).inserted }
    }

    @concurrent
    nonisolated private static func validateIncrementalOffMain(
        snapshot: WorkspaceSnapshot,
        entryIDs: Set<EntryID>,
        includeStructural: Bool
    ) async -> [EditorDiagnostic] {
        guard !Task.isCancelled else { return [] }
        var results: [EditorDiagnostic] = []
        for entryID in entryIDs {
            guard !Task.isCancelled else { return [] }
            results.append(contentsOf: EpubPackageValidator.validateEntry(entryID: entryID, in: snapshot))
        }
        guard !Task.isCancelled else { return [] }
        if includeStructural {
            results.append(contentsOf: EpubPackageValidator.validateStructural(snapshot: snapshot))
        }
        return results
    }

    @concurrent
    nonisolated private static func validateForSaveOffMain(snapshot: WorkspaceSnapshot) async -> [EditorDiagnostic] {
        guard !Task.isCancelled else { return [] }
        return EpubPackageValidator.validateForSave(snapshot: snapshot)
    }

    @concurrent
    nonisolated private static func validateAllOffMain(snapshot: WorkspaceSnapshot) async -> [EditorDiagnostic] {
        guard !Task.isCancelled else { return [] }
        return EpubPackageValidator.validateAll(snapshot: snapshot)
    }

    private func scheduleDraftPersistence() {
        guard pendingRecoveryDraft == nil, !isClosed else { return }
        draftSaveTask?.cancel()
        let snapshot = workspace.makeSnapshot()
        let writer = draftWriter
        let id = bookID
        let wsID = workspace.workspaceID
        let mismatchMode = isBaseMismatchRecoveryMode
        let originalDigest = recoveryOriginalBaseDigest
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let generation = await writer.currentGeneration(for: id)
            guard !Task.isCancelled else { return }
            do {
                if snapshot.hasModifications {
                    _ = try await writer.save(
                        snapshot: snapshot,
                        generation: generation,
                        includeBaseBackup: false,
                        isBaseMismatchRecovery: mismatchMode,
                        originalBaseDigest: originalDigest
                    )
                } else {
                    try await writer.clear(for: id, workspaceID: wsID, throughRevision: snapshot.revision, invalidateWorkspace: false)
                }
            } catch {
                Self.log.error("Draft persistence failed: \(error.localizedDescription, privacy: .public)")
                if let self, !self.isClosed {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func pushDiagnosticsToBridge(for targetEntryID: EntryID? = nil) {
        guard bridge.isReady else { return }
        let entryIDs: [EntryID]
        if let targetEntryID {
            entryIDs = [targetEntryID]
        } else {
            entryIDs = tabs.order.filter { tabs.state(for: $0)?.isLoadedInBridge == true }
        }
        Task {
            for id in entryIDs {
                let payloads = diagnostics
                    .filter { $0.entryID == id }
                    .map { diag in
                        EditorDiagnosticPayload(
                            from: nil,
                            to: nil,
                            line: diag.line,
                            column: diag.column,
                            severity: diag.severity.rawValue,
                            message: diag.message,
                            source: diag.origin.rawValue
                        )
                    }
                _ = await bridge.setDiagnostics(entryID: id.uuidString, diagnostics: payloads)
            }
        }
    }

    private func rebuildNavigatorStructure() {
        let pkg = workspace.package
        navigatorTemplate = BookBrowserSection.allCases.compactMap { section in
            let browserItems = pkg.browserItems(in: section)
            guard !browserItems.isEmpty else { return nil }
            let items = browserItems.map { item in
                NavigatorTemplateItem(
                    entryID: item.entryID,
                    id: item.entryID.uuidString,
                    path: item.path,
                    name: item.displayName,
                    icon: iconName(for: item.section, mediaType: item.mediaType, path: item.path)
                )
            }
            return NavigatorTemplateGroup(id: section.rawValue, title: section.title, items: items)
        }
        cachedTOCItems = pkg.toc.map(convertTOCNode)
        refreshNavigatorBadges(force: true)
    }

    private func refreshNavigatorBadges(force: Bool = false) {
        let signature = NavigatorBadgeSignature(
            dirty: dirtyEntryIDs(),
            errors: Set(diagnostics.compactMap { $0.severity == .error ? $0.entryID : nil }),
            warnings: Set(diagnostics.compactMap { $0.severity == .warning ? $0.entryID : nil })
        )
        if !force, lastNavigatorBadgeSignature == signature {
            return
        }
        lastNavigatorBadgeSignature = signature
        cachedNavigatorGroups = navigatorTemplate.map { group in
            NavigatorFileGroup(
                id: group.id,
                title: group.title,
                items: group.items.map { item in
                    NavigatorFileItem(
                        id: item.id,
                        path: item.path,
                        name: item.name,
                        icon: item.icon,
                        isDirty: signature.dirty.contains(item.entryID),
                        hasError: signature.errors.contains(item.entryID),
                        hasWarning: signature.warnings.contains(item.entryID)
                    )
                }
            )
        }
    }

    private func defaultInitialEntry() -> EntryID? {
        if let firstSpine = workspace.package.spinePaths().first,
           let id = workspace.entryID(at: firstSpine) {
            return id
        }
        if let firstText = workspace.package.browserItems(in: .text).first {
            return firstText.entryID
        }
        return workspace.entryID(at: workspace.package.opfPath)
    }

    private func scheduleJumpToFragment(_ fragment: String, in entryID: EntryID) {
        guard let doc = try? workspace.textDocument(for: entryID) else { return }
        let patterns = ["id=\"\(fragment)\"", "id='\(fragment)'", "name=\"\(fragment)\"", "name='\(fragment)'"]
        let text = doc.currentText
        for pattern in patterns {
            if let range = text.range(of: pattern) {
                let utf16Offset = text.utf16.distance(from: text.utf16.startIndex, to: range.lowerBound)
                executeJump { [weak self] in
                    Task { [weak self] in
                        guard let self else { return }
                        _ = await self.bridge.executeCommand(
                            "goToOffset",
                            payload: ["offset": utf16Offset, "focus": true]
                        )
                    }
                }
                return
            }
        }
    }

    private func scheduleJumpToApproximateTextOffset(_ targetTextOffset: Int, in entryID: EntryID) {
        guard let doc = try? workspace.textDocument(for: entryID) else { return }
        let utf16Offset = Self.approximateSourceUTF16Offset(in: doc.currentText, forBodyTextOffset: targetTextOffset)
        executeJump { [weak self] in
            Task { [weak self] in
                guard let self else { return }
                _ = await self.bridge.executeCommand(
                    "goToOffset",
                    payload: ["offset": utf16Offset, "focus": true]
                )
            }
        }
    }

    private func executeJump(_ action: @escaping () -> Void) {
        if bridge.isReady {
            action()
        } else {
            pendingNavigationAction = action
        }
    }

    private static func approximateSourceUTF16Offset(in xhtml: String, forBodyTextOffset targetOffset: Int) -> Int {
        let lower = xhtml.lowercased()
        let searchStart: String.Index
        if let bodyRange = lower.range(of: "<body") {
            if let closeBracket = xhtml[bodyRange.upperBound...].firstIndex(of: ">") {
                searchStart = xhtml.index(after: closeBracket)
            } else {
                searchStart = bodyRange.upperBound
            }
        } else {
            searchStart = xhtml.startIndex
        }

        var inTag = false
        var visibleCount = 0
        var index = searchStart
        while index < xhtml.endIndex {
            let ch = xhtml[index]
            if ch == "<" {
                inTag = true
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                if visibleCount >= targetOffset {
                    return xhtml.utf16.distance(from: xhtml.utf16.startIndex, to: index)
                }
                visibleCount += String(ch).utf16.count
            }
            index = xhtml.index(after: index)
        }
        return xhtml.utf16.distance(from: xhtml.utf16.startIndex, to: searchStart)
    }

    private func dirtyEntryIDs() -> Set<EntryID> {
        var ids = workspace.changedEntryIDs
        for (id, state) in tabs.states where state.hasUnconfirmedEdits {
            ids.insert(id)
        }
        return ids
    }

    private func convertTOCNode(_ node: EpubPackageTOCNode) -> NavigatorTOCItem {
        NavigatorTOCItem(
            id: node.id,
            title: node.title,
            path: node.path,
            fragment: node.fragment,
            children: node.children.isEmpty ? nil : node.children.map(convertTOCNode)
        )
    }

    private func iconName(for section: BookBrowserSection, mediaType: String, path: String) -> String {
        switch section {
        case .text: return "doc.richtext"
        case .styles: return "paintbrush"
        case .images: return "photo"
        case .fonts: return "textformat"
        case .other:
            let ext = (path as NSString).pathExtension.lowercased()
            if ext == "opf" { return "shippingbox" }
            if ext == "ncx" || mediaType.contains("ncx") { return "list.bullet.indent" }
            if ext == "xml" { return "chevron.left.forwardslash.chevron.right" }
            return "doc"
        }
    }

    private func notifyStateChange() {
        onStateChange?()
    }
}
