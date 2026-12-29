import AppKit
import Observation
import SwiftData
import SwiftUI

enum ReaderCompanion {
    case ai, essay
}

@Observable
final class ReaderCompanionState {
    var isPresented: Bool
    var active: ReaderCompanion = .ai
    var outgoingPage: NSImage?
    var isResizing = false
    var panelWidth: CGFloat
    var containerWidth: CGFloat = 0
    let ai = AISession()
    let essay = EssaySession()

    init() {
        isPresented = AIConfig.shared.isEnabled && Settings.shared.aiPanelOpen
        panelWidth = CGFloat(Settings.shared.aiPanelWidth)
    }

    func maxWidth(screenWidth: CGFloat) -> CGFloat {
        let halfScreen = screenWidth > 0 ? screenWidth * 0.5 : (NSScreen.main?.frame.width ?? 1440) * 0.5
        guard containerWidth > 0 else { return max(300, halfScreen) }
        return max(300, min(halfScreen, containerWidth - 320))
    }

    func effectiveWidth(screenWidth: CGFloat) -> CGFloat {
        min(max(panelWidth, 300), maxWidth(screenWidth: screenWidth))
    }

    func inset(screenWidth: CGFloat) -> CGFloat {
        isPresented ? effectiveWidth(screenWidth: screenWidth) + 2 : 0
    }

    var isPanelVisible: Bool {
        outgoingPage == nil ? isPresented : !isPresented
    }

    var aiPresented: Bool {
        isPresented && active == .ai
    }

    var essayPresented: Bool {
        isPresented && active == .essay
    }

    func updateContainerWidth(_ width: CGFloat) {
        containerWidth = width
        outgoingPage = nil
    }

    func handleViewportWidth(_ width: Double?, webViewWidth: CGFloat) {
        guard outgoingPage != nil, let width,
              abs(CGFloat(width) - webViewWidth) < 1 else { return }
        outgoingPage = nil
    }

    func bindAIIfNeeded(in session: ReaderSession) {
        guard let book = session.book else { return }
        let context = book.modelContext ?? ModelContainer.library.mainContext
        ai.bind(book: book, context: context)
    }

    func toggleAI(in session: ReaderSession, reduceMotion: Bool) {
        if aiPresented {
            close(in: session, reduceMotion: reduceMotion)
        } else {
            showAI(quote: nil, in: session, reduceMotion: reduceMotion)
        }
    }

    func toggleEssay(in session: ReaderSession, reduceMotion: Bool) {
        if essayPresented {
            close(in: session, reduceMotion: reduceMotion)
        } else {
            showEssay(in: session, reduceMotion: reduceMotion)
        }
    }

    func showEssay(in session: ReaderSession, reduceMotion: Bool) {
        guard Settings.shared.essayEnabled, let book = session.book else { return }
        let context = book.modelContext ?? ModelContainer.library.mainContext
        essay.prepare(bookID: book.id, context: context)
        Settings.shared.aiPanelOpen = false
        active = .essay
        setPresented(true, in: session, reduceMotion: reduceMotion)
    }

    func showAI(quote: AIQuoteAnchor?, in session: ReaderSession, reduceMotion: Bool) {
        guard session.book != nil else { return }
        if essayPresented {
            essay.close()
        }
        bindAIIfNeeded(in: session)
        if let quote {
            ai.attachQuote(quote)
        }
        Settings.shared.aiPanelOpen = true
        active = .ai
        setPresented(true, in: session, reduceMotion: reduceMotion)
    }

    func close(persist: Bool = true, in session: ReaderSession, reduceMotion: Bool) {
        if persist {
            Settings.shared.aiPanelOpen = false
        }
        isResizing = false
        setPresented(false, in: session, reduceMotion: reduceMotion)
    }

    func handleAIEnabledChange(_ enabled: Bool, in session: ReaderSession, reduceMotion: Bool) {
        guard !enabled else { return }
        ai.cancelAll()
        if aiPresented {
            close(persist: false, in: session, reduceMotion: reduceMotion)
        }
    }

