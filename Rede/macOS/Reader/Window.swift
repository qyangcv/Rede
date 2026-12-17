import AppKit
import SwiftData
import SwiftUI

struct ReaderWindow: View {
    let windowID: UUID
    @Environment(ReaderWindowStore.self) private var readers
    @Environment(\.appearsActive) private var appearsActive
    @State private var isFullScreen = false
    @State private var screenWidth: CGFloat = 0

    var body: some View {
        ZStack {
            if let session = readers.session(for: windowID),
               let reader = session.reader,
               let turner = session.turner {
                ReaderWindowContent(reader: reader, turner: turner, screenWidth: screenWidth)
                    .environment(session)
                    .id(ObjectIdentifier(reader))
            } else {
                ContentUnavailableView("No book opened", systemImage: "book")
                    .navigationTitle("阅读")
            }
        }
        .toolbarBackgroundVisibility(isFullScreen ? .automatic : .hidden, for: .windowToolbar)
        .background(FullScreenToolbarBehavior(isFullScreen: $isFullScreen, screenWidth: $screenWidth))
        .onDisappear { readers.close(windowID: windowID) }
        .onChange(of: appearsActive, initial: true) { _, active in
            readers.setForeground(active, for: windowID)
        }
    }
}

private struct ReaderWindowContent: View {
    private enum Drawer { case toc, search, annotations, style }

    let reader: Reader
    let turner: any PageTurner
    let screenWidth: CGFloat
    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var settings = Settings.shared
    @State private var editingNote: EditingNote?
    #if DEBUG
    @State private var showPaletteTuner = false
    #endif
    @State private var hoveredMarginNoteID: String?
    @State private var hoveredEdge: PageDirection?
    @State private var hoveredTurnButton: PageDirection?
    @State private var marginNoteRects: [CGRect] = []
    @State private var surfaceSize: CGSize = .zero
    @State private var drawer: Drawer?
    @State private var showAIPanel: Bool
    @State private var outgoingPage: NSImage?
    @State private var resizingAI = false
    @State private var aiPanelWidth: CGFloat
    @State private var containerWidth: CGFloat = 0
    @State private var search = ReaderSearch()
    @State private var ai = AISession()
    @State private var annotationKind = Annotation.Kind.bookmark

    init(reader: Reader, turner: any PageTurner, screenWidth: CGFloat) {
        self.reader = reader
        self.turner = turner
        self.screenWidth = screenWidth
        let initialOpen = Settings.shared.aiEnabled && Settings.shared.aiPanelOpen
        _showAIPanel = State(initialValue: initialOpen)
        _aiPanelWidth = State(initialValue: CGFloat(Settings.shared.aiPanelWidth))
    }

    private var effectiveAIPanelMaxWidth: CGFloat {
        let halfScreen = screenWidth > 0 ? screenWidth * 0.5 : (NSScreen.main?.frame.width ?? 1440) * 0.5
        guard containerWidth > 0 else { return max(300, halfScreen) }
        return max(300, min(halfScreen, containerWidth - 320))
    }

    private var effectiveAIPanelWidth: CGFloat {
        min(max(aiPanelWidth, 300), effectiveAIPanelMaxWidth)
    }

    private var panelInset: CGFloat {
        showAIPanel ? effectiveAIPanelWidth + 2 : 0
    }

