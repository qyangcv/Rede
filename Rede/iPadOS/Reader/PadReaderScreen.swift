import SwiftData
import SwiftUI

struct PadReaderScreen: View {
    private enum Bar {
        case toolbar, searchResults
    }

    private enum Panel: Equatable {
        case style
        case sidebar(PadReaderSection)
    }

    private enum Modal: Identifiable {
        case settings
        case note(String)

        var id: String {
            switch self {
            case .settings: "settings"
            case .note(let id): id
            }
        }
    }

    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var settings = Settings.shared
    private var aiConfig: AIConfig { .shared }
    @State private var dismissal = Dismissal()
    @State private var bar: Bar?
    @State private var panel: Panel?
    @State private var modal: Modal?
    @AppStorage(ReaderToolState.annotationKindKey) private var annotationKind = Annotation.Kind.bookmark
    @State private var search = ReaderSearch()
    @State private var ai = AISession()
    @State private var showsAI = false
    @State private var aiScrollPositions: [String: ScrollPosition] = [:]
    @State private var pendingQuote: AIQuoteAnchor?
    @State private var essay = EssaySession()
    @State private var showsEssay = false
    @State private var chapterLeadingInset: CGFloat = 0

    private var visibleBar: Bar? {
        panel == nil && modal == nil && !showsAI && !showsEssay ? bar : nil
    }

    private var aiScrollPosition: Binding<ScrollPosition>? {
        guard let id = ai.currentConversation?.id else { return nil }
        return Binding(
            get: { aiScrollPositions[id] ?? ScrollPosition(edge: .bottom) },
            set: { aiScrollPositions[id] = $0 }
        )
    }