    func handleEssayEnabledChange(_ enabled: Bool, in session: ReaderSession, reduceMotion: Bool) {
        guard !enabled else { return }
        if essayPresented {
            essay.close()
            close(persist: false, in: session, reduceMotion: reduceMotion)
        }
    }

    func detach() {
        ai.cancelAll()
        essay.close()
    }

    private func setPresented(_ presented: Bool, in session: ReaderSession, reduceMotion: Bool) {
        guard isPresented != presented else { return }
        if !reduceMotion, outgoingPage == nil,
           let reader = session.reader,
           let page = session.turner?.pages?.anchor,
           page.position == reader.position, page.image.size == reader.webView.bounds.size {
            outgoingPage = page.image
        } else {
            outgoingPage = nil
        }
        isPresented = presented
    }
}

struct ReaderCompanionOverlay: View {
    @Bindable var companion: ReaderCompanionState
    let screenWidth: CGFloat

    @Environment(ReaderSession.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settings: Settings { .shared }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    var body: some View {
        let effectiveWidth = companion.effectiveWidth(screenWidth: screenWidth)
        ZStack {
            if companion.isPanelVisible {
                panelContent(effectiveWidth: effectiveWidth)
                    .transition(.move(edge: .trailing))
            }
        }
        .frame(width: effectiveWidth + 2)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(companion.isPresented && companion.isPanelVisible)
        .animation(panelAnimation, value: companion.isPanelVisible)
    }

    private func panelContent(effectiveWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            SplitDivider(
                width: $companion.panelWidth,
                isDragging: $companion.isResizing,
                minWidth: 300,
                maxWidth: companion.maxWidth(screenWidth: screenWidth)
            ) { committed in
                Settings.shared.aiPanelWidth = Double(committed)
            }
            .zIndex(2)

            Group {
                switch companion.active {
                case .ai:
                    AIPanel(ai: companion.ai, onSend: { text in
                        guard let snapshot = session.aiBookSnapshot() else { return }
                        companion.ai.send(text, snapshot: snapshot)
                    }, onJumpToQuote: { quote in
                        session.jump(to: quote)
                    })
                case .essay:
                    if let book = session.book {
                        EssayPanel(bookID: book.id, session: companion.essay)
                            .modelContainer((book.modelContext ?? ModelContainer.library.mainContext).container)
                    }
                }
            }
            .frame(width: effectiveWidth)
            .frame(maxHeight: .infinity)
            .background {
                settings.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea(edges: .top)
            }
            .zIndex(1)
        }
    }
}

struct ReaderPageTransitionOverlay: View {
    let outgoingPage: NSImage?
    let containerWidth: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    private var settings: Settings { .shared }

    var body: some View {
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
}

struct ReaderCompanionToggles: View {
    let companion: ReaderCompanionState
    let screenWidth: CGFloat

    @Environment(ReaderSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.24)
    }

    var body: some View {
        let effectiveWidth = companion.effectiveWidth(screenWidth: screenWidth)
        let inset = companion.inset(screenWidth: screenWidth)
        HStack(spacing: 2) {
            if settings.essayEnabled {
                CompanionToggleButton(
                    systemImage: "pencil",
                    label: "随笔",
                    help: ("显示随笔（⌥⌘E）", "隐藏随笔（⌥⌘E）"),
                    isActive: companion.essayPresented
                ) {
                    companion.toggleEssay(in: session, reduceMotion: reduceMotion)
                }
            }
            if aiConfig.isEnabled {
                CompanionToggleButton(
                    systemImage: AIIcon.systemImage,
                    label: "AI",
                    help: ("显示 AI（⌥⌘B）", "隐藏 AI（⌥⌘B）"),
                    isActive: companion.aiPresented
                ) {
                    companion.toggleAI(in: session, reduceMotion: reduceMotion)
                }
            }
        }
        .padding(.trailing, 8)
        .padding(.bottom, ReaderLayout.pageNumberBottom - 6)
        .offset(x: inset - (companion.isPanelVisible ? effectiveWidth + 2 : 0))
        .animation(panelAnimation, value: companion.isPanelVisible)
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
