import SwiftData
import SwiftUI

struct ReaderScreen: View {
    private static let edge = 0.3

    private enum Panel: Identifiable, Hashable {
        case toc, annotations, ai, style, settings
        case note(String)
        var id: Self { self }
    }

    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @State private var chromeVisible = false
    @State private var showsJumpBar = false
    @State private var showsReturnToAI = false
    @State private var panel: Panel?
    @State private var highlightMenu: HighlightHit?
    @State private var selectionRect: CGRect?
    @State private var pendingSelectionRect: CGRect?
    @State private var annotationKind = Annotation.Kind.bookmark
    @State private var dismissal = Dismissal()
    @State private var ai = AISession()
    @State private var aiDetent: PresentationDetent = .large
    @Environment(\.scenePhase) private var scenePhase

    private var jumpBarVisible: Bool {
        (chromeVisible || showsJumpBar) && (session.history.canGoBack || session.history.canGoForward)
    }

    private var returnToAIVisible: Bool {
        showsReturnToAI && !chromeVisible && panel == nil && settings.aiEnabled
    }

    private var bookmarkHidden: Bool {
        chromeVisible || panel == .settings || returnToAIVisible
    }

    var body: some View {
        if let reader = session.reader, let turner = session.turner {
            ReaderView(reader: reader, pages: turner.pages)
                .gesture(dismissal.gesture(for: reader.webView,
                                           shouldBegin: {
                                               session.publicationNote == nil && panel == nil &&
                                               highlightMenu == nil && selectionRect == nil && !reader.selecting
                                           },
                                           onClose: session.close))
                .overlay {
                    PageDecor(chapter: (chromeVisible || jumpBarVisible || returnToAIVisible) ? nil : session.chapter, page: session.page, bookmarkHidden: bookmarkHidden)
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
                .overlay {
                    if chromeVisible {
                        chrome.transition(.opacity)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if jumpBarVisible {
                        historyControls
                            .padding(.horizontal, 20)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if returnToAIVisible {
                        returnToAIButton
                            .padding(.horizontal, 20)
                            .transition(.opacity)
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
                .overlay { dimmer }
                .animation(.easeInOut(duration: 0.2), value: chromeVisible)
                .animation(.easeInOut(duration: 0.2), value: jumpBarVisible)
                .animation(.easeInOut(duration: 0.2), value: returnToAIVisible)
                .animation(.easeOut(duration: 0.16), value: highlightMenu)
                .animation(.easeOut(duration: 0.16), value: selectionRect != nil)
                .background {
                    settings.readerStyle.background.swatch(for: colorScheme)
                        .ignoresSafeArea()
                }
                .mask { ConcentricRectangle().ignoresSafeArea() }
                .opacity(dismissal.isActive ? 0 : 1)
                .presentationBackground(.clear)
                .statusBarHidden(!chromeVisible)
                .sheet(item: $panel) { item in
                    sheet(item, reader: reader)
                        .presentationBackground(ChromeStyle(background: settings.readerStyle.background, level: .panel))
                        .overlay { dimmer }
                }
                .onAppear {
                    reader.onGesture = { handle($0) }
                    reader.onAnnotationAction = { perform($0) }
                    reader.onTurn = {
                        chromeVisible = false
                        showsJumpBar = false
                        showsReturnToAI = false
                        highlightMenu = nil
                        clearSelectionMenu()
                        panel = nil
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
                    ai.cancelAll()
                    reader.webView.onTouchChange = nil
                    reader.onSelectionRect = nil
                    UIDevice.current.isBatteryMonitoringEnabled = false
                }
                .onChange(of: settings.aiEnabled) { _, enabled in
                    if !enabled {
                        ai.cancelAll()
                        if panel == .ai {
                            panel = nil
                        }
                        showsReturnToAI = false
                    }
                }
                .onChange(of: session.jumpCount) {
                    if !chromeVisible, session.history.canGoBack {
                        showsJumpBar = true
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

    private var chrome: some View {
        VStack {
            Button { dismissal.close(in: session.reader?.webView.window, onClose: session.close) } label: {
                Label("关闭", systemImage: "chevron.down")
                    .labelStyle(.iconOnly)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 64, height: CGFloat(ReaderLayout.marginTop))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                settingsButton
            }

            Spacer()

            bottomBar
        }
        .padding(.horizontal, 20)
    }

    private var settingsButton: some View {
        Button {
            chromeVisible = false
            panel = .settings
        } label: {
            Label("设置", systemImage: "gearshape")
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .frame(width: 36, height: CGFloat(ReaderLayout.marginTop))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var historyControls: some View {
        HStack(spacing: 4) {
            historyButton("后退", systemImage: "arrow.uturn.backward",
                          enabled: session.history.canGoBack, action: session.goBack)
            historyButton("前进", systemImage: "arrow.uturn.forward",
                          enabled: session.history.canGoForward, action: session.goForward)
        }
        .buttonStyle(.plain)
    }

    private var returnToAIButton: some View {
        Button {
            showsReturnToAI = false
            openAI(quote: nil)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: AIIcon.systemImage)
                    .font(.caption.weight(.semibold))
                Text("返回 AI")
                    .font(.footnote.weight(.medium))
            }
            .foregroundStyle(.secondary)
            .frame(height: CGFloat(ReaderLayout.marginTop))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func historyButton(_ title: String, systemImage: String,
                               enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .foregroundStyle(enabled ? .secondary : .quaternary)
                .frame(width: 36, height: CGFloat(ReaderLayout.marginTop))
                .contentShape(.rect)
        }
        .disabled(!enabled)
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            barItem("目录", systemImage: "list.bullet") { panel = .toc }
            Divider().frame(height: 20)
            barItem("标注", systemImage: "highlighter") { panel = .annotations }
            Divider().frame(height: 20)
            barItem("样式", systemImage: "textformat") {
                chromeVisible = false
                panel = .style
            }
            if settings.aiEnabled {
                Divider().frame(height: 20)
                barItem("AI", systemImage: AIIcon.systemImage) {
                    chromeVisible = false
                    openAI(quote: nil)
                }
            }
        }
        .buttonStyle(.plain)
        .barBackground(in: .capsule, background: settings.readerStyle.background)
    }

    private func barItem(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .environment(\.locale, Locale(identifier: "en"))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(.rect)
        }
    }

    private var dimmer: some View {
        Color.black.opacity(1 - pow(settings.brightness, 1 / 2.2))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func sheet(_ item: Panel, reader: Reader) -> some View {
        switch item {
        case .toc:
            VStack(spacing: 0) {
                PanelHeader(title: "目录") { EmptyView() }
                TOCList(items: session.toc, current: session.chapter?.id) { entry in
                    panel = nil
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
                    panel = nil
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
                    panel = nil
                    showsReturnToAI = true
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
        showsReturnToAI = false
        aiDetent = .large
        panel = .ai
    }

    private func handle(_ gesture: ReaderGesture) {
        switch gesture {
        case .tap(let x):
            if highlightMenu != nil { highlightMenu = nil }
            else if chromeVisible { chromeVisible = false; showsJumpBar = false; showsReturnToAI = false }
            else if x < Self.edge { session.turner?.turn(settings.tapLeftToTurnNext ? .next : .prev) }
            else if x > 1 - Self.edge { session.turner?.turn(.next) }
            else if panel != nil { panel = nil; chromeVisible = true; showsJumpBar = false; showsReturnToAI = false }
            else { chromeVisible = true; showsJumpBar = false }
        case .turn(let direction):
            highlightMenu = nil
            session.turner?.turn(direction)
        case .highlight(let hit):
            if chromeVisible { chromeVisible = false; return }
            highlightMenu = highlightMenu?.id == hit.id ? nil : hit
        }
    }

    private func perform(_ action: AnnotationAction) {
        session.perform(action) { id, _ in panel = .note(id) }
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