    private var panelVisible: Bool {
        outgoingPage == nil ? showAIPanel : !showAIPanel
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    var body: some View {
        readerPane
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, panelInset)
            .overlay(alignment: .trailing) { aiPanelOverlay }
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                containerWidth = $0
                outgoingPage = nil
            }
            .onChange(of: session.pageViewport?.width) { _, width in
                guard outgoingPage != nil, let width,
                      abs(CGFloat(width) - reader.webView.bounds.width) < 1 else { return }
                outgoingPage = nil
            }
            .toolbar { readerToolbar }
            .onAppear(perform: attachReaderCallbacks)
            .modifier(NoteObservers(
                editingNote: $editingNote,
                hoveredMarginNoteID: $hoveredMarginNoteID,
                marginNoteRects: $marginNoteRects,
                marginUnavailable: marginLayout == nil,
                blockedByOverlay: drawer != nil || session.publicationNote != nil,
                drawerOpen: drawer != nil,
                aiOpen: showAIPanel,
                position: session.position,
                onActiveHighlightChange: { reader.setActiveHighlight($0) },
                onCommit: commitEditingNote,
                onRefocus: { reader.focus() }
            ))
            #if DEBUG
            .onChange(of: showPaletteTuner) { _, shown in
                if !shown { reader.focus() }
            }
            #endif
            .onChange(of: session.chineseConversion) { _, conversion in
                reader.clearSearchHit()
                search.setConversion(conversion, reader: reader)
            }
            .onChange(of: settings.aiEnabled) { _, enabled in
                if !enabled {
                    ai.cancelAll()
                    if showAIPanel {
                        closeAI(persist: false)
                    }
                }
            }
            .onChange(of: showAIPanel) { _, presented in
                if !presented {
                    reader.focus()
                }
            }
            .navigationTitle(title ?? session.book.map { session.displayText($0.name) } ?? "阅读")
            .toolbar(removing: settings.readerTitle == .hidden ? .title : nil)
            .onDisappear(perform: detachReaderCallbacks)
            .focusedSceneValue(\.readerMenuContext, menuContext)
    }

    private var aiPanelOverlay: some View {
        ZStack {
            if panelVisible {
                aiPanel.transition(.move(edge: .trailing))
            }
        }
        .frame(width: effectiveAIPanelWidth + 2)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(showAIPanel && panelVisible)
        .animation(panelAnimation, value: panelVisible)
    }

    private var aiPanel: some View {
        HStack(spacing: 0) {
            SplitDivider(width: $aiPanelWidth, isDragging: $resizingAI,
                         minWidth: 300, maxWidth: effectiveAIPanelMaxWidth) { committed in
                settings.aiPanelWidth = Double(committed)
            }
            .zIndex(2)

            AIPanel(ai: ai, onSend: { text in
                guard let snapshot = session.aiBookSnapshot() else { return }
                ai.send(text, snapshot: snapshot)
            }, onJumpToQuote: { quote in
                session.jump(to: quote)
            })
            .frame(width: effectiveAIPanelWidth)
            .frame(maxHeight: .infinity)
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea(edges: .top)
            }
            .zIndex(1)
        }
    }

    private var readerPane: some View {
        readerSurface
            .ignoresSafeArea(edges: .top)
            .overlay {
                if let layout = marginLayout {
                    MarginNotesOverlay(
                        layout: layout,
                        items: marginNotes,
                        editingID: editingNote?.id,
                        editingDraft: editingDraftBinding,
                        hoveredID: $hoveredMarginNoteID,
                        onStartEditing: startEditingMarginNote,
                        onChangeColor: { id, color in
                            guard let annotation = session.annotation(id: id) else { return }
                            session.setColor(color, of: annotation)
                        },
                        onDelete: { id in
                            if editingNote?.id == id { editingNote = nil }
                            session.deleteAnnotation(id: id)
                        },
                        onCommit: commitEditingNote,
                        onOccupiedRectsChange: { rects in
                            if marginNoteRects != rects {
                                marginNoteRects = rects
                            }
                        }
                    )
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: marginLayout != nil)
            .overlay {
                if marginLayout == nil, drawer == nil,
                   let editing = editingNote,
                   let annotation = session.annotation(id: editing.id) {
                    NoteEditorOverlay(
                        anchor: liveAnchorRect(for: editing),
                        draft: editingDraftBinding,
                        color: annotation.highlightColor,
                        hasSavedNote: !annotation.note.isEmpty,
                        onChangeColor: { session.setColor($0, of: annotation) },
                        onDelete: {
                            editingNote = nil
                            session.deleteAnnotation(id: annotation.id)
                        },
                        onCommit: commitEditingNote
                    )
                    .id(editing.id)
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: editingNote?.id)
            .overlay {
                if let note = session.publicationNote {
                    PublicationNoteOverlay(note: note)
                        .id(note.id)
                        .ignoresSafeArea(edges: .top)
                }
            }
            .onExitCommand(perform: exitCommandAction)
            .overlay {
                navigationDrawer
                    .animation(.snappy(duration: 0.22), value: drawer)
            }
            #if DEBUG
            .overlay(alignment: .topTrailing) {
                if showPaletteTuner {
                    PaletteTunerPanel { showPaletteTuner = false }
                        .padding(.top, 12)
                        .padding(.trailing, 16)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: showPaletteTuner)
            #endif
    }

    private var pageTransitionOverlay: some View {
        ZStack(alignment: .leading) {
            if let outgoingPage {
                Image(nsImage: outgoingPage)
                    .fixedSize()
                    .frame(width: containerWidth, alignment: .leading)
                    .background(settings.readerStyle.background.swatch(for: colorScheme))
                    .compositingGroup()
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.14).delay(0.05), value: outgoingPage != nil)
    }

    private var readerSurface: some View {
        ReaderView(reader: reader, pages: turner.pages)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { surfaceSize = $0 }
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea()
            }
            .background {
                if let pages = turner.pages {
                    PageRendererHost(pages: pages, resizing: resizingAI, viewportWidth: session.pageViewport?.width)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .id(ObjectIdentifier(pages))
                }
            }
            .overlay {
                turner.layer
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .leading) { pageTransitionOverlay }
            .overlay(alignment: .bottom) {
                if let page = session.page {
                    ReaderProgressBar(
                        page: page,
                        position: session.position,
                        progressRevision: session.progressRevision,
                        chapterLengths: session.book?.chapterLengths ?? [],
                        spine: reader.book.model.spine,
                        toc: session.toc,
                        bookmarks: session.bookmarks,
                        conversion: session.chineseConversion,
                        loadEpubData: { try? session.book?.epubData() },
                        activeChapterTitle: { offset in
                            reader.tocItem(at: offset)?.entry.title
                        },
                        onJump: { target in
                            session.jump(to: target)
                        }
                    )
                }
            }
            .overlay(alignment: .bottomLeading) {
                if session.history.canGoBack || session.history.canGoForward {
                    HStack(spacing: 4) {
                        HistoryButton(
                            title: "后退",
                            systemImage: "arrow.uturn.backward",
                            enabled: session.history.canGoBack,
                            help: historyHelp("后退", entry: session.history.lastBack, shortcut: "⌘["),
                            action: session.goBack
                        )
                        HistoryButton(
                            title: "前进",
                            systemImage: "arrow.uturn.forward",
                            enabled: session.history.canGoForward,
                            help: historyHelp("前进", entry: session.history.lastForward, shortcut: "⌘]"),
                            action: session.goForward
                        )
                    }
                    .padding(.leading, CGFloat(ReaderLayout.gutter))
                    .padding(.bottom, ReaderLayout.pageNumberBottom - 4)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: session.history.canGoBack || session.history.canGoForward)
            .overlay(alignment: .bottomTrailing) {
                if settings.aiEnabled {
                    AIToggleButton(isActive: showAIPanel, action: toggleAI)
                        .padding(.trailing, 8)
                        .padding(.bottom, ReaderLayout.pageNumberBottom - 6)
                        .offset(x: panelInset - (panelVisible ? effectiveAIPanelWidth + 2 : 0))
                        .animation(panelAnimation, value: panelVisible)
                }
            }
            .overlay {
                EdgeHoverTracker(
                    leadingWidth: turnTriggerWidth(.prev),
                    trailingWidth: turnTriggerWidth(.next)
                ) { edge in
                    if hoveredEdge != edge {
                        hoveredEdge = edge
                    }
                }
                .ignoresSafeArea(edges: .top)
            }
            .overlay(alignment: .leading) {
                if showTurnButton(.prev) {
                    PageTurnButton(direction: .prev) {
                        turnFromButton(.prev)
                    } onHoverChange: { hovering in
                        if hovering {
                            hoveredTurnButton = .prev
                        } else if hoveredTurnButton == .prev {
                            hoveredTurnButton = nil
                        }
                    }
                    .padding(.leading, turnButtonInset(.prev))
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .trailing) {
                if showTurnButton(.next) {
                    PageTurnButton(direction: .next) {
                        turnFromButton(.next)
                    } onHoverChange: { hovering in
                        if hovering {
                            hoveredTurnButton = .next
                        } else if hoveredTurnButton == .next {
                            hoveredTurnButton = nil
                        }
                    }
                    .padding(.trailing, turnButtonInset(.next))
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: showTurnButton(.prev))
            .animation(.easeOut(duration: 0.16), value: showTurnButton(.next))
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents(true)
            }
    }

    @ToolbarContentBuilder
    private var readerToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            drawerButton(.toc, title: "目录", systemImage: "list.bullet")
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .navigation) {
            drawerButton(.search, title: "在本书中搜索", systemImage: "magnifyingglass", help: "在本书中搜索（⌘F）")
        }
        .sharedBackgroundVisibility(.hidden)

        if settings.readerTitle == .hidden {
            ToolbarSpacer(.flexible)
        }

        #if DEBUG
        ToolbarItem(placement: .primaryAction) {
            PaletteTunerButton(isPresented: $showPaletteTuner)
        }
        .sharedBackgroundVisibility(.hidden)
        #endif

        ToolbarItem(placement: .primaryAction) {
            Button(action: toggleBookmark) {
                Label(session.isBookmarked ? "移除书签" : "添加书签",
                      systemImage: session.isBookmarked ? "bookmark.fill" : "bookmark")
            }
            .disabled(!session.canBookmark)
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .primaryAction) {
            drawerButton(.annotations, title: "标注", systemImage: "highlighter")
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .primaryAction) {
            drawerButton(.style, title: "样式", systemImage: "textformat")
                .environment(\.locale, Locale(identifier: "en"))
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func attachReaderCallbacks() {
        reader.onGesture = { gesture in
            if session.publicationNote != nil {
                session.publicationNote = nil
                guard case .turn = gesture else { return }
            }
            switch gesture {
            case .turn(let direction):
                turn(direction)
            case .highlight(let hit):
                openNoteEditor(id: hit.id, rect: hit.rect.cgRect)
            case .tap:
                if editingNote != nil {
                    commitEditingNote()
                }
            }
        }
        reader.onSelectionChange = { selecting in
            if selecting {
                commitEditingNote()
            }
        }
        reader.onAnnotationAction = { action in
            session.perform(action, editNote: openNoteEditor)
        }
        reader.onCopyHighlight = { id in
            guard let text = session.annotation(id: id)?.text else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.displayText(text), forType: .string)
        }
        reader.onAskAISelection = {
            Task {
                guard let quote = await session.quoteFromSelection() else { return }
                showAI(quote: quote)
            }
        }
        reader.onAskAIHighlight = { id in
            guard let quote = session.quoteFromHighlight(id: id) else { return }
            showAI(quote: quote)
        }
        if showAIPanel {
            bindAIIfNeeded()
        }
    }

    private func detachReaderCallbacks() {
        commitEditingNote()
        search.cancel()
        ai.cancelAll()
        reader.setActiveHighlight(nil)
        reader.onGesture = nil
        reader.onSelectionChange = nil
        reader.onAnnotationAction = nil
        reader.onCopyHighlight = nil
        reader.onAskAISelection = nil
        reader.onAskAIHighlight = nil
        turner.detach()
    }

    private var canTurnBack: Bool {
        guard let position = reader.position, let page = session.page else { return false }
        return position.chapter > 0 || page.page > 0
    }

    private var canTurnForward: Bool {
        guard let position = reader.position, let page = session.page else { return false }
        return position.chapter + 1 < reader.book.model.spine.count || page.page + 1 < page.pageCount
    }

    private func blankMarginWidth(_ direction: PageDirection) -> CGFloat {
        guard let viewport = session.pageViewport else { return 0 }
        return direction == .prev
            ? CGFloat(viewport.contentLeft)
            : CGFloat(viewport.width - viewport.contentRight)
    }

    private func turnButtonInset(_ direction: PageDirection) -> CGFloat {
        let margin = blankMarginWidth(direction)
        guard margin > 0 else { return 14 }
        return max(margin / 2 - PageTurnButton.hitWidth / 2, 4)
    }

    private func turnTriggerWidth(_ direction: PageDirection) -> CGFloat {
        guard let viewport = session.pageViewport else { return 72 }
        let margin: CGFloat = direction == .prev
            ? CGFloat(viewport.contentLeft)
            : CGFloat(viewport.width - viewport.contentRight)
        return max(margin, 64)
    }

    private func isTurnButtonBlockedByMarginNotes(_ direction: PageDirection) -> Bool {
        guard !marginNoteRects.isEmpty, surfaceSize.width > 0, surfaceSize.height > 0 else { return false }
        let inset = turnButtonInset(direction)
        let x: CGFloat = direction == .prev
            ? inset
            : surfaceSize.width - inset - PageTurnButton.hitWidth
        let y = (surfaceSize.height - PageTurnButton.hitHeight) / 2
        let buttonRect = CGRect(x: x, y: y, width: PageTurnButton.hitWidth, height: PageTurnButton.hitHeight)
            .insetBy(dx: -8, dy: -8)
        return marginNoteRects.contains { $0.intersects(buttonRect) }
    }

    private func showTurnButton(_ direction: PageDirection) -> Bool {
        guard drawer == nil,
              editingNote == nil,
              session.publicationNote == nil,
              hoveredMarginNoteID == nil,
              !reader.selecting,
              (turner as? SwipePageTurner)?.slide == nil,
              !isTurnButtonBlockedByMarginNotes(direction) else { return false }
        let canTurn = direction == .prev ? canTurnBack : canTurnForward
        return canTurn && (hoveredEdge == direction || hoveredTurnButton == direction)
    }

    private func turnFromButton(_ direction: PageDirection) {
        turn(direction)
        reader.focus()
    }

    private var menuContext: ReaderMenuContext {
        return ReaderMenuContext(
            canTurnBack: canTurnBack,
            canTurnForward: canTurnForward,
            canGoBack: session.history.canGoBack,
            canGoForward: session.history.canGoForward,
            hasTOC: !reader.toc.isEmpty,
            tocPresented: drawer == .toc,
            aiPresented: showAIPanel,
            canBookmark: session.canBookmark,
            isBookmarked: session.isBookmarked,
            turn: turn,
            goBack: session.goBack,
            goForward: session.goForward,
            toggleTOC: { toggleDrawer(.toc) },
            toggleAI: toggleAI,
            showSearch: showSearch,
            hasSearchHits: !search.hits.isEmpty,
            stepSearch: { step in
                if let row = search.adjacent(step) { chooseHit(row) }
            },
            toggleBookmark: toggleBookmark,
            showAnnotations: showAnnotations,
            showStyle: { drawer = .style }
        )
    }

    private func showAnnotations(_ kind: Annotation.Kind) {
        annotationKind = kind
        drawer = .annotations
    }

    private var marginLayout: MarginNotesLayout? {
        guard settings.showMarginNotes,
              drawer == nil,
              (turner as? SwipePageTurner)?.slide == nil,
              let viewport = session.pageViewport else { return nil }
        return MarginNotesLayout(viewport: viewport)
    }

    private var exitCommandAction: (() -> Void)? {
        if editingNote != nil {
            return commitEditingNote
        }
        if session.publicationNote != nil {
            return { session.publicationNote = nil }
        }
        return nil
    }

    private var editingDraftBinding: Binding<String> {
        Binding(
            get: { editingNote?.draft ?? "" },
            set: { editingNote?.draft = $0 }
        )
    }

    private func openNoteEditor(id: String, rect: CGRect) {
        if editingNote?.id == id {
            editingNote?.anchor = rect
            return
        }
        commitEditingNote()
        guard let annotation = session.annotation(id: id) else { return }
        editingNote = EditingNote(id: id, anchor: rect, draft: annotation.note)
    }

    private func startEditingMarginNote(id: String) {
        let rect = liveAnchorRect(id: id) ?? .zero
        openNoteEditor(id: id, rect: rect)
    }

    private func commitEditingNote() {
        guard let editing = editingNote else { return }
        editingNote = nil
        if let annotation = session.annotation(id: editing.id) {
            session.setNote(editing.draft, of: annotation)
        }
    }

    private func liveAnchorRect(id: String) -> CGRect? {
        guard let anchor = session.pageHighlights.first(where: { $0.id == id }),
              let viewport = session.pageViewport else { return nil }
        let contentWidth = viewport.contentRight - viewport.contentLeft
        let width = contentWidth * anchor.widthRatio
        let midX = viewport.contentLeft + contentWidth * anchor.midX
        return CGRect(x: midX - width / 2, y: anchor.top, width: width, height: anchor.bottom - anchor.top)
    }

    private func liveAnchorRect(for editing: EditingNote) -> CGRect {
        liveAnchorRect(id: editing.id) ?? editing.anchor
    }

    private var marginNotes: [MarginNoteItem] {
        var items: [MarginNoteItem] = []
        var seen: Set<String> = []
        for anchor in session.pageHighlights {
            guard let annotation = session.annotation(id: anchor.id),
                  !annotation.note.isEmpty || editingNote?.id == anchor.id else { continue }
            seen.insert(anchor.id)
            items.append(MarginNoteItem(id: anchor.id, note: annotation.note,
                                        color: annotation.highlightColor,
                                        anchorMidY: CGFloat((anchor.top + anchor.bottom) / 2),
                                        midX: anchor.midX, widthRatio: anchor.widthRatio))
        }
        if let editing = editingNote, !seen.contains(editing.id),
           let annotation = session.annotation(id: editing.id) {
            let contentWidth = (session.pageViewport?.contentRight ?? 0) - (session.pageViewport?.contentLeft ?? 0)
            let midX = contentWidth > 0
                ? (Double(editing.anchor.midX) - (session.pageViewport?.contentLeft ?? 0)) / contentWidth
                : 0.5
            let widthRatio = contentWidth > 0 ? Double(editing.anchor.width) / contentWidth : 1
            items.append(MarginNoteItem(id: editing.id, note: annotation.note,
                                        color: annotation.highlightColor,
                                        anchorMidY: editing.anchor.midY,
                                        midX: midX, widthRatio: widthRatio))
        }
        return items.sorted { $0.anchorMidY < $1.anchorMidY }
    }

    private func turn(_ direction: PageDirection) {
        session.turner?.turn(direction)
    }

    private func toggleBookmark() {
        session.toggleBookmark()
        reader.focus()
    }

    private var title: String? {
        let bookName = session.book.map { session.displayText($0.name) }
        switch settings.readerTitle {
        case .hidden: return nil
        case .book: return bookName
        case .chapter: return session.chapter?.path.map(\.title).joined(separator: " › ") ?? bookName
        }
    }

    private func drawerButton(_ target: Drawer, title: LocalizedStringKey, systemImage: String,
                              help: LocalizedStringKey? = nil) -> some View {
        let isPresented = Binding(
            get: { drawer == target },
            set: { presented in
                if !presented {
                    closeDrawer()
                } else if target == .search {
                    showSearch()
                } else {
                    drawer = target
                }
            }
        )
        return Toggle(title, systemImage: systemImage, isOn: isPresented)
            .toggleStyle(.button)
            .help(help ?? title)
    }

    private func toggleDrawer(_ target: Drawer) {
        if drawer == target { closeDrawer() } else { drawer = target }
    }

    private func showSearch() {
        guard let book = session.book else { return }
        drawer = .search
        search.focusRequest += 1
        search.prepare(book: book, reader: reader, conversion: session.chineseConversion)
    }

    private func toggleAI() {
        if showAIPanel {
            closeAI()
        } else {
            showAI(quote: nil)
        }
    }

    private func bindAIIfNeeded() {
        guard let book = session.book else { return }
        let context = book.modelContext ?? ModelContainer.library.mainContext
        ai.bind(book: book, context: context)
    }

    private func showAI(quote: AIQuoteAnchor?) {
        guard session.book != nil else { return }
        bindAIIfNeeded()
        if let quote {
            ai.attachQuote(quote)
        }
        settings.aiPanelOpen = true
        setAIPanelPresented(true)
    }

    private func closeAI(persist: Bool = true) {
        if persist {
            settings.aiPanelOpen = false
        }
        resizingAI = false
        setAIPanelPresented(false)
    }

    private func setAIPanelPresented(_ presented: Bool) {
        guard showAIPanel != presented else { return }
        if !reduceMotion, outgoingPage == nil, let page = turner.pages?.anchor,
           page.position == reader.position, page.image.size == reader.webView.bounds.size {
            outgoingPage = page.image
        } else {
            outgoingPage = nil
        }
        showAIPanel = presented
    }

    private func closeDrawer() {
        drawer = nil
        reader.focus()
    }

    private func chooseHit(_ row: Int) {
        guard let index = search.index, search.hits.indices.contains(row) else { return }
        search.select(row)
        let hit = search.hits[row]
        let range = index.range(of: hit, length: search.length)
        drawer = nil
        session.jump(toSearchHit: hit.chapter, start: range.lowerBound, end: range.upperBound)
    }

    private func historyHelp(_ action: String, entry: JumpEntry?, shortcut: String) -> String {
        if let title = entry?.chapterTitle, !title.isEmpty {
            return "\(action)至「\(session.displayText(title))」（\(shortcut)）"
        }
        return "\(action)（\(shortcut)）"
    }

    private var navigationDrawer: some View {
        ZStack {
            if drawer != nil {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture(perform: closeDrawer)
                    .transition(.opacity)
            }

            if let drawer {
                let isTrailing = drawer == .annotations || drawer == .style
                let width: CGFloat = 300
                Group {
                    switch drawer {
                    case .toc:
                        TOCList(items: session.toc, current: session.chapter?.id) { entry in
                            closeDrawer()
                            session.jump(to: entry)
                        }
                    case .search:
                        ReaderSearchView(search: search, reader: reader, onChoose: chooseHit, onClose: closeDrawer)
                            .transaction { $0.animation = nil }
                    case .annotations:
                        AnnotationPanel(toc: session.toc, bookmarks: session.bookmarks, highlights: session.highlights,
                                        kind: $annotationKind, progress: session.progress(of:),
                                        displayText: session.displayText) { annotation in
                            closeDrawer()
                            session.jump(to: annotation)
                        } onChangeColor: { annotation, color in
                            session.setColor(color, of: annotation)
                        } onDelete: { annotation in
                            session.deleteAnnotation(id: annotation.id)
                        }
                    case .style:
                        StylePanel(style: $settings.readerStyle, appearance: $settings.appearance,
                                   pageLayout: $settings.readerPageLayout, pageMargin: $settings.readerPageMargin,
                                   convertToSimplified: session.showsChineseConversion ? Binding(
                                       get: { session.chineseConversion == .toSimplified },
                                       set: { session.setChineseConversion($0 ? .toSimplified : nil, context: modelContext) }
                                   ) : nil)
                    }
                }
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .background {
                    Rectangle()
                        .fill(.regularMaterial)
                        .ignoresSafeArea(edges: .top)
                        .shadow(color: .black.opacity(0.18), radius: 18, x: isTrailing ? -6 : 6)
                }
                .geometryGroup()
                .frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
                .transition(.offset(x: isTrailing ? width : -width))
                .id(isTrailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FullScreenToolbarBehavior: NSViewRepresentable {
    @Binding var isFullScreen: Bool
    @Binding var screenWidth: CGFloat

    func makeNSView(context: Context) -> ObserverView {
        ObserverView(onFullScreenChange: { fullScreen in
            if isFullScreen != fullScreen {
                isFullScreen = fullScreen
            }
        }, onScreenWidthChange: { width in
            if screenWidth != width {
                screenWidth = width
            }
        })
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        private let onFullScreenChange: (Bool) -> Void
        private let onScreenWidthChange: (CGFloat) -> Void
        private weak var observedWindow: NSWindow?
        private var delegateProxy: FullScreenDelegateProxy?

        init(onFullScreenChange: @escaping (Bool) -> Void, onScreenWidthChange: @escaping (CGFloat) -> Void) {
            self.onFullScreenChange = onFullScreenChange
            self.onScreenWidthChange = onScreenWidthChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        isolated deinit {
            detach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observedWindow else { return }
            detach()
            guard let window else { return }
            observedWindow = window
            installDelegate(on: window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.observedWindow === window else { return }
                self.installDelegate(on: window)
            }
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(handleWillEnterFullScreen),
                                      name: NSWindow.willEnterFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleWillExitFullScreen),
                                      name: NSWindow.willExitFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleDidExitFullScreen),
                                      name: NSWindow.didExitFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleScreenChange),
                                      name: NSWindow.didChangeScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleScreenChange),
                                      name: NSApplication.didChangeScreenParametersNotification, object: nil)
            let fullScreen = window.styleMask.contains(.fullScreen)
            let width = window.screen?.frame.width ?? NSScreen.main?.frame.width ?? 0
            DispatchQueue.main.async { [weak self] in
                self?.onFullScreenChange(fullScreen)
                self?.onScreenWidthChange(width)
            }
        }

        private func installDelegate(on window: NSWindow) {
            if let existing = delegateProxy, window.delegate === existing { return }
            let proxy = FullScreenDelegateProxy(target: window.delegate)
            delegateProxy = proxy
            window.delegate = proxy
        }

        private func detach() {
            NotificationCenter.default.removeObserver(self)
            if let window = observedWindow, let proxy = delegateProxy, window.delegate === proxy {
                window.delegate = proxy.target
            }
            delegateProxy = nil
            observedWindow = nil
        }

        @objc private func handleWillEnterFullScreen(_ notification: Notification) {
            onFullScreenChange(true)
        }

        @objc private func handleWillExitFullScreen(_ notification: Notification) {
            onFullScreenChange(false)
        }

        @objc private func handleDidExitFullScreen(_ notification: Notification) {
            onFullScreenChange(false)
        }

        @objc private func handleScreenChange(_ notification: Notification) {
            let width = observedWindow?.screen?.frame.width ?? NSScreen.main?.frame.width ?? 0
            onScreenWidthChange(width)
        }
    }

    final class FullScreenDelegateProxy: NSObject, NSWindowDelegate {
        nonisolated(unsafe) weak var target: (any NSWindowDelegate)?

        init(target: (any NSWindowDelegate)?) {
            self.target = target
            super.init()
        }

        override nonisolated func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(NSWindowDelegate.window(_:willUseFullScreenPresentationOptions:)) {
                return true
            }
            return target?.responds(to: aSelector) ?? super.responds(to: aSelector)
        }

        override nonisolated func forwardingTarget(for aSelector: Selector!) -> Any? {
            if aSelector == #selector(NSWindowDelegate.window(_:willUseFullScreenPresentationOptions:)) {
                return self
            }
            if let target, target.responds(to: aSelector) {
                return target
            }
            return super.forwardingTarget(for: aSelector)
        }

        func window(_ window: NSWindow,
                    willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = [])
            -> NSApplication.PresentationOptions {
            let base = target?.window?(window, willUseFullScreenPresentationOptions: proposedOptions) ?? proposedOptions
            return base.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
        }
    }
}

private struct PageTurnButton: View {
    static let hitWidth: CGFloat = 36
    static let hitHeight: CGFloat = 64

    let direction: PageDirection
    let action: () -> Void
    let onHoverChange: (Bool) -> Void

    @State private var hovering = false

    private var title: String {
        direction == .prev ? "上一页" : "下一页"
    }

    private var systemImage: String {
        direction == .prev ? "chevron.left" : "chevron.right"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary.opacity(hovering ? 0.9 : 0.5))
                .offset(x: hovering ? (direction == .prev ? -2 : 2) : 0)
                .frame(width: Self.hitWidth, height: Self.hitHeight)
                .contentShape(.rect)
        }
        .buttonStyle(PageTurnButtonStyle(hovering: hovering))
        .help(title)
        .accessibilityLabel(title)
        .onHover { inside in
            hovering = inside
            onHoverChange(inside)
        }
        .onDisappear {
            if hovering {
                hovering = false
                onHoverChange(false)
            }
        }
        .animation(.easeOut(duration: 0.16), value: hovering)
    }
}

