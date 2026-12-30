import AppKit
import Observation
import SwiftData
import SwiftUI

private extension NSToolbarItem.Identifier {
    static let editorTogglePreview = NSToolbarItem.Identifier("Rede.Editor.TogglePreview")
    static let editorSaveCopy = NSToolbarItem.Identifier("Rede.Editor.SaveCopy")
    static let editorSave = NSToolbarItem.Identifier("Rede.Editor.Save")
}

@MainActor
private final class ContentGuidePinnedView: NSView {
    let contentArea = NSView()
    private var topConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        contentArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentArea)

        let fallbackTop = contentArea.topAnchor.constraint(equalTo: topAnchor)
        topConstraint = fallbackTop
        NSLayoutConstraint.activate([
            contentArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            fallbackTop,
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        topConstraint?.isActive = false
        if let layoutGuide = window?.contentLayoutGuide as? NSLayoutGuide {
            let guideTop = contentArea.topAnchor.constraint(equalTo: layoutGuide.topAnchor)
            guideTop.isActive = true
            topConstraint = guideTop
        } else {
            let fallbackTop = contentArea.topAnchor.constraint(equalTo: topAnchor)
            fallbackTop.isActive = true
            topConstraint = fallbackTop
        }
    }
}

@MainActor
private final class EditorSidebarContainerViewController: NSViewController {
    private let pinnedView = ContentGuidePinnedView()
    private let sidebarHost: NSHostingController<AnyView>

    init(
        session: EditorSession,
        modelContainer: ModelContainer,
        readers: ReaderWindowStore,
        store: EpubEditorWindowStore
    ) {
        self.sidebarHost = NSHostingController(
            rootView: AnyView(
                EditorSidebarContainerView(session: session)
                    .modelContainer(modelContainer)
                    .environment(readers)
                    .environment(store)
            )
        )
        self.sidebarHost.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = pinnedView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(sidebarHost)
        let hostView = sidebarHost.view
        hostView.translatesAutoresizingMaskIntoConstraints = false
        pinnedView.contentArea.addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.leadingAnchor.constraint(equalTo: pinnedView.contentArea.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: pinnedView.contentArea.trailingAnchor),
            hostView.topAnchor.constraint(equalTo: pinnedView.contentArea.topAnchor),
            hostView.bottomAnchor.constraint(equalTo: pinnedView.contentArea.bottomAnchor),
        ])
    }
}

@MainActor
private final class EditorInnerSplitViewController: NSSplitViewController {
    var onRatioChange: ((Double) -> Void)?

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard splitViewItems.count >= 2,
              !splitViewItems[1].isCollapsed
        else { return }
        let totalWidth = splitView.bounds.width
        guard totalWidth > 0 else { return }
        let editorWidth = splitView.arrangedSubviews.first?.frame.width ?? 0
        guard editorWidth > 0 else { return }
        onRatioChange?(Double(editorWidth / totalWidth))
    }
}

@MainActor
private final class EditorDetailContainerViewController: NSViewController {
    private let pinnedView = ContentGuidePinnedView()
    let bannerHost: NSHostingController<AnyView>
    let innerSplitController = EditorInnerSplitViewController()
    let editorItem: NSSplitViewItem
    let previewItem: NSSplitViewItem
    let statusBarHost: NSHostingController<AnyView>

    private var splitTopToContentConstraint: NSLayoutConstraint?
    private var splitTopToBannerConstraint: NSLayoutConstraint?
    private var bannerVisible = false
    private var isSyncingPreview = false
    private var previewCollapseObservation: NSKeyValueObservation?
    var onPreviewCollapseStateChange: ((Bool) -> Void)?
    var onEditorSplitRatioChange: ((Double) -> Void)?

