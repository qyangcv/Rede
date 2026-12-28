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
    private enum Companion { case ai, essay }

    let reader: Reader
    let turner: any PageTurner
    let screenWidth: CGFloat
    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var settings = Settings.shared
    private var aiConfig: AIConfig { .shared }
    @State private var editingNote: EditingNote?
    #if DEBUG
    @State private var showPaletteTuner = false
    #endif
    @State private var hoveredMarginNoteID: String?
    @State private var marginNoteRects: [CGRect] = []
    @State private var drawer: Drawer?
    @State private var showPanel: Bool
    @State private var companion: Companion = .ai
    @State private var outgoingPage: NSImage?
    @State private var resizingAI = false
    @State private var aiPanelWidth: CGFloat
    @State private var containerWidth: CGFloat = 0
    @State private var search = ReaderSearch()
    @State private var activeSearchRow: Int?
    @State private var searchBarOffset: CGSize = .zero
    @State private var ai = AISession()
    @State private var essay = EssaySession()
    @AppStorage(ReaderToolState.annotationKindKey) private var annotationKind = Annotation.Kind.bookmark

    init(reader: Reader, turner: any PageTurner, screenWidth: CGFloat) {
        self.reader = reader
        self.turner = turner
        self.screenWidth = screenWidth
        let initialOpen = AIConfig.shared.isEnabled && Settings.shared.aiPanelOpen
        _showPanel = State(initialValue: initialOpen)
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
        showPanel ? effectiveAIPanelWidth + 2 : 0
    }

    private var panelVisible: Bool {
        outgoingPage == nil ? showPanel : !showPanel
    }

    private var aiPresented: Bool {
        showPanel && companion == .ai
    }

    private var essayPresented: Bool {
        showPanel && companion == .essay
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    var body: some View {
        readerPane
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, panelInset)
            .overlay(alignment: .trailing) { companionOverlay }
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
                panelOpen: showPanel,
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
            .onChange(of: drawer) { previous, _ in
                if previous == .search, let activeSearchRow, search.selected != activeSearchRow {
                    search.select(activeSearchRow)
                }
            }
            .onChange(of: session.chineseConversion) { _, conversion in
                closeSearch()
                search.setConversion(conversion, reader: reader)
            }
            .onChange(of: aiConfig.isEnabled) { _, enabled in
                if !enabled {
                    ai.cancelAll()
                    if aiPresented {
                        closePanel(persist: false)
                    }
                }
            }
            .onChange(of: showPanel) { _, presented in
                if !presented {
                    reader.focus()
                }
            }
            .navigationTitle(title ?? session.book.map { session.displayText($0.name) } ?? "阅读")
            .toolbar(removing: settings.readerTitle == .hidden ? .title : nil)
            .onDisappear(perform: detachReaderCallbacks)
            .focusedSceneValue(\.readerMenuContext, menuContext)
    }

    private var companionOverlay: some View {
        ZStack {
            if panelVisible {
                companionPanel.transition(.move(edge: .trailing))
            }
        }
        .frame(width: effectiveAIPanelWidth + 2)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(showPanel && panelVisible)
        .animation(panelAnimation, value: panelVisible)
    }

    private var companionPanel: some View {
        HStack(spacing: 0) {
            SplitDivider(width: $aiPanelWidth, isDragging: $resizingAI,
                         minWidth: 300, maxWidth: effectiveAIPanelMaxWidth) { committed in
                settings.aiPanelWidth = Double(committed)
            }
            .zIndex(2)

            Group {
                switch companion {
                case .ai:
                    AIPanel(ai: ai, onSend: { text in
                        guard let snapshot = session.aiBookSnapshot() else { return }
                        ai.send(text, snapshot: snapshot)
                    }, onJumpToQuote: { quote in
                        session.jump(to: quote)
                    })
                case .essay:
                    if let book = session.book {
                        EssayPanel(bookID: book.id, session: essay)
                            .modelContainer((book.modelContext ?? ModelContainer.library.mainContext).container)
                    }
                }
            }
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
            .overlay {
                if drawer == nil, let row = activeSearchRow {
                    GeometryReader { proxy in
                        SearchNavigationBar(query: search.query, chapter: search.titles[search.hits[row].chapter],
                                            selected: row, count: search.hits.count, onOpen: showSearch,
                                            onMove: moveSearch, onClose: closeSearch,
                                            background: settings.readerStyle.background, bounds: proxy.size,
                                            offset: $searchBarOffset)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                    .padding(12)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: drawer == nil && activeSearchRow != nil)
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
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .overlay {
                        if settings.readerStyle.paper {
                            PaperBackground(background: settings.readerStyle.background)
                        }
                    }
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
                        spine: reader.spineIndex,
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
                HStack(spacing: 2) {
                    CompanionToggleButton(systemImage: "pencil.line", label: "随笔",
                                          help: ("显示随笔（⌥⌘E）", "隐藏随笔（⌥⌘E）"),
                                          isActive: essayPresented, action: toggleEssay)
                    if aiConfig.isEnabled {
                        CompanionToggleButton(systemImage: AIIcon.systemImage, label: "AI",
                                              help: ("显示 AI（⌥⌘B）", "隐藏 AI（⌥⌘B）"),
                                              isActive: aiPresented, action: toggleAI)
                    }
                }
                .padding(.trailing, 8)
                .padding(.bottom, ReaderLayout.pageNumberBottom - 6)
                .offset(x: panelInset - (panelVisible ? effectiveAIPanelWidth + 2 : 0))
                .animation(panelAnimation, value: panelVisible)
            }
            .modifier(PageTurnControls(
                viewport: session.pageViewport,
                marginNoteRects: marginNoteRects,
                enabled: drawer == nil && editingNote == nil && session.publicationNote == nil
                    && hoveredMarginNoteID == nil && !reader.selecting
                    && (turner as? SwipePageTurner)?.slide == nil,
                canTurnBack: canTurnBack,
                canTurnForward: canTurnForward
            ) { direction in
                turn(direction)
                reader.focus()
            })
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
        if aiPresented {
            bindAIIfNeeded()
        }
    }

    private func detachReaderCallbacks() {
        commitEditingNote()
        search.cancel()
        ai.cancelAll()
        essay.close()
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

    private var menuContext: ReaderMenuContext {
        return ReaderMenuContext(
            canTurnBack: canTurnBack,
            canTurnForward: canTurnForward,
            canGoBack: session.history.canGoBack,
            canGoForward: session.history.canGoForward,
            hasTOC: !reader.toc.isEmpty,
            tocPresented: drawer == .toc,
            aiPresented: aiPresented,
            essayPresented: essayPresented,
            canBookmark: session.canBookmark,
            isBookmarked: session.isBookmarked,
            turn: turn,
            goBack: session.goBack,
            goForward: session.goForward,
            toggleTOC: { toggleDrawer(.toc) },
            toggleAI: toggleAI,
            toggleEssay: toggleEssay,
            showSearch: showSearch,
            hasSearchHits: !search.hits.isEmpty && (activeSearchRow == nil || search.hits.count > 1),
            stepSearch: moveSearch,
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
        if drawer != nil { return closeDrawer }
        if editingNote != nil {
            return commitEditingNote
        }
        if session.publicationNote != nil {
            return { session.publicationNote = nil }
        }
        if activeSearchRow != nil { return closeSearch }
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
        if let activeSearchRow { search.select(activeSearchRow) }
        drawer = .search
        search.focusRequest += 1
        search.prepare(book: book, reader: reader, conversion: session.chineseConversion)
    }

    private func toggleAI() {
        if aiPresented {
            closePanel()
        } else {
            showAI(quote: nil)
        }
    }

    private func toggleEssay() {
        if essayPresented {
            closePanel()
        } else {
            showEssay()
        }
    }

    private func showEssay() {
        guard let book = session.book else { return }
        let context = book.modelContext ?? ModelContainer.library.mainContext
        essay.prepare(bookID: book.id, context: context)
        settings.aiPanelOpen = false
        companion = .essay
        setPanelPresented(true)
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
        companion = .ai
        setPanelPresented(true)
    }

    private func closePanel(persist: Bool = true) {
        if persist {
            settings.aiPanelOpen = false
        }
        resizingAI = false
        setPanelPresented(false)
    }

    private func setPanelPresented(_ presented: Bool) {
        guard showPanel != presented else { return }
        if !reduceMotion, outgoingPage == nil, let page = turner.pages?.anchor,
           page.position == reader.position, page.image.size == reader.webView.bounds.size {
            outgoingPage = page.image
        } else {
            outgoingPage = nil
        }
        showPanel = presented
    }

    private func closeDrawer() {
        drawer = nil
        reader.focus()
    }

    private func updateSearch(_ query: String) {
        search.update(query, reader: reader)
        if search.selected == nil { activeSearchRow = nil }
    }

    private func closeSearch() {
        activeSearchRow = nil
        reader.clearSearchHit()
    }

    private func moveSearch(_ step: Int) {
        if let row = search.adjacent(step) { chooseHit(row) }
    }

    private func chooseHit(_ row: Int) {
        guard let (chapter, range) = search.chooseHit(row) else { return }
        activeSearchRow = row
        drawer = nil
        session.jump(toSearchHit: chapter, start: range.lowerBound, end: range.upperBound)
    }

    private func historyHelp(_ action: String, entry: JumpEntry?, shortcut: String) -> String {
        if let title = entry?.chapterTitle, !title.isEmpty {
            return "\(action)至「\(session.displayText(title))」（\(shortcut)）"
        }
        return "\(action)（\(shortcut)）"
    }

    private var navigationBackground: Color {
        settings.readerStyle.background.swatch(for: colorScheme)
            .mix(with: TextColor.swatch(for: colorScheme), by: colorScheme == .dark ? 0.06 : 0.03)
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
                        VStack(spacing: 0) {
                            TOCList(items: session.toc, current: session.chapter?.id,
                                    collapsed: Binding(get: { session.collapsedTOC }, set: { session.collapsedTOC = $0 })) { entry in
                                closeDrawer()
                                session.jump(to: entry)
                            }
                            if TOCTree.hasHierarchy(in: session.toc) {
                                let allCollapsed = TOCTree.areAllCollapsed(session.collapsedTOC, in: session.toc)
                                Divider()
                                HStack {
                                    Spacer()
                                    Button {
                                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                            if allCollapsed {
                                                TOCTree.expandAll(collapsed: &session.collapsedTOC)
                                            } else {
                                                TOCTree.collapseAll(in: session.toc, collapsed: &session.collapsedTOC)
                                            }
                                        }
                                    } label: {
                                        Label(allCollapsed ? "全部展开" : "全部折叠",
                                              systemImage: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                                            .labelStyle(.iconOnly)
                                            .frame(width: 28, height: 28)
                                            .contentShape(.rect)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(allCollapsed ? "全部展开" : "全部折叠")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                            }
                        }
                    case .search:
                        ReaderSearchView(search: search, onQueryChange: updateSearch, onChoose: chooseHit, onClose: closeDrawer)
                            .transaction { $0.animation = nil }
                    case .annotations:
                        AnnotationPanel(toc: session.toc, bookmarks: session.bookmarks, highlights: session.highlights,
                                        kind: $annotationKind, progress: session.progress(of:),
                                        displayText: session.displayText) { annotation in
                            closeDrawer()
                            session.jump(to: annotation)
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
                    navigationBackground.ignoresSafeArea(edges: .top)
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

private struct CompanionToggleButton: View {
    let systemImage: String
    let label: String
    let help: (show: String, hide: String)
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
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: 28, height: 28)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isActive ? help.hide : help.show)
        .accessibilityLabel(label)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .animation(.easeOut(duration: 0.14), value: isActive)
    }
}

private struct NoteObservers: ViewModifier {
    @Binding var editingNote: EditingNote?
    @Binding var hoveredMarginNoteID: String?
    @Binding var marginNoteRects: [CGRect]
    let marginUnavailable: Bool
    let blockedByOverlay: Bool
    let drawerOpen: Bool
    let panelOpen: Bool
    let position: ReadingPosition?
    let onActiveHighlightChange: (String?) -> Void
    let onCommit: () -> Void
    let onRefocus: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: editingNote == nil) { _, closed in
                if closed, !drawerOpen, !panelOpen { onRefocus() }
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