private struct PageTurnButtonStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : (hovering ? 1.08 : 1))
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct EdgeHoverTracker: NSViewRepresentable {
    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let onEdgeChange: (PageDirection?) -> Void

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.leadingWidth = leadingWidth
        view.trailingWidth = trailingWidth
        view.onEdgeChange = onEdgeChange
        return view
    }

    func updateNSView(_ nsView: TrackerView, context: Context) {
        nsView.leadingWidth = leadingWidth
        nsView.trailingWidth = trailingWidth
        nsView.onEdgeChange = onEdgeChange
    }

    final class TrackerView: NSView {
        var leadingWidth: CGFloat = 72
        var trailingWidth: CGFloat = 72
        var onEdgeChange: ((PageDirection?) -> Void)?
        private var trackingArea: NSTrackingArea?
        private var currentEdge: PageDirection?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            update(with: event)
        }

        override func mouseMoved(with event: NSEvent) {
            update(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            setEdge(nil)
        }

        private func update(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point),
                  point.y >= 56,
                  point.y <= bounds.height - 60 else {
                setEdge(nil)
                return
            }
            if point.x <= leadingWidth {
                setEdge(.prev)
            } else if point.x >= bounds.width - trailingWidth {
                setEdge(.next)
            } else {
                setEdge(nil)
            }
        }

        private func setEdge(_ edge: PageDirection?) {
            guard currentEdge != edge else { return }
            currentEdge = edge
            onEdgeChange?(edge)
        }
    }
}