    init(
        session: EditorSession,
        modelContainer: ModelContainer,
        readers: ReaderWindowStore,
        store: EpubEditorWindowStore
    ) {
        self.bannerHost = NSHostingController(
            rootView: AnyView(
                EditorBannerContainerView(session: session)
                    .modelContainer(modelContainer)
                    .environment(readers)
                    .environment(store)
            )
        )
        self.bannerHost.sizingOptions = [.intrinsicContentSize]

        let editorHost = NSHostingController(
            rootView: AnyView(
                EditorCenterPaneView(session: session)
                    .modelContainer(modelContainer)
                    .environment(readers)
                    .environment(store)
            )
        )
        editorHost.sizingOptions = []
        self.editorItem = NSSplitViewItem(viewController: editorHost)
        self.editorItem.minimumThickness = 280
        self.editorItem.holdingPriority = .defaultLow

        let previewHost = NSHostingController(
            rootView: AnyView(
                EditorPreviewContainerView(session: session)
                    .modelContainer(modelContainer)
                    .environment(readers)
                    .environment(store)
            )
        )
        previewHost.sizingOptions = []
        self.previewItem = NSSplitViewItem(viewController: previewHost)
        self.previewItem.minimumThickness = 240
        self.previewItem.canCollapse = true
        self.previewItem.holdingPriority = .defaultLow

        self.statusBarHost = NSHostingController(
            rootView: AnyView(
                EditorStatusBarContainerView(session: session)
                    .modelContainer(modelContainer)
                    .environment(readers)
                    .environment(store)
            )
        )
        self.statusBarHost.sizingOptions = []

        super.init(nibName: nil, bundle: nil)

        innerSplitController.splitView.isVertical = true
        innerSplitController.splitView.dividerStyle = .thin
        innerSplitController.addSplitViewItem(editorItem)
        innerSplitController.addSplitViewItem(previewItem)

        previewCollapseObservation = previewItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, !self.isSyncingPreview else { return }
                self.onPreviewCollapseStateChange?(self.previewItem.isCollapsed)
            }
        }
        innerSplitController.onRatioChange = { [weak self] ratio in
            self?.onEditorSplitRatioChange?(ratio)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = pinnedView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        addChild(bannerHost)
        addChild(innerSplitController)
        addChild(statusBarHost)

        let area = pinnedView.contentArea
        let bannerView = bannerHost.view
        let splitView = innerSplitController.view
        let statusView = statusBarHost.view

        bannerView.translatesAutoresizingMaskIntoConstraints = false
        splitView.translatesAutoresizingMaskIntoConstraints = false
        statusView.translatesAutoresizingMaskIntoConstraints = false

        bannerView.setContentHuggingPriority(.required, for: .vertical)
        bannerView.setContentCompressionResistancePriority(.required, for: .vertical)
        splitView.setContentHuggingPriority(.defaultLow, for: .vertical)
        splitView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        statusView.setContentHuggingPriority(.required, for: .vertical)
        statusView.setContentCompressionResistancePriority(.required, for: .vertical)

        area.addSubview(bannerView)
        area.addSubview(splitView)
        area.addSubview(statusView)

        let topToContent = splitView.topAnchor.constraint(equalTo: area.topAnchor)
        let topToBanner = splitView.topAnchor.constraint(equalTo: bannerView.bottomAnchor)
        splitTopToContentConstraint = topToContent
        splitTopToBannerConstraint = topToBanner

        NSLayoutConstraint.activate([
            bannerView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            bannerView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            bannerView.topAnchor.constraint(equalTo: area.topAnchor),

            splitView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: statusView.topAnchor),

            statusView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            statusView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            statusView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            statusView.heightAnchor.constraint(equalToConstant: EditorChromeMetrics.bottomBarHeight),
        ])

        applyBannerConstraintState()
    }

    func setBannerVisible(_ visible: Bool) {
        bannerVisible = visible
        applyBannerConstraintState()
    }

    private func applyBannerConstraintState() {
        bannerHost.view.isHidden = !bannerVisible
        splitTopToContentConstraint?.isActive = !bannerVisible
        splitTopToBannerConstraint?.isActive = bannerVisible
        bannerHost.view.invalidateIntrinsicContentSize()
        pinnedView.contentArea.needsLayout = true
    }

    func setPreviewVisible(_ visible: Bool, animated: Bool) {
        let shouldCollapse = !visible
        guard previewItem.isCollapsed != shouldCollapse else { return }
        isSyncingPreview = true
        if animated {
            previewItem.animator().isCollapsed = shouldCollapse
        } else {
            previewItem.isCollapsed = shouldCollapse
        }
        isSyncingPreview = false
    }
}

@MainActor
private final class EditorOuterSplitViewController: NSSplitViewController {
    var onCollapseStateChange: ((Bool) -> Void)?
    var onSidebarWidthChange: ((Double) -> Void)?

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        if let sidebarItem = splitViewItems.first {
            onCollapseStateChange?(sidebarItem.isCollapsed)
            if !sidebarItem.isCollapsed, let width = splitView.arrangedSubviews.first?.frame.width, width > 0 {
                onSidebarWidthChange?(Double(width))
            }
        }
    }
}