    var body: some View {
        if let reader = session.reader, let turner = session.turner {
            TouchReaderPage(reader: reader, turner: turner, dismissal: dismissal,
                            showsChapter: visibleBar != .toolbar,
                            showsFooter: visibleBar == nil,
                            chapterLeadingInset: chapterLeadingInset,
                            allowsPullDown: panel == nil && modal == nil,
                            onTap: handleTap, onHighlightTap: consumeHighlightTap, onTurn: hideControls,
                            onNote: editNote, onAskAI: openAI, onSelection: hideControls)
                .id(ObjectIdentifier(reader))
                .accessibilityHidden(panel != nil)
                .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.topLeading.width } action: {
                    chapterLeadingInset = $0
                }
                .overlay { chrome(reader) }
                .overlay { dimmer }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .opacity(dismissal.isActive ? 0 : 1)
                .presentationBackground(.clear)
                .statusBarHidden(true)
                .sheet(item: $modal) { item in
                    modalContent(item)
                        .presentationSizing(.form)
                        .presentationBackground(panelBackground)
                        .overlay { dimmer }
                }
                .fullScreenCover(isPresented: $showsAI, onDismiss: returnToBook) {
                    AISheet(ai: ai, onJumpToQuote: { quote in
                        pendingQuote = quote
                        showsAI = false
                    }, onClose: { showsAI = false }, scrollPosition: aiScrollPosition)
                    .presentationBackground(panelBackground)
                    .overlay { dimmer }
                }
                .fullScreenCover(isPresented: $showsEssay) {
                    if let book = session.book {
                        PadEssayScreen(bookID: book.id, session: essay) {
                            showsEssay = false
                        }
                        .presentationBackground(panelBackground)
                        .overlay { dimmer }
                    }
                }
                .onChange(of: dismissal.isActive) { _, active in
                    if active { hideControls() }
                }
                .onChange(of: session.chineseConversion) { _, conversion in
                    if bar == .searchResults { hideBar() }
                    search.setConversion(conversion, reader: reader)
                }
                .onChange(of: aiConfig.isEnabled) { _, enabled in
                    if !enabled {
                        ai.cancelAll()
                        showsAI = false
                    }
                }
                .onChange(of: settings.essayEnabled) { _, enabled in
                    if !enabled {
                        essay.close()
                        showsEssay = false
                    }
                }
                .onDisappear {
                    if !showsAI && !showsEssay {
                        search.cancel()
                        ai.cancelAll()
                        essay.close()
                    }
                }
        }
    }

    private var panelBackground: ChromeStyle {
        ChromeStyle(background: settings.readerStyle.background, level: .panel)
    }

    private var dimmer: some View {
        Color.black.opacity(1 - pow(settings.brightness, 1 / 2.2))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private func chrome(_ reader: Reader) -> some View {
        ZStack(alignment: .top) {
            if visibleBar == .toolbar {
                closeButton.transition(.opacity)
            }
            if panel != nil {
                Color.clear
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture(perform: closePanel)
                    .accessibilityHidden(true)
            }
            GeometryReader { geometry in
                floatingControls(reader, geometry: geometry)
            }
            .padding()
            .ignoresSafeArea(.container)
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.1 : 0.22), value: visibleBar)
        .animation(.easeInOut(duration: reduceMotion ? 0.1 : 0.22), value: panel)
        .dropdownHost(background: ChromeStyle(background: settings.readerStyle.background, level: .card)) { (menu: PadToolbarMenu) in
            PadToolbarOptions(menu: menu, onSection: openSection, onSettings: openSettings)
        }
    }

    private func floatingControls(_ reader: Reader, geometry: GeometryProxy) -> some View {
        ZStack(alignment: .bottom) {
            switch visibleBar {
            case .toolbar:
                PadReaderToolbar(availableWidth: geometry.size.width,
                                 onSection: openSection, onStyle: { panel = .style },
                                 onAI: { openAI(nil) }, onEssay: openEssay, onSettings: openSettings)
                    .transition(.opacity)
            case .searchResults:
                searchNavigation
            case nil:
                EmptyView()
            }
            switch panel {
            case .style:
                let portrait = geometry.size.height >= geometry.size.width
                stylePanel(geometry, portrait: portrait)
                    .dropdownHost(background: ChromeStyle(background: settings.readerStyle.background, level: .card)) { (_: StyleDropdown) in
                        FontDropdown(selection: $settings.readerStyle.font)
                    }
                    .frame(maxHeight: portrait ? geometry.size.height / 2 : .infinity, alignment: .bottom)
                    .transition(panelTransition(from: portrait ? .bottom : .trailing))
            case .sidebar(let section):
                PadReaderSidebar(section: section, reader: reader, search: search,
                                 annotationKind: $annotationKind,
                                 onChoose: chooseHit, onNavigate: navigateFromSidebar, onClose: closePanel)
                    .padding(.top, geometry.containerCornerInsets.topLeading.height)
                    .padReaderSurface()
                    .padding(.trailing, PadReaderChrome.target)
                    .transition(panelTransition(from: .leading))
                    .frame(maxWidth: .infinity, alignment: .leading)
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    @ViewBuilder private func stylePanel(_ geometry: GeometryProxy, portrait: Bool) -> some View {
        if portrait {
            PadStyleSheet(width: geometry.size.width, onClose: closePanel)
        } else {
            PadStylePanel(onClose: closePanel)
                .padding(.top, geometry.containerCornerInsets.topTrailing.height)
                .padReaderSurface()
                .padding(.leading, PadReaderChrome.target)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func panelTransition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    private var closeButton: some View {
        Button(action: closeReader) {
            Label("关闭", systemImage: "chevron.down")
                .labelStyle(.iconOnly)
                .mobileIcon(.panelAction, weight: .semibold)
                .foregroundStyle(.secondary)
                .frame(width: 64, height: CGFloat(ReaderLayout.marginTop))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }

    @ViewBuilder private func modalContent(_ item: Modal) -> some View {
        switch item {
        case .settings:
            SettingsView()
        case .note(let id):
            if let annotation = session.annotation(id: id) {
                NoteEditor(annotation: annotation)
            }
        }
    }

    @ViewBuilder private var searchNavigation: some View {
        if let selected = search.selected {
            SearchNavigationBar(query: search.query, chapter: search.titles[search.hits[selected].chapter],
                                selected: selected, count: search.hits.count, onOpen: { openSection(.search) },
                                onMove: moveSearch, onClose: hideBar)
                .background(panelBackground, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                .frame(maxWidth: 480)
        }
    }

    private func openSection(_ section: PadReaderSection) {
        if section == .search, let book = session.book, let reader = session.reader {
            search.prepare(book: book, reader: reader, conversion: session.chineseConversion)
            if visibleBar == .searchResults {
                search.scrollID = search.selected
            }
        }
        panel = .sidebar(section)
    }

    private func closePanel() {
        panel = nil
        if bar == .searchResults && search.selected == nil { hideBar() }
    }

    private func navigateFromSidebar() {
        panel = nil
        if bar == .searchResults { hideBar() }
    }

    private func moveSearch(_ step: Int) {
        if let row = search.adjacent(step) { chooseHit(row) }
    }

    private func chooseHit(_ row: Int) {
        guard let (chapter, range) = search.chooseHit(row) else { return }
        panel = nil
        bar = .searchResults
        session.jump(toSearchHit: chapter, start: range.lowerBound, end: range.upperBound)
    }

    private func openAI(_ quote: AIQuoteAnchor?) {
        guard let book = session.book else { return }
        ai.bind(book: book, context: book.modelContext ?? modelContext)
        if let quote {
            hideControls()
            ai.attachQuote(quote)
        }
        showsAI = true
    }

    private func openEssay() {
        guard let book = session.book else { return }
        essay.prepare(bookID: book.id, context: book.modelContext ?? modelContext)
        showsEssay = true
    }

    private func returnToBook() {
        if let quote = pendingQuote {
            pendingQuote = nil
            session.jump(to: quote)
        }
    }

    private func hideBar() {
        if bar == .searchResults { session.reader?.clearSearchHit() }
        bar = nil
    }

    private func hideControls() {
        panel = nil
        hideBar()
    }

    private func openSettings() {
        modal = .settings
    }

    private func editNote(_ id: String) {
        hideControls()
        modal = .note(id)
    }

    private func closeReader() {
        dismissal.close(in: session.reader?.webView, onClose: session.close)
    }

    private func handleTap(_ direction: PageDirection?) {
        if panel != nil { closePanel() }
        else if bar == .toolbar { hideBar() }
        else if let direction { session.turner?.turn(direction) }
        else if bar == .searchResults { hideBar() }
        else { bar = .toolbar }
    }

    private func consumeHighlightTap() -> Bool {
        guard panel != nil || bar != nil else { return false }
        if panel != nil { closePanel() }
        else { hideBar() }
        return true
    }
}