private struct HistoryButton: View {
    let title: String
    let systemImage: String
    let enabled: Bool
    let help: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout.weight(.medium))
                .foregroundStyle(enabled ? (hovering ? .primary : .secondary) : .quaternary)
                .frame(width: 24, height: 24)
                .background(enabled && hovering ? Color.primary.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(title)
        .onHover { hovering = $0 }
    }
}

private struct AIToggleButton: View {
    let isActive: Bool
    let action: () -> Void

    @State private var hovering = false

    private var foregroundColor: Color {
        if isActive { return Color.accentColor }
        return hovering ? .primary : .secondary
    }

    private var backgroundColor: Color {
        if isActive {
            return Color.accentColor.opacity(hovering ? 0.2 : 0.14)
        }
        return hovering ? Color.primary.opacity(0.08) : .clear
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: AIIcon.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: 28, height: 28)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isActive ? "隐藏 AI（⌥⌘B）" : "显示 AI（⌥⌘B）")
        .accessibilityLabel("AI")
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .animation(.easeOut(duration: 0.14), value: isActive)
    }
}

private struct SplitDivider: View {
    @Binding var width: CGFloat
    @Binding var isDragging: Bool
    let minWidth: CGFloat
    let maxWidth: CGFloat
    var onCommit: ((CGFloat) -> Void)? = nil