@MainActor
final class EpubEditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, NSToolbarDelegate, EditorCommandActions {
    private static let toolbarIdentifier = NSToolbar.Identifier("Rede.EpubEditor.Toolbar")

    let session: EditorSession
    private weak var store: EpubEditorWindowStore?
    private let outerSplitController = EditorOuterSplitViewController()
    private let sidebarItem: NSSplitViewItem
    private let detailController: EditorDetailContainerViewController
    private var closeState: EditorCloseState = .open
    private var activeCloseTask: Task<Bool, Never>?
    private var allowWindowClose = false
    private var isTrackingObservations = false
    private var isSyncingSidebar = false
    private var didApplyInitialSplitLayout = false
    private var previewToolbarItem: NSToolbarItem?
    private var saveCopyToolbarItem: NSToolbarItem?
    private var saveToolbarItem: NSToolbarItem?

    var bookID: Book.ID { session.bookID }
    var bookName: String { session.bookName }
    var isDirty: Bool { session.isDirty }

    init(
        session: EditorSession,
        modelContainer: ModelContainer,
        readers: ReaderWindowStore,
        store: EpubEditorWindowStore
    ) {
        self.session = session
        self.store = store

        let sidebarController = EditorSidebarContainerViewController(
            session: session,
            modelContainer: modelContainer,
            readers: readers,
            store: store
        )
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 340
        sidebarItem.canCollapse = true
        sidebarItem.automaticallyAdjustsSafeAreaInsets = false
        sidebarItem.holdingPriority = .defaultLow
        self.sidebarItem = sidebarItem

        let detailController = EditorDetailContainerViewController(
            session: session,
            modelContainer: modelContainer,
            readers: readers,
            store: store
        )
        self.detailController = detailController
        let detailItem = NSSplitViewItem(viewController: detailController)
        detailItem.minimumThickness = 320
        detailItem.automaticallyAdjustsSafeAreaInsets = false
        detailItem.holdingPriority = .defaultLow

        outerSplitController.splitView.isVertical = true
        outerSplitController.splitView.dividerStyle = .thin
        outerSplitController.addSplitViewItem(sidebarItem)
        outerSplitController.addSplitViewItem(detailItem)

        let initialRect: NSRect
        if let savedFrame = session.restoredWindowFrame {
            initialRect = WindowFramePersistence.FrameView.fittedFrame(savedFrame, fallback: NSScreen.main)
        } else {
            initialRect = Self.initialWindowRect()
        }

        let window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = session.bookName
        window.subtitle = session.windowSubtitle
        window.minSize = NSSize(width: 780, height: 500)
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .line
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentViewController = outerSplitController
        if session.restoredWindowFrame != nil {
            window.setFrame(initialRect, display: false)
        }

        super.init(window: window)

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar

        outerSplitController.onCollapseStateChange = { [weak self] isCollapsed in
            guard let self, !self.isSyncingSidebar else { return }
            let visible = !isCollapsed
            if self.session.sidebarVisible != visible {
                self.session.sidebarVisible = visible
                self.syncWindowChrome()
            }
        }
        outerSplitController.onSidebarWidthChange = { [weak self] width in
            guard let self, self.didApplyInitialSplitLayout else { return }
            self.session.updateWindowGeometry(frame: nil, sidebarWidth: width, editorSplitRatio: nil)
        }

        detailController.onPreviewCollapseStateChange = { [weak self] isCollapsed in
            let visible = !isCollapsed
            guard let self else { return }
            if self.session.previewVisible != visible {
                self.session.previewVisible = visible
                self.syncWindowChrome()
            }
        }
        detailController.onEditorSplitRatioChange = { [weak self] ratio in
            guard let self, self.didApplyInitialSplitLayout else { return }
            self.session.updateWindowGeometry(frame: nil, sidebarWidth: nil, editorSplitRatio: ratio)
        }

        window.delegate = self
        session.onStateChange = { [weak self] in
            self?.syncWindowChrome()
        }
        startObservationTracking()
        syncSplitLayout(animated: false)
        syncWindowChrome()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        if !didApplyInitialSplitLayout {
            syncSplitLayout(animated: false)
            let sidebarWidth = CGFloat(min(max(session.restoredSidebarWidth ?? 225, 180), 340))
            if session.sidebarVisible {
                outerSplitController.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
            }
            window?.layoutIfNeeded()
            let detailWidth = detailController.innerSplitController.splitView.bounds.width
            if session.previewVisible, detailWidth > 540 {
                let ratio = session.restoredEditorSplitRatio ?? 0.56
                detailController.innerSplitController.splitView.setPosition((detailWidth * ratio).rounded(), ofDividerAt: 0)
            }
            didApplyInitialSplitLayout = true
            if let frame = window?.frame {
                session.updateWindowGeometry(
                    frame: frame,
                    sidebarWidth: session.sidebarVisible ? Double(sidebarWidth) : session.restoredSidebarWidth,
                    editorSplitRatio: session.restoredEditorSplitRatio
                )
            }
        } else {
            syncSplitLayout(animated: false)
        }
        syncWindowChrome()
        store?.syncCommandStateIfKey(self)
    }

