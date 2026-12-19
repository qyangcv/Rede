import SwiftData
import SwiftUI

struct ReaderScreen: View {
    private static let edge = 0.3

    private enum Panel: Identifiable, Hashable {
        case toc, search, annotations, ai, style, settings
        case note(String)
        var id: Self { self }
    }

    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @State private var toolbarVisible = false
    @State private var toolbarSearch = false
    @State private var tool: Panel?
    @State private var directPanel: Panel?
    @State private var highlightMenu: HighlightHit?
    @State private var selectionRect: CGRect?
    @State private var pendingSelectionRect: CGRect?
    @State private var annotationKind = Annotation.Kind.bookmark
    @State private var dismissal = Dismissal()
    @State private var search = ReaderSearch()
    @State private var searchDetent: PresentationDetent = .large
    @State private var navigatingSearch = false
    @State private var ai = AISession()
    @State private var aiDetent: PresentationDetent = .medium
    @Environment(\.scenePhase) private var scenePhase

    private var toolbarExposed: Bool {
        toolbarVisible && !toolbarSearch && tool == nil
    }

    private func dismissPanels() {
        tool = nil
        directPanel = nil
    }

    var body: some View {
        if let reader = session.reader, let turner = session.turner {
            ReaderView(reader: reader, pages: turner.pages)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .gesture(dismissal.gesture(for: reader.webView,
                                           shouldBegin: {
                                               session.publicationNote == nil && tool == nil && directPanel == nil &&
                                               highlightMenu == nil && selectionRect == nil && !reader.selecting
                                           },
                                           onDismiss: closeReader))
                .overlay {
                    PageDecor(chapter: toolbarExposed ? nil : session.chapter, page: session.page)
                }
                .overlay {
                    turner.layer
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .background {
                    if let pages = turner.pages {
                        PageRendererHost(pages: pages)
                    }
                }
                .overlay(alignment: .top) {
                    if toolbarExposed {
                        closeButton.transition(.opacity)
                    }
                }
                .overlay {
                    if let hit = highlightMenu, let annotation = session.annotation(id: hit.id) {
                        HighlightActionOverlay(
                            rect: hit.rect.cgRect,
                            color: annotation.highlightColor,
                            hasNote: !annotation.note.isEmpty,
                            background: settings.readerStyle.background,
                            onSelectColor: { color in
                                if color != annotation.highlightColor {
                                    perform(.setColor(id: hit.id, color))
                                }
                            },
                            onNote: {
                                highlightMenu = nil
                                perform(.editNote(hit))
                            },
                            onCopy: {
                                highlightMenu = nil
                                UIPasteboard.general.string = session.displayText(annotation.text)
                            },
                            onAskAI: settings.aiEnabled ? {
                                highlightMenu = nil
                                guard let quote = session.quoteFromHighlight(id: hit.id) else { return }
                                openAI(quote: quote)
                            } : nil,
                            onDelete: {
                                highlightMenu = nil
                                perform(.delete(id: hit.id))
                            }
                        )
                        .id(hit.id)
                        .transition(.opacity)
                    } else if let rect = selectionRect {
                        SelectionActionOverlay(
                            rect: rect,
                            background: settings.readerStyle.background,
                            onHighlight: { color in
                                clearSelectionMenu()
                                perform(.highlightSelection(color))
                            },
                            onNote: {
                                clearSelectionMenu()
                                perform(.noteSelection(Settings.shared.highlightColor))
                            },
                            onCopy: {
                                clearSelectionMenu()
                                copySelection(from: reader)
                            },
                            onAskAI: settings.aiEnabled ? {
                                clearSelectionMenu()
                                Task {
                                    guard let quote = await session.quoteFromSelection() else { return }
                                    openAI(quote: quote)
                                }
                            } : nil
                        )
                        .transition(.opacity)
                    }
                }
                .overlay {
                    if let note = session.publicationNote {
                        PublicationNoteOverlay(note: note, insets: reader.webView.safeAreaInsets)
                            .id(note.id)
                            .ignoresSafeArea()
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
                .animation(.easeOut(duration: 0.16), value: highlightMenu)
                .animation(.easeOut(duration: 0.16), value: selectionRect != nil)
                .background {
                    settings.readerStyle.background.swatch(for: colorScheme)
                        .ignoresSafeArea()
                }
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
                .onAppear {
                    reader.onGesture = { handle($0) }
                    reader.onAnnotationAction = { perform($0) }
                    reader.onTurn = {
                        highlightMenu = nil
                        clearSelectionMenu()
                        dismissPanels()
                        navigatingSearch = false
                        toolbarVisible = false
                    }
                    reader.webView.onTouchChange = { touching in
                        guard pendingSelectionRect != nil || selectionRect != nil else { return }
                        selectionRect = touching ? nil : pendingSelectionRect
                    }
                    reader.onSelectionRect = { [weak reader] rect in
                        pendingSelectionRect = rect
                        if rect != nil {
                            highlightMenu = nil
                        }
                        selectionRect = (reader?.webView.isTouching ?? false) ? nil : rect
                    }
                }
                .onDisappear {
                    search.cancel()
                    ai.cancelAll()
                    reader.webView.onTouchChange = nil
                    reader.onSelectionRect = nil
                    UIDevice.current.isBatteryMonitoringEnabled = false
                }
                .onChange(of: session.chineseConversion) { _, conversion in
                    if navigatingSearch { closeSearch() }
                    search.setConversion(conversion, reader: reader)
                }
                .onChange(of: dismissal.isActive) { _, active in
                    if active { toolbarVisible = false }
                }
                .onChange(of: settings.aiEnabled) { _, enabled in
                    if !enabled {
                        ai.cancelAll()
                        if tool == .ai { tool = nil }
                        if directPanel == .ai { directPanel = nil }
                    }
                }
                .onChange(of: settings.pageTransition) { _, new in session.setTransition(new) }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active, settings.readerStyle.font == .songti, !ReaderFont.songti.isAvailable {
                        settings.readerStyle.font = .original
                    }
                    session.setForeground(phase == .active)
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
                .fontWeight(.semibold)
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
                .font(.system(size: 16, weight: .medium))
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
        guard let index = search.index, search.hits.indices.contains(row) else { return }
        let hit = search.hits[row]
        let range = index.range(of: hit, length: search.length)
        search.select(row)
        directPanel = nil
        toolbarVisible = false
        navigatingSearch = true
        session.jump(toSearchHit: hit.chapter, start: range.lowerBound, end: range.upperBound)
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
                if settings.aiEnabled {
                    barItem("AI", systemImage: AIIcon.systemImage) { openAI(quote: nil) }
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
                    .font(.title3)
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
                PanelHeader(title: "目录") { EmptyView() }
                TOCList(items: session.toc, current: session.chapter?.id) { entry in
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
            AnnotationSheet(
                toc: session.toc,
                bookmarks: session.bookmarks,
                highlights: session.highlights,
                kind: $annotationKind,
                isBookmarked: session.isBookmarked,
                canBookmark: session.canBookmark,
                progress: session.progress(of:),
                displayText: session.displayText,
                onToggleBookmark: session.toggleBookmark,
                onSelect: { annotation in
                    dismissPanels()
                    session.jump(to: annotation)
                },
                onDelete: { annotation in
                    session.deleteAnnotation(id: annotation.id)
                }
            )
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .presentationDetents([.medium, .large])
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        case .ai:
            AISheet(
                ai: ai,
                onSend: { text in
                    guard let snapshot = session.aiBookSnapshot() else { return }
                    ai.send(text, snapshot: snapshot)
                },
                onJumpToQuote: { quote in
                    dismissPanels()
                    session.jump(to: quote)
                }
            )
            .presentationDetents([.medium, .large], selection: $aiDetent)
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        case .note(let id):
            if let annotation = session.annotation(id: id) {
                NoteEditor(quote: session.displayText(annotation.text), note: annotation.note,
                           color: annotation.highlightColor) {
                    session.setNote($0, of: annotation)
                } onChangeColor: {
                    session.setColor($0, of: annotation)
                }
                .presentationDetents([.medium, .large])
            }
        case .style:
            StyleSheet(style: $settings.readerStyle, appearance: $settings.appearance,
                       transition: $settings.pageTransition, brightness: $settings.brightness,
                       showsStatus: $settings.showsStatus,
                       convertToSimplified: session.showsChineseConversion ? Binding(
                           get: { session.chineseConversion == .toSimplified },
                           set: { session.setChineseConversion($0 ? .toSimplified : nil, context: modelContext) }
                       ) : nil)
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
        aiDetent = .medium
        if toolbarVisible { tool = .ai }
        else { directPanel = .ai }
    }

    private func handle(_ gesture: ReaderGesture) {
        switch gesture {
        case .tap(let x):
            if highlightMenu != nil { highlightMenu = nil }
            else if toolbarExposed { toolbarVisible = false }
            else if x < Self.edge { session.turner?.turn(settings.tapLeftToTurnNext ? .next : .prev) }
            else if x > 1 - Self.edge { session.turner?.turn(.next) }
            else if navigatingSearch { closeSearch() }
            else if tool == .style { tool = nil }
            else { toolbarVisible = true }
        case .turn(let direction):
            highlightMenu = nil
            session.turner?.turn(direction)
        case .highlight(let hit):
            if navigatingSearch { closeSearch(); return }
            if toolbarExposed { toolbarVisible = false; return }
            highlightMenu = highlightMenu?.id == hit.id ? nil : hit
        }
    }

    private func perform(_ action: AnnotationAction) {
        session.perform(action) { id, _ in directPanel = .note(id) }
    }

    private func clearSelectionMenu() {
        pendingSelectionRect = nil
        selectionRect = nil
    }

    private func copySelection(from reader: Reader) {
        Task {
            guard let selection = await reader.takeSelection() else { return }
            UIPasteboard.general.string = session.displayText(selection.text)
        }
    }
}

private struct PanelHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                trailing
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
        }
    }
}

private struct AnnotationSheet: View {
    let toc: [TOCItem]
    let bookmarks: [Annotation]
    let highlights: [Annotation]
    @Binding var kind: Annotation.Kind
    let isBookmarked: Bool
    let canBookmark: Bool
    let progress: (Annotation) -> Double?
    var displayText: (String) -> String = { $0 }
    let onToggleBookmark: () -> Void
    let onSelect: (Annotation) -> Void
    let onDelete: (Annotation) -> Void

    @State private var colorFilter: HighlightColor?

    private var filteredHighlights: [Annotation] {
        guard let colorFilter else { return highlights }
        return highlights.filter { $0.highlightColor == colorFilter }
    }

    var body: some View {
        let annotations = kind == .bookmark ? bookmarks : filteredHighlights
        VStack(spacing: 0) {
            PanelHeader(title: "标注") {
                if kind == .bookmark {
                    Button(isBookmarked ? "移除书签" : "添加书签",
                           systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
                           action: onToggleBookmark)
                        .font(.subheadline)
                        .disabled(!canBookmark)
                }
            }
            Picker("标注", selection: $kind) {
                Text("书签").tag(Annotation.Kind.bookmark)
                Text("高亮与笔记").tag(Annotation.Kind.highlight)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if kind == .highlight, !highlights.isEmpty {
                HighlightColorFilterBar(selection: $colorFilter)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            AnnotationList(kind: kind,
                           sections: AnnotationSections(toc: toc).sections(for: annotations),
                           isFiltered: kind == .highlight && !highlights.isEmpty && colorFilter != nil,
                           progress: progress,
                           displayText: displayText,
                           onSelect: onSelect,
                           onDelete: onDelete)
        }
        .dropdownHost(background: ChromeStyle(background: Settings.shared.readerStyle.background, level: .card)) { (id: String) in
            if let annotation = annotations.first(where: { $0.id == id }) {
                let title = kind == .bookmark ? "移除书签" : annotation.note.isEmpty ? "移除高亮" : "移除高亮与笔记"
                DropdownRow(title: title, systemImage: "trash", role: .destructive) {
                    onDelete(annotation)
                }
            }
        }
        .onChange(of: highlights.isEmpty) { _, isEmpty in
            if isEmpty { colorFilter = nil }
        }
    }
}

private struct HighlightFloatingBar<Actions: View>: View {
    let rect: CGRect
    let selection: HighlightColor?
    let background: BackgroundColor
    let onSelectColor: (HighlightColor) -> Void
    @ViewBuilder let actions: Actions

    var body: some View {
        HighlightAnchorLayout(rect: rect, topEdge: max(CGFloat(ReaderLayout.marginTop), 56)) {
            HStack(spacing: 12) {
                HighlightColorDots(selection: selection, size: 18, spacing: 10, onSelect: onSelectColor)

                Divider().frame(height: 18)

                actions
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .barBackground(in: .capsule, background: background)
        }
        .ignoresSafeArea()
    }
}

private struct OverlayActionButton: View {
    let title: String
    let systemImage: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            let icon = Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
            Group {
                if role == .destructive {
                    icon.foregroundStyle(.red)
                } else {
                    icon.foregroundStyle(.primary)
                }
            }
            .frame(width: 28, height: 32)
            .contentShape(.rect)
        }
        .accessibilityLabel(title)
    }
}

private struct HighlightActionOverlay: View {
    let rect: CGRect
    let color: HighlightColor
    let hasNote: Bool
    let background: BackgroundColor
    let onSelectColor: (HighlightColor) -> Void
    let onNote: () -> Void
    let onCopy: () -> Void
    let onAskAI: (() -> Void)?
    let onDelete: () -> Void

    var body: some View {
        HighlightFloatingBar(rect: rect, selection: color, background: background, onSelectColor: onSelectColor) {
            OverlayActionButton(title: hasNote ? "编辑笔记" : "添加笔记",
                                systemImage: hasNote ? "text.bubble" : "square.and.pencil",
                                action: onNote)
            OverlayActionButton(title: "拷贝", systemImage: "doc.on.doc", action: onCopy)
            if let onAskAI {
                OverlayActionButton(title: "问 AI", systemImage: AIIcon.systemImage, action: onAskAI)
            }
            OverlayActionButton(title: hasNote ? "移除高亮与笔记" : "移除高亮",
                                systemImage: "trash",
                                role: .destructive,
                                action: onDelete)
        }
    }
}

private struct SelectionActionOverlay: View {
    let rect: CGRect
    let background: BackgroundColor
    let onHighlight: (HighlightColor) -> Void
    let onNote: () -> Void
    let onCopy: () -> Void
    let onAskAI: (() -> Void)?

    var body: some View {
        HighlightFloatingBar(rect: rect, selection: nil, background: background, onSelectColor: onHighlight) {
            OverlayActionButton(title: "笔记", systemImage: "square.and.pencil", action: onNote)
            OverlayActionButton(title: "拷贝", systemImage: "doc.on.doc", action: onCopy)
            if let onAskAI {
                OverlayActionButton(title: "问 AI", systemImage: AIIcon.systemImage, action: onAskAI)
            }
        }
    }
}

private struct HighlightAnchorLayout: Layout {
    let rect: CGRect
    let topEdge: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(.unspecified)
        let halfW = size.width / 2
        let halfH = size.height / 2
        let minX = bounds.minX + halfW + 12
        let maxX = max(minX, bounds.maxX - halfW - 12)
        let x = min(max(bounds.minX + rect.midX, minX), maxX)
        let aboveY = bounds.minY + rect.minY - halfH - 10
        let belowY = bounds.minY + rect.maxY + halfH + 10
        let y = aboveY - halfH >= bounds.minY + topEdge + 8
            ? aboveY
            : min(belowY, bounds.maxY - halfH - 12)
        subview.place(at: CGPoint(x: x, y: y), anchor: .center, proposal: ProposedViewSize(size))
    }
}

private extension View {
    func barBackground(in shape: some Shape, background: BackgroundColor) -> some View {
        self.background(ChromeStyle(background: background, level: .card), in: shape)
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }
}
