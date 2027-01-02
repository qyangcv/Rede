import SwiftUI

struct TouchReaderPage: View {
    let reader: Reader
    let turner: any PageTurner
    let dismissal: Dismissal
    let showsChapter: Bool
    var showsFooter = true
    var chapterLeadingInset: CGFloat = 0
    let allowsPullDown: Bool
    let onTap: (PageDirection?) -> Void
    let onHighlightTap: () -> Bool
    let onTurn: () -> Void
    let onNote: (String) -> Void
    let onAskAI: (AIQuoteAnchor?) -> Void
    var onSelection: () -> Void = {}

    @Environment(ReaderSession.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var highlightMenu: HighlightHit?
    @State private var selectionRect: CGRect?
    @State private var pendingSelectionRect: CGRect?

    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }

    private var spreadCurl: PageCurl? {
        guard ReaderLayout.supportsPageLayout, session.pageViewport?.columns == 2,
              let curl = turner as? PageCurl, !curl.turning else { return nil }
        return curl
    }

    var body: some View {
        let spread = spreadCurl
        ReaderView(reader: reader, pages: turner.pages)
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .gesture(dismissal.gesture(for: reader.webView, shouldBegin: {
                allowsPullDown && session.publicationNote == nil && highlightMenu == nil &&
                    selectionRect == nil && !reader.selecting
            }, onDismiss: {
                dismissal.close(in: reader.webView, onClose: session.close)
            }))
            .overlay {
                if let spread {
                    PadCurlView(curl: spread)
                        .id(ObjectIdentifier(spread))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                } else if !turner.coversDecor {
                    turner.layer
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                PageDecor(chapter: showsChapter ? session.chapter : nil, page: session.page,
                          showsFooter: showsFooter, chapterLeadingInset: chapterLeadingInset)
            }
            .overlay {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    PadMarginNotes { id in
                        highlightMenu = nil
                        onNote(id)
                    }
                    .opacity(turner.isTransitioning ? 0 : 1)
                    .allowsHitTesting(!turner.isTransitioning)
                    .animation(.easeOut(duration: 0.12), value: turner.isTransitioning)
                }
            }
            .overlay {
                if spread == nil && turner.coversDecor {
                    turner.layer
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .background {
                if let pages = turner.pages {
                    PageRendererHost(pages: pages)
                        .id(ObjectIdentifier(pages))
                }
            }
            .overlay { selectionActions }
            .overlay {
                if let note = session.publicationNote {
                    PublicationNoteOverlay(note: note, insets: reader.webView.safeAreaInsets)
                        .id(note.id)
                        .ignoresSafeArea()
                }
            }
            .animation(.easeOut(duration: 0.16), value: highlightMenu)
            .animation(.easeOut(duration: 0.16), value: selectionRect != nil)
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea()
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                highlightMenu = nil
            }
            .onAppear(perform: connectReader)
            .onChange(of: ObjectIdentifier(turner)) { connectReader() }
            .onDisappear {
                reader.onGesture = nil
                reader.onAnnotationAction = nil
                reader.onJump = nil
                reader.onTurn = nil
                reader.webView.onTouchChange = nil
                reader.onSelectionRect = nil
            }
            .onChange(of: settings.pageTransition) { _, new in session.setTransition(new) }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active, settings.readerStyle.font == .songti, !ReaderFont.songti.isAvailable {
                    settings.readerStyle.font = .original
                }
                session.setForeground(phase == .active)
            }
    }

    private func connectReader() {
        reader.onGesture = handle
        reader.onAnnotationAction = perform
        reader.onJump = { _ in
            turner.cancelTurn()
            clearTextActions()
        }
        reader.onTurn = {
            clearTextActions()
            onTurn()
        }
        reader.webView.onTouchChange = { touching in
            guard pendingSelectionRect != nil || selectionRect != nil else { return }
            selectionRect = touching ? nil : pendingSelectionRect
        }
        reader.onSelectionRect = { rect in
            if rect != nil {
                if pendingSelectionRect == nil { onSelection() }
                highlightMenu = nil
            }
            pendingSelectionRect = rect
            selectionRect = reader.webView.isTouching ? nil : rect
        }
    }