    func navigate(to target: EditorOpenTarget) {
        session.open(target: target)
        showWindow(nil)
    }

    func requestCloseForBatchOperation() async -> Bool {
        await runCloseFlow(bringToFrontOnPrompt: true)
    }

    func forceCloseAndDiscardAsync(deletePersistedState: Bool = false) async {
        if deletePersistedState {
            session.suppressUIStatePersistenceForDeletion()
        }
        if let existing = activeCloseTask {
            _ = await existing.value
        }
        guard closeState != .closing else { return }
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return true }
            await self.finishClose(discardDraft: true, skipUIStatePersist: deletePersistedState)
            return true
        }
        activeCloseTask = task
        _ = await task.value
        if activeCloseTask == task {
            activeCloseTask = nil
        }
    }

    private func runCloseFlow(bringToFrontOnPrompt: Bool) async -> Bool {
        if let existing = activeCloseTask {
            return await existing.value
        }
        if closeState == .closing {
            return true
        }

        closeState = .confirming
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return true }
            return await self.executeCloseFlow(bringToFrontOnPrompt: bringToFrontOnPrompt)
        }
        activeCloseTask = task
        let result = await task.value
        if activeCloseTask == task {
            activeCloseTask = nil
        }
        return result
    }

    private func executeCloseFlow(bringToFrontOnPrompt: Bool) async -> Bool {
        for _ in 0..<2 {
            await session.refreshDirtyStateFromBridge()

            if session.hasInFlightOperations {
                await session.cancelInFlightOperations()
            }

            if !session.isDirty {
                let lockOutcome = await session.acquireLockForClose()
                if lockOutcome == .lockedClean {
                    await finishClose(discardDraft: false)
                    return true
                }
            }

            guard let window else {
                await finishClose(discardDraft: false)
                return true
            }

            if bringToFrontOnPrompt {
                window.makeKeyAndOrderFront(nil)
            }
            let decision = await EditorClosePrompt.confirmUnsavedChanges(bookName: session.bookName, on: window)
            switch decision {
            case .save:
                let saved = await session.save()
                guard saved else {
                    closeState = .open
                    return false
                }
                let lockOutcome = await session.acquireLockForClose()
                if lockOutcome == .lockedClean {
                    await finishClose(discardDraft: false)
                    return true
                }

            case .discard:
                await finishClose(discardDraft: true)
                return true

            case .cancel:
                await session.releaseCloseLock()
                closeState = .open
                return false
            }
        }

        await session.releaseCloseLock()
        closeState = .open
        return false
    }

    private func finishClose(discardDraft: Bool, skipUIStatePersist: Bool = false) async {
        closeState = .closing
        if !skipUIStatePersist, !session.suppressUIStatePersistence, let window, !window.styleMask.contains(.fullScreen) {
            session.updateWindowGeometry(frame: window.frame, sidebarWidth: nil, editorSplitRatio: nil)
        }
        await session.prepareForClose(discardDraft: discardDraft, skipUIStatePersist: skipUIStatePersist)
        window?.isDocumentEdited = false
        allowWindowClose = true
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowWindowClose {
            return true
        }
        guard activeCloseTask == nil, closeState == .open else {
            return false
        }
        Task { [weak self] in
            _ = await self?.runCloseFlow(bringToFrontOnPrompt: false)
        }
        return false
    }

    func windowDidMove(_ notification: Notification) {
        guard didApplyInitialSplitLayout, let window, !window.styleMask.contains(.fullScreen) else { return }
        session.updateWindowGeometry(frame: window.frame, sidebarWidth: nil, editorSplitRatio: nil)
    }

    func windowDidResize(_ notification: Notification) {
        guard didApplyInitialSplitLayout, let window, !window.styleMask.contains(.fullScreen) else { return }
        session.updateWindowGeometry(frame: window.frame, sidebarWidth: nil, editorSplitRatio: nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        store?.handleKeyWindowChange(controller: self)
    }

    func windowDidResignKey(_ notification: Notification) {
        store?.handleWindowResignKey(controller: self)
    }

    func windowWillClose(_ notification: Notification) {
        isTrackingObservations = false
        if let window, !window.styleMask.contains(.fullScreen) {
            session.updateWindowGeometry(frame: window.frame, sidebarWidth: nil, editorSplitRatio: nil)
        }
        session.persistUIStateFromCacheIfNeeded()
        session.onStateChange = nil
        session.cleanup()
        store?.handleWindowWillClose(controller: self)
    }

    private func startObservationTracking() {
        isTrackingObservations = true
        observeSessionChanges()
    }

    private func observeSessionChanges() {
        guard isTrackingObservations else { return }
        withObservationTracking {
            _ = session.isDirty
            _ = session.isSaving
            _ = session.isSavingCopy
            _ = session.canSave
            _ = session.canSaveCopy
            _ = session.canUndo
            _ = session.canRedo
            _ = session.activeEntryID
            _ = session.sidebarVisible
            _ = session.previewVisible
            _ = session.diagnosticsVisible
            _ = session.errorCount
            _ = session.warningCount
            _ = session.pendingRecoveryDraft
            _ = session.isBaseMismatchRecoveryMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isTrackingObservations else { return }
                self.syncSplitLayout(animated: true)
                self.syncWindowChrome()
                self.observeSessionChanges()
            }
        }
    }

    private func syncSplitLayout(animated: Bool) {
        detailController.setBannerVisible(session.showsTopBanner)
        detailController.setPreviewVisible(session.previewVisible, animated: animated)

        let shouldCollapseSidebar = !session.sidebarVisible
        if sidebarItem.isCollapsed != shouldCollapseSidebar {
            isSyncingSidebar = true
            if animated {
                sidebarItem.animator().isCollapsed = shouldCollapseSidebar
            } else {
                sidebarItem.isCollapsed = shouldCollapseSidebar
            }
            isSyncingSidebar = false
        }
    }

    private func syncWindowChrome() {
        guard let window else { return }
        window.isDocumentEdited = session.isDirty
        window.title = session.bookName
        window.subtitle = session.windowSubtitle
        updateToolbarItems()
        store?.syncCommandStateIfKey(self)
    }

    private func updateToolbarItems() {
        if let previewToolbarItem {
            previewToolbarItem.toolTip = session.previewVisible ? "隐藏实时预览（⌥⌘P）" : "显示实时预览（⌥⌘P）"
            if let button = previewToolbarItem.view as? NSButton {
                button.state = session.previewVisible ? .on : .off
            }
        }
        if let saveCopyToolbarItem {
            saveCopyToolbarItem.isEnabled = session.canSaveCopy
        }
        if let saveToolbarItem {
            let symbol = session.isDirty ? "square.and.arrow.down.fill" : "square.and.arrow.down"
            saveToolbarItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "保存")
            saveToolbarItem.isEnabled = session.canSave
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar,
            .sidebarTrackingSeparator,
            .flexibleSpace,
            .editorTogglePreview,
            .editorSaveCopy,
            .editorSave,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case .editorTogglePreview:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "预览"
            item.toolTip = "隐藏实时预览（⌥⌘P）"
            let button = NSButton(
                image: NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "预览")!,
                target: self,
                action: #selector(editorTogglePreview(_:))
            )
            button.bezelStyle = .texturedRounded
            button.setButtonType(.pushOnPushOff)
            button.state = session.previewVisible ? .on : .off
            item.view = button
            previewToolbarItem = item
            return item

        case .editorSaveCopy:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "保存副本"
            item.toolTip = "导出 EPUB 或另存为新书（⇧⌘S）"
            item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "保存副本")
            item.target = self
            item.action = #selector(editorSaveCopy(_:))
            item.isBordered = true
            saveCopyToolbarItem = item
            return item

        case .editorSave:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "保存"
            item.toolTip = "保存到当前书籍（⌘S）"
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "保存")
            item.target = self
            item.action = #selector(editorSave(_:))
            item.isBordered = true
            saveToolbarItem = item
            return item

        default:
            return nil
        }
    }

    func populateCommandState(_ state: EditorCommandState) {
        let unlocked = session.pendingRecoveryDraft == nil
        state.hasActiveEditor = true
        state.canSave = session.canSave
        state.isSaving = session.isSaving || session.isSavingCopy
        state.canSaveCopy = session.canSaveCopy
        state.canUndo = unlocked && session.canUndo
        state.canRedo = unlocked && session.canRedo
        state.canFind = unlocked && session.activeEntry?.kind.isTextEditable == true
        state.canCloseTab = unlocked && session.activeEntryID != nil
        state.hasActiveDocument = session.activeEntry != nil
        state.sidebarVisible = session.sidebarVisible
        state.previewVisible = session.previewVisible
        state.diagnosticsVisible = session.diagnosticsVisible
        state.hasDiagnostics = !session.diagnostics.isEmpty
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let unlocked = session.pendingRecoveryDraft == nil
        switch menuItem.action {
        case #selector(editorSave(_:)):
            return session.canSave
        case #selector(editorSaveCopy(_:)):
            return session.canSaveCopy
        case #selector(editorCloseTab(_:)):
            return unlocked && session.activeEntryID != nil
        case #selector(editorFind(_:)), #selector(editorFindNext(_:)), #selector(editorFindPrevious(_:)), #selector(editorReplace(_:)):
            return unlocked && session.activeEntry?.kind.isTextEditable == true
        case #selector(editorNextDiagnostic(_:)), #selector(editorPreviousDiagnostic(_:)):
            return !session.diagnostics.isEmpty
        case #selector(editorToggleSidebar(_:)),
             #selector(editorTogglePreview(_:)),
             #selector(editorToggleDiagnostics(_:)),
             #selector(editorValidatePackage(_:)),
             #selector(editorZoomIn(_:)),
             #selector(editorZoomOut(_:)),
             #selector(editorResetZoom(_:)):
            return true
        default:
            return true
        }
    }

    @objc func editorSave(_ sender: Any?) {
        Task { _ = await session.save() }
    }

    @objc func editorSaveCopy(_ sender: Any?) {
        session.beginSaveCopy()
    }

    @objc func editorCloseTab(_ sender: Any?) {
        session.closeActiveTab()
    }

    @objc func editorFind(_ sender: Any?) {
        session.executeEditorCommand("find")
    }

    @objc func editorFindNext(_ sender: Any?) {
        session.executeEditorCommand("findNext")
    }

    @objc func editorFindPrevious(_ sender: Any?) {
        session.executeEditorCommand("findPrev")
    }

    @objc func editorReplace(_ sender: Any?) {
        session.executeEditorCommand("replace")
    }

    @objc func editorToggleSidebar(_ sender: Any?) {
        session.sidebarVisible.toggle()
        syncSplitLayout(animated: true)
        syncWindowChrome()
    }

    @objc func editorTogglePreview(_ sender: Any?) {
        session.previewVisible.toggle()
        syncSplitLayout(animated: true)
        syncWindowChrome()
    }

    @objc func editorToggleDiagnostics(_ sender: Any?) {
        session.diagnosticsVisible.toggle()
        syncWindowChrome()
    }

    @objc func editorValidatePackage(_ sender: Any?) {
        session.revalidateNow()
        session.diagnosticsVisible = true
        syncWindowChrome()
    }

    @objc func editorZoomIn(_ sender: Any?) {
        session.adjustFontSize(delta: 1)
    }

    @objc func editorZoomOut(_ sender: Any?) {
        session.adjustFontSize(delta: -1)
    }

    @objc func editorResetZoom(_ sender: Any?) {
        session.resetFontSize()
    }

    @objc func editorNextDiagnostic(_ sender: Any?) {
        session.jumpToNextDiagnostic()
    }

    @objc func editorPreviousDiagnostic(_ sender: Any?) {
        session.jumpToPreviousDiagnostic()
    }

    private static func initialWindowRect() -> NSRect {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(max(visible.width * 0.78, 960), 1440)
        let height = min(max(visible.height * 0.80, 620), 960)
        let x = visible.midX - width / 2
        let y = visible.midY - height / 2
        return NSRect(x: x, y: y, width: width, height: height)
    }
}