    @State private var hovering = false

    private var isHighlighted: Bool { hovering || isDragging }

    private var lineWidth: CGFloat {
        if isDragging { return 3.5 }
        if hovering { return 3 }
        return 1.5
    }

    private var lineColor: Color {
        if isDragging { return Color.accentColor.opacity(0.9) }
        if hovering { return Color.accentColor.opacity(0.6) }
        return Color.primary.opacity(0.14)
    }

    var body: some View {
        Color.clear
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .overlay {
                Rectangle()
                    .fill(lineColor)
                    .frame(width: lineWidth)
                    .frame(maxHeight: .infinity)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.14), value: isHighlighted)
                    .animation(.easeOut(duration: 0.1), value: isDragging)
            }
            .overlay {
                SplitResizeHandle(
                    currentWidth: { width },
                    onResize: { proposed in
                        width = min(max(proposed.rounded(), minWidth), maxWidth)
                    },
                    onHoverChange: { inside in
                        hovering = inside
                    },
                    onDragChange: { dragging in
                        let wasDragging = isDragging
                        isDragging = dragging
                        if wasDragging, !dragging {
                            onCommit?(width)
                        }
                    }
                )
                .frame(width: 10)
                .frame(maxHeight: .infinity)
                .ignoresSafeArea(edges: .top)
            }
    }
}

