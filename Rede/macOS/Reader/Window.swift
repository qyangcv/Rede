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
    let reader: Reader
    let turner: any PageTurner
    let screenWidth: CGFloat
    @Environment(ReaderSession.self) private var session
    @Environment(ReaderWindowStore.self) private var readers
    @Environment(EpubEditorWindowStore.self) private var editors
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }
    #if DEBUG
    @State private var showPaletteTuner = false
    #endif
    @State private var notes = ReaderNoteState()
    @State private var drawer: ReaderDrawer?
    @State private var companion = ReaderCompanionState()
    @State private var search = ReaderSearch()
    @State private var activeSearchRow: Int?
    @State private var searchBarOffset: CGSize = .zero
    @State private var editorOpenError: String?
    @AppStorage(ReaderToolState.annotationKindKey) private var annotationKind = Annotation.Kind.bookmark

    private var isSwiping: Bool {
        (turner as? SwipePageTurner)?.slide != nil
    }

    var body: some View {
        readerPane
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, companion.inset(screenWidth: screenWidth))
            .overlay(alignment: .trailing) {
                ReaderCompanionOverlay(companion: companion, screenWidth: screenWidth)
            }
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                companion.updateContainerWidth($0)
            }
            .onChange(of: session.pageViewport?.width) { _, width in
                companion.handleViewportWidth(width, webViewWidth: reader.webView.bounds.width)
            }
            .toolbar { readerToolbar }
            .onAppear(perform: attachReaderCallbacks)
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
                companion.handleAIEnabledChange(enabled, in: session, reduceMotion: reduceMotion)
            }
            .onChange(of: settings.essayEnabled) { _, enabled in
                companion.handleEssayEnabledChange(enabled, in: session, reduceMotion: reduceMotion)
            }
            .onChange(of: companion.isPresented) { _, presented in
                if !presented {
                    reader.focus()
                }
            }
            .navigationTitle(title ?? session.book.map { session.displayText($0.name) } ?? "阅读")
            .toolbar(removing: settings.readerTitle == .hidden ? .title : nil)
            .onDisappear(perform: detachReaderCallbacks)
            .focusedSceneValue(\.readerMenuContext, menuContext)
            .alert(
                "无法打开编辑器",
                isPresented: Binding(
                    get: { editorOpenError != nil },
                    set: { if !$0 { editorOpenError = nil } }
                )
            ) {
                Button("好") {}
            } message: {
                Text(editorOpenError ?? "")
            }
    }

    private var readerPane: some View {
        readerSurface
            .ignoresSafeArea(edges: .top)
            .overlay {
                ReaderNotesLayer(
                    notes: notes,
                    drawerOpen: drawer != nil,
                    panelOpen: companion.isPresented,
                    isSwiping: isSwiping,
                    onActiveHighlightChange: { reader.setActiveHighlight($0) },
                    onRefocus: { reader.focus() }
                )
                .ignoresSafeArea(edges: .top)
            }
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
                ReaderDrawerOverlay(
                    drawer: drawer,
                    search: search,
                    annotationKind: $annotationKind,
                    onUpdateSearch: updateSearch,
                    onChooseSearchHit: chooseHit,
                    onClose: closeDrawer
                )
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
                    PageRendererHost(pages: pages, resizing: companion.isResizing, viewportWidth: session.pageViewport?.width)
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
            .overlay(alignment: .leading) {
                ReaderPageTransitionOverlay(
                    outgoingPage: companion.outgoingPage,
                    containerWidth: companion.containerWidth
                )
            }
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
                ReaderCompanionToggles(companion: companion, screenWidth: screenWidth)
            }
            .modifier(PageTurnControls(
                viewport: session.pageViewport,
                marginNoteRects: notes.marginNoteRects,
                enabled: drawer == nil && !notes.isEditing && session.publicationNote == nil
                    && !notes.isHoveringMarginNote && !reader.selecting && !isSwiping,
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
                notes.open(id: hit.id, rect: hit.rect.cgRect, in: session)
            case .tap:
                if notes.isEditing {
                    notes.commit(in: session)
                }
            }
        }
        reader.onSelectionChange = { selecting in
            if selecting {
                notes.commit(in: session)
            }
        }
        reader.onAnnotationAction = { action in
            session.perform(action) { id, rect in
                notes.open(id: id, rect: rect, in: session)
            }
        }
        reader.onCopyHighlight = { id in
            guard let text = session.annotation(id: id)?.text else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.displayText(text), forType: .string)
        }
        reader.onAskAISelection = {
            Task {
                guard let quote = await session.quoteFromSelection() else { return }
                companion.showAI(quote: quote, in: session, reduceMotion: reduceMotion)
            }
        }
        reader.onAskAIHighlight = { id in
            guard let quote = session.quoteFromHighlight(id: id) else { return }
            companion.showAI(quote: quote, in: session, reduceMotion: reduceMotion)
        }
        if companion.aiPresented {
            companion.bindAIIfNeeded(in: session)
        }
    }

    private func detachReaderCallbacks() {
        notes.commit(in: session)
        search.cancel()
        companion.detach()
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
        ReaderMenuContext(
            canTurnBack: canTurnBack,
            canTurnForward: canTurnForward,
            canGoBack: session.history.canGoBack,
            canGoForward: session.history.canGoForward,
            hasTOC: !reader.toc.isEmpty,
            tocPresented: drawer == .toc,
            aiPresented: companion.aiPresented,
            essayPresented: companion.essayPresented,
            canBookmark: session.canBookmark,
            isBookmarked: session.isBookmarked,
            turn: turn,
            goBack: session.goBack,
            goForward: session.goForward,
            toggleTOC: { toggleDrawer(.toc) },
            toggleAI: { companion.toggleAI(in: session, reduceMotion: reduceMotion) },
            toggleEssay: { companion.toggleEssay(in: session, reduceMotion: reduceMotion) },
            showSearch: showSearch,
            hasSearchHits: !search.hits.isEmpty && (activeSearchRow == nil || search.hits.count > 1),
            stepSearch: moveSearch,
            toggleBookmark: toggleBookmark,
            showAnnotations: showAnnotations,
            hasHighlights: !session.highlights.isEmpty,
            copyHighlights: {
                guard let document = session.exportDocument(), !document.isEmpty else { return }
                MacAnnotationExport.copy(document)
            },
            exportHighlights: {
                guard let document = session.exportDocument(), !document.isEmpty else { return }
                MacAnnotationExport.save(document)
            },
            showStyle: { drawer = .style },
            editEpub: session.book.map { book in
                { openEditor(for: book) }
            }
        )
    }

    private func openEditor(for book: Book) {
        let currentPosition = reader.position ?? session.position
        let target: EditorOpenTarget? = currentPosition.map {
            .chapter(index: $0.chapter, offset: $0.offset)
        }
        do {
            try editors.open(book: book, initialTarget: target, context: modelContext, readers: readers)
        } catch {
            editorOpenError = error.localizedDescription
        }
    }

    private func showAnnotations(_ kind: Annotation.Kind) {
        annotationKind = kind
        drawer = .annotations
    }

    private var exitCommandAction: (() -> Void)? {
        if drawer != nil { return closeDrawer }
        if notes.isEditing {
            return { notes.commit(in: session) }
        }
        if session.publicationNote != nil {
            return { session.publicationNote = nil }
        }
        if activeSearchRow != nil { return closeSearch }
        return nil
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

    private func drawerButton(_ target: ReaderDrawer, title: LocalizedStringKey, systemImage: String,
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

    private func toggleDrawer(_ target: ReaderDrawer) {
        if drawer == target { closeDrawer() } else { drawer = target }
    }

    private func showSearch() {
        guard let book = session.book else { return }
        if let activeSearchRow { search.select(activeSearchRow) }
        drawer = .search
        search.focusRequest += 1
        search.prepare(book: book, reader: reader, conversion: session.chineseConversion)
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