    @ViewBuilder
    private var selectionActions: some View {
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
                onAskAI: aiConfig.isEnabled ? {
                    highlightMenu = nil
                    guard let quote = session.quoteFromHighlight(id: hit.id) else { return }
                    onAskAI(quote)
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
                    copySelection()
                },
                onAskAI: aiConfig.isEnabled ? {
                    clearSelectionMenu()
                    Task {
                        guard let quote = await session.quoteFromSelection() else { return }
                        onAskAI(quote)
                    }
                } : nil
            )
            .transition(.opacity)
        }
    }

    private func tapDirection(at x: Double) -> PageDirection? {
        let edge = 0.3
        if x < edge { return settings.tapLeftToTurnNext ? .next : .prev }
        if x > 1 - edge { return .next }
        return nil
    }

    private func handle(_ gesture: ReaderGesture) {
        switch gesture {
        case .tap(let x):
            if highlightMenu != nil { highlightMenu = nil }
            else { onTap(tapDirection(at: x)) }
        case .turn(let direction):
            highlightMenu = nil
            session.turner?.turn(direction)
        case .highlight(let hit):
            guard !onHighlightTap() else { return }
            highlightMenu = highlightMenu?.id == hit.id ? nil : hit
        }
    }

    private func perform(_ action: AnnotationAction) {
        session.perform(action) { id, _ in onNote(id) }
    }

    private func clearTextActions() {
        highlightMenu = nil
        clearSelectionMenu()
    }

    private func clearSelectionMenu() {
        pendingSelectionRect = nil
        selectionRect = nil
    }

    private func copySelection() {
        Task {
            guard let selection = await reader.takeSelection() else { return }
            UIPasteboard.general.string = selection.plainText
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
            if UIDevice.current.userInterfaceIdiom == .pad {
                let colors = HighlightColorDots(selection: selection, size: 20, spacing: 0,
                                                targetSize: 40, onSelect: onSelectColor)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        colors
                        Divider().frame(height: 20)
                        HStack(spacing: 0) { actions }
                    }
                    VStack(spacing: 0) {
                        colors
                        HStack(spacing: 4) { actions }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .barBackground(in: .rect(cornerRadius: 24), background: background)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        HighlightColorDots(selection: selection, size: 18, spacing: 0,
                                           targetWidth: 32, targetHeight: 40, onSelect: onSelectColor)
                        Divider().frame(height: 18)
                        HStack(spacing: 0) { actions }
                    }
                    VStack(spacing: 0) {
                        HighlightColorDots(selection: selection, size: 18, spacing: 0,
                                           targetSize: 44, onSelect: onSelectColor)
                        HStack(spacing: 4) { actions }
                            .environment(\.overlayActionExpanded, true)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .barBackground(in: .rect(cornerRadius: 24), background: background)
            }
        }
        .ignoresSafeArea()
    }
}

private extension EnvironmentValues {
    @Entry var overlayActionExpanded = false
}

private struct OverlayActionButton: View {
    let title: String
    let systemImage: String
    var role: ButtonRole? = nil
    let action: () -> Void

    @Environment(\.overlayActionExpanded) private var expanded

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        Button(role: role, action: action) {
            let icon = Image(systemName: systemImage)
                .mobileIcon(.panelAction)
            Group {
                if role == .destructive {
                    icon.foregroundStyle(.red)
                } else {
                    icon.foregroundStyle(.primary)
                }
            }
            .frame(minWidth: isPad || expanded ? 44 : 36,
                   minHeight: isPad || expanded ? 44 : 40)
            .contentShape(.rect)
            .hoverEffect(.highlight)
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
                                systemImage: hasNote ? "note.text" : "note.text.badge.plus",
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
            OverlayActionButton(title: "笔记", systemImage: "note.text.badge.plus", action: onNote)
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
        let size = subview.sizeThatFits(.init(width: max(0, bounds.width - 24), height: nil))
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