private struct SplitResizeHandle: NSViewRepresentable {
    let currentWidth: () -> CGFloat
    let onResize: (CGFloat) -> Void
    let onHoverChange: (Bool) -> Void
    let onDragChange: (Bool) -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.currentWidth = currentWidth
        view.onResize = onResize
        view.onHoverChange = onHoverChange
        view.onDragChange = onDragChange
        return view
    }

    func updateNSView(_ nsView: HandleView, context: Context) {
        nsView.currentWidth = currentWidth
        nsView.onResize = onResize
        nsView.onHoverChange = onHoverChange
        nsView.onDragChange = onDragChange
    }

    final class HandleView: NSView {
        var currentWidth: (() -> CGFloat)?
        var onResize: ((CGFloat) -> Void)?
        var onHoverChange: ((Bool) -> Void)?
        var onDragChange: ((Bool) -> Void)?

        private var trackingArea: NSTrackingArea?
        private var isDragging = false
        private var dragStartX: CGFloat = 0
        private var dragStartWidth: CGFloat = 0

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseEntered(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
            onHoverChange?(true)
        }

        override func mouseMoved(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseExited(with event: NSEvent) {
            if !isDragging {
                onHoverChange?(false)
            }
        }

        override func mouseDown(with event: NSEvent) {
            isDragging = true
            dragStartX = NSEvent.mouseLocation.x
            dragStartWidth = currentWidth?() ?? 380
            onDragChange?(true)
            NSCursor.resizeLeftRight.set()
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging else { return }
            let delta = NSEvent.mouseLocation.x - dragStartX
            onResize?(dragStartWidth - delta)
            NSCursor.resizeLeftRight.set()
        }

        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            isDragging = false
            onDragChange?(false)
            let location = convert(event.locationInWindow, from: nil)
            let inside = bounds.contains(location)
            onHoverChange?(inside)
            if inside {
                NSCursor.resizeLeftRight.set()
            } else {
                window?.invalidateCursorRects(for: self)
                NSCursor.arrow.set()
            }
        }
    }
}

private struct NoteObservers: ViewModifier {
    @Binding var editingNote: EditingNote?
    @Binding var hoveredMarginNoteID: String?
    @Binding var marginNoteRects: [CGRect]
    let marginUnavailable: Bool
    let blockedByOverlay: Bool
    let drawerOpen: Bool
    let aiOpen: Bool
    let position: ReadingPosition?
    let onActiveHighlightChange: (String?) -> Void
    let onCommit: () -> Void
    let onRefocus: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: editingNote == nil) { _, closed in
                if closed, !drawerOpen, !aiOpen { onRefocus() }
            }
            .onChange(of: blockedByOverlay) { _, blocked in
                if blocked { onCommit() }
            }
            .onChange(of: editingNote?.id ?? hoveredMarginNoteID) { _, id in
                onActiveHighlightChange(id)
            }
            .onChange(of: marginUnavailable) { _, unavailable in
                if unavailable {
                    hoveredMarginNoteID = nil
                    marginNoteRects = []
                }
            }
            .onChange(of: position) {
                onCommit()
                hoveredMarginNoteID = nil
                marginNoteRects = []
            }
    }
}
