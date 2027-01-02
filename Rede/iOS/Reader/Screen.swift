import SwiftData
import SwiftUI

struct ReaderScreen: View {
    private enum Panel: Identifiable, Hashable {
        case toc, search, annotations, ai, essay, style, settings
        case note(String)
        var id: Self { self }
    }

    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }
    @State private var toolbarVisible = false
    @State private var toolbarSearch = false
    @State private var tool: Panel?
    @State private var directPanel: Panel?
    @AppStorage(ReaderToolState.annotationKindKey) private var annotationKind = Annotation.Kind.bookmark
    @State private var dismissal = Dismissal()
    @State private var search = ReaderSearch()
    @State private var searchDetent: PresentationDetent = .large
    @State private var navigatingSearch = false
    @State private var ai = AISession()
    private static var lastAIDetent: PresentationDetent = .medium
    @State private var aiDetent = Self.lastAIDetent
    @State private var essay = EssaySession()
    @State private var essayDetent: PresentationDetent = .large
    @State private var tocCollapseAllCount = 0

    private var toolbarExposed: Bool {
        toolbarVisible && !toolbarSearch && tool == nil
    }

    private func dismissPanels() {
        tool = nil
        directPanel = nil
    }

    var body: some View {
        if let reader = session.reader, let turner = session.turner {
            TouchReaderPage(reader: reader, turner: turner, dismissal: dismissal,
                            showsChapter: !toolbarExposed, allowsPullDown: tool == nil && directPanel == nil,
                            onTap: handleTap, onHighlightTap: consumeHighlightTap,
                            onTurn: {
                                dismissPanels()
                                navigatingSearch = false
                                toolbarVisible = false
                            },
                            onNote: { directPanel = .note($0) }, onAskAI: openAI)
                .overlay(alignment: .top) {
                    if toolbarExposed {
                        closeButton.transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if navigatingSearch, let selected = search.selected {
                        SearchNavigationBar(query: search.query, chapter: search.titles[search.hits[selected].chapter],
                                            selected: selected, count: search.hits.count, onOpen: openSearch,
                                            onMove: moveSearch, onClose: closeSearch)
                            .background(ChromeStyle(background: settings.readerStyle.background, level: .panel), in: Capsule())
                            .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                            .frame(maxWidth: 480)
                            .padding(.horizontal, 20)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(navigatingSearch ? .spring(duration: 0.38, bounce: 0.16) : .easeInOut(duration: 0.22),
                           value: navigatingSearch)
                .overlay { dimmer }
                .animation(.easeInOut(duration: 0.2), value: toolbarExposed)
                .opacity(dismissal.isActive ? 0 : 1)
                .presentationBackground(.clear)
                .statusBarHidden(!toolbarExposed)
                .sheet(isPresented: $toolbarVisible, onDismiss: {
                    toolbarSearch = false
                }) {
                    if toolbarSearch {
                        panelView(.search)
                    } else {
                        bottomBar
                            .presentationDetents([.height(112)])
                            .presentationBackgroundInteraction(.enabled)
                            .presentationDragIndicator(.hidden)
                            .presentationCompactAdaptation(.none)
                            .presentationBackground(ChromeStyle(background: settings.readerStyle.background, level: .panel))
                            .overlay { dimmer }
                            .sheet(item: $tool, content: panelView)
                    }
                }
                .sheet(item: $directPanel, content: panelView)
                .onDisappear {
                    search.cancel()
                    ai.cancelAll()
                    essay.close()
                }
                .onChange(of: session.chineseConversion) { _, conversion in
                    if navigatingSearch { closeSearch() }
                    search.setConversion(conversion, reader: reader)
                }
                .onChange(of: dismissal.isActive) { _, active in
                    if active { toolbarVisible = false }
                }
                .onChange(of: aiConfig.isEnabled) { _, enabled in
                    if !enabled {
                        ai.cancelAll()
                        if tool == .ai { tool = nil }
                        if directPanel == .ai { directPanel = nil }
                    }
                }
                .onChange(of: settings.essayEnabled) { _, enabled in
                    if !enabled {
                        essay.close()
                        if tool == .essay { tool = nil }
                        if directPanel == .essay { directPanel = nil }
                    }
                }
                .id(ObjectIdentifier(reader))
        }
    }

    private func closeReader() {
        dismissal.close(in: session.reader?.webView, onClose: session.close)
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
    }

    private var historyControls: some View {
        HStack(spacing: 0) {
            toolbarButton("后退", systemImage: "arrow.uturn.backward",
                          enabled: session.history.canGoBack, action: session.goBack)
            toolbarButton("前进", systemImage: "arrow.uturn.forward",
                          enabled: session.history.canGoForward, action: session.goForward)
        }
    }

    private func toolbarButton(_ title: String, systemImage: String,
                               enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .mobileIcon(.panelAction)
                .foregroundStyle(enabled ? .secondary : .quaternary)
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
        }
        .disabled(!enabled)
    }

    private var bookProgress: Double? {
        guard let position = session.position, let book = session.book else { return nil }
        return BookProgress(chapterLengths: book.chapterLengths)
            .progress(for: position, page: session.page)
    }

    private var readingInfo: some View {
        VStack(spacing: 2) {
            if let title = session.chapter?.entry.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let progress = bookProgress {
                Text(progress, format: .percent.precision(.fractionLength(1)).rounded(rule: .down))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func closeSearch() {
        navigatingSearch = false
        session.reader?.clearSearchHit()
    }

    private func openSearch() {
        guard let book = session.book, let reader = session.reader else { return }
        search.prepare(book: book, reader: reader, conversion: session.chineseConversion)
        searchDetent = navigatingSearch ? .medium : .large
        if navigatingSearch {
            search.scrollID = search.selected
            directPanel = .search
        } else {
            toolbarSearch = true
        }
    }

    private func moveSearch(_ step: Int) {
        if let row = search.adjacent(step) { chooseHit(row) }
    }

    private func chooseHit(_ row: Int) {
        guard let (chapter, range) = search.chooseHit(row) else { return }
        directPanel = nil
        toolbarVisible = false
        navigatingSearch = true
        session.jump(toSearchHit: chapter, start: range.lowerBound, end: range.upperBound)
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                historyControls
                readingInfo
                    .frame(maxWidth: .infinity)
                HStack(spacing: 0) {
                    toolbarButton("搜索", systemImage: "magnifyingglass") { openSearch() }
                    toolbarButton("设置", systemImage: "gearshape") { tool = .settings }
                }
            }
            .frame(height: 56)
            .padding(.horizontal, 16)

            Divider().padding(.horizontal, 20)

            HStack(spacing: 0) {
                barItem("目录", systemImage: "list.bullet") { tool = .toc }
                barItem("标注", systemImage: "highlighter") { tool = .annotations }
                barItem("样式", systemImage: "textformat") { tool = .style }
                if aiConfig.isEnabled {
                    barItem("AI", systemImage: AIIcon.systemImage) { openAI(quote: nil) }
                }
                if settings.essayEnabled {
                    barItem("随笔", systemImage: "pencil", action: openEssay)
                }
            }
            .padding(.horizontal, 12)
        }
        .buttonStyle(.plain)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func barItem(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .environment(\.locale, Locale(identifier: "en"))
                    .mobileIcon(.toolbarAction)
                    .frame(height: 24)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
    }

    private var dimmer: some View {
        Color.black.opacity(1 - pow(settings.brightness, 1 / 2.2))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private func panelView(_ item: Panel) -> some View {
        sheet(item)
            .presentationBackground(ChromeStyle(background: settings.readerStyle.background, level: .panel))
            .overlay { dimmer }
    }

    @ViewBuilder
    private func sheet(_ item: Panel) -> some View {
        switch item {
        case .search:
            if let reader = session.reader {
                ReaderSearchSheet(search: search, reader: reader, onChoose: chooseHit) {
                    if toolbarSearch { toolbarSearch = false }
                    else { directPanel = nil }
                }
                    .presentationDetents([.medium, .large], selection: $searchDetent)
                    .presentationContentInteraction(.scrolls)
                    .presentationDragIndicator(.visible)
                    .onChange(of: search.query) { _, _ in
                        navigatingSearch = false
                        searchDetent = .large
                    }
            }
        case .toc:
            VStack(spacing: 0) {
                PanelHeader(title: "目录") {
                    if TOCTree.hasHierarchy(in: session.toc) {
                        let allCollapsed = TOCTree.areAllCollapsed(session.collapsedTOC, in: session.toc)
                        Button {
                            if allCollapsed {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                    TOCTree.expandAll(collapsed: &session.collapsedTOC)
                                }
                            } else {
                                TOCTree.collapseAll(in: session.toc, collapsed: &session.collapsedTOC)
                                tocCollapseAllCount += 1
                            }
                        } label: {
                            Label(allCollapsed ? "全部展开" : "全部折叠",
                                  systemImage: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                                .labelStyle(.iconOnly)
                                .mobileIcon(.panelAction)
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                TOCList(items: session.toc, current: session.chapter?.id,
                        collapsed: Binding(get: { session.collapsedTOC }, set: { session.collapsedTOC = $0 }),
                        collapseAllCount: tocCollapseAllCount) { entry in
                    dismissPanels()
                    session.jump(to: entry)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .presentationDetents([.medium, .large])
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        case .annotations:
            AnnotationSheet(kind: $annotationKind) { annotation in
                dismissPanels()
                session.jump(to: annotation)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .presentationDetents([.medium, .large])
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        case .ai:
            AISheet(ai: ai, onJumpToQuote: { quote in
                dismissPanels()
                session.jump(to: quote)
            })
            .presentationDetents([.medium, .large], selection: $aiDetent)
            .onChange(of: aiDetent) { _, height in Self.lastAIDetent = height }
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        case .essay:
            if let book = session.book {
                EssaySheet(bookID: book.id, session: essay)
                    .presentationDetents([.medium, .large], selection: $essayDetent)
                    .presentationContentInteraction(.scrolls)
                    .presentationDragIndicator(.visible)
            }
        case .note(let id):
            if let annotation = session.annotation(id: id) {
                NoteEditor(annotation: annotation)
                    .presentationDetents([.medium, .large])
            }
        case .style:
            StyleSheet()
                .presentationBackgroundInteraction(.enabled)
        case .settings:
            SettingsView()
        }
    }

    private func openAI(quote: AIQuoteAnchor?) {
        guard let book = session.book else { return }
        let context = book.modelContext ?? modelContext
        ai.bind(book: book, context: context)
        if let quote {
            ai.attachQuote(quote)
        }
        if toolbarVisible { tool = .ai }
        else { directPanel = .ai }
    }

    private func openEssay() {
        guard let book = session.book else { return }
        essay.prepare(bookID: book.id, context: book.modelContext ?? modelContext)
        essayDetent = .large
        tool = .essay
    }

    private func handleTap(_ direction: PageDirection?) {
        if toolbarExposed { toolbarVisible = false }
        else if let direction { session.turner?.turn(direction) }
        else if navigatingSearch { closeSearch() }
        else if tool == .style { tool = nil }
        else { toolbarVisible = true }
    }

    private func consumeHighlightTap() -> Bool {
        if navigatingSearch { closeSearch(); return true }
        if toolbarExposed { toolbarVisible = false; return true }
        return false
    }
}
