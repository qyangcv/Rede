import SwiftUI
import Textual

enum AIChatEntry: Identifiable {
    case persisted(AIMessage)
    case streaming(AISession.Draft)

    var id: String {
        switch self {
        case .persisted(let message): message.id
        case .streaming(let draft): draft.id
        }
    }
}

struct AIChatTypography {
    let body: CGFloat

    var secondary: CGFloat { max(12, body - 2) }
    var reasoning: CGFloat { max(12, body - 2.5) }
    var caption: CGFloat { max(11, body - 3.5) }
    var captionIcon: CGFloat { max(9.5, caption - 1.5) }
}

struct AIMessageRow: View {
    let entry: AIChatEntry
    let typography: AIChatTypography
    let resolveChapterTitle: (Int, Int) -> String?
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    var body: some View {
        switch entry {
        case .persisted(let message) where message.role == .user:
            AIUserMessageBubble(
                message: message,
                typography: typography,
                resolveChapterTitle: resolveChapterTitle,
                onJumpToQuote: onJumpToQuote
            )
        default:
            AIAssistantMessageBubble(entry: entry, typography: typography)
        }
    }
}

private struct AIUserMessageBubble: View {
    let message: AIMessage
    let typography: AIChatTypography
    let resolveChapterTitle: (Int, Int) -> String?
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let quote = message.quoteAnchor(chapterTitle: resolveChapterTitle) {
                AIQuoteCard(quote: quote, typography: typography, onTap: { onJumpToQuote(quote) }, onClear: nil)
            }
            Text(message.content)
                .font(.system(size: typography.body))
                .lineSpacing(typography.body * 0.3)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct AIAssistantMessageBubble: View {
    let entry: AIChatEntry
    let typography: AIChatTypography

    @State private var showReasoning = false
    #if os(macOS)
    @State private var hoveringReasoning = false
    #endif

    private var isStreaming: Bool {
        if case .streaming = entry { return true }
        return false
    }

    private var reasoning: String? {
        switch entry {
        case .persisted(let message):
            guard let reasoning = message.reasoning, !reasoning.isEmpty else { return nil }
            return reasoning
        case .streaming(let draft):
            return draft.reasoning.isEmpty ? nil : draft.reasoning
        }
    }

    private var content: String {
        switch entry {
        case .persisted(let message): message.content
        case .streaming(let draft): draft.content
        }
    }

    private var isIncomplete: Bool {
        if case .persisted(let message) = entry {
            return message.status == .incomplete
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isStreaming, content.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    AIThinkingLabel(fontSize: typography.reasoning)
                    if let reasoning {
                        AIReasoningWindow(
                            text: reasoning,
                            fontSize: typography.reasoning,
                            autoFollow: true
                        )
                    }
                }
            } else if let reasoning {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showReasoning.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: typography.reasoning * 0.78, weight: .semibold))
                                .symbolRenderingMode(.monochrome)
                                .rotationEffect(.degrees(showReasoning ? 90 : 0))
                            Text("思考过程")
                                .font(.system(size: typography.reasoning, weight: .medium))
                        }
                        #if os(macOS)
                        .foregroundStyle(hoveringReasoning ? .primary : .secondary)
                        #else
                        .foregroundStyle(.secondary)
                        #endif
                        .contentShape(.rect)
                        #if os(iOS)
                        .hoverEffect(.highlight)
                        #endif
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .onHover { hoveringReasoning = $0 }
                    #endif

                    if showReasoning {
                        AIReasoningWindow(
                            text: reasoning,
                            fontSize: typography.reasoning,
                            autoFollow: isStreaming
                        )
                        .transition(.opacity)
                    }
                }
            }

            if !content.isEmpty {
                AIMarkdownContent(markdown: content, fontSize: typography.body)
            }

            if isIncomplete {
                Text("已停止生成")
                    .font(.system(size: typography.caption))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AIThinkingLabel: View {
    let fontSize: CGFloat

    @State private var startDate = Date.now

    var body: some View {
        TimelineView(.periodic(from: startDate, by: 0.4)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))
            let dotCount = (Int((elapsed / 0.4).rounded()) + 1) % 4
            HStack(spacing: 4) {
                Image(systemName: AIIcon.systemImage)
                    .font(.system(size: fontSize * 0.85, weight: .medium))
                    .symbolEffect(.pulse, isActive: true)
                HStack(spacing: 0) {
                    Text("思考中")
                    ForEach(0..<3, id: \.self) { index in
                        Text(".")
                            .opacity(index < dotCount ? 1 : 0)
                    }
                }
                .font(.system(size: fontSize, weight: .medium))
                .animation(.easeInOut(duration: 0.2), value: dotCount)
            }
            .foregroundStyle(.secondary)
        }
    }
}

private struct AIReasoningWindow: View {
    let text: String
    let fontSize: CGFloat
    let autoFollow: Bool

    @State private var contentHeight: CGFloat = 0
    @State private var scroll = AIChatScroll()

    private let maxWindowHeight: CGFloat = 180

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AIReasoningParagraphs(text: text, fontSize: fontSize)
                    Color.clear
                        .frame(height: 1)
                        .id("reasoning-end")
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    contentHeight = height
                }
            }
            .frame(height: contentHeight > 0 ? min(contentHeight, maxWindowHeight) : nil)
            .frame(maxHeight: maxWindowHeight)
            .modifier(AIChatScrollTracking(scroll: $scroll, threshold: 24))
            .onChange(of: text.count) {
                guard autoFollow, scroll.shouldFollow else { return }
                proxy.scrollTo("reasoning-end", anchor: .bottom)
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 2)
        }
    }
}

private struct AIReasoningParagraphs: View {
    let text: String
    let fontSize: CGFloat

    private var paragraphs: [String] {
        text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font(.system(size: fontSize))
                    .lineSpacing(fontSize * 0.3)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct AIQuoteCard: View {
    let quote: AIQuoteAnchor
    let typography: AIChatTypography
    let onTap: () -> Void
    let onClear: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(quote.chapterTitle ?? "第 \(quote.chapter + 1) 章")
                            .font(.system(size: typography.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "arrow.uturn.left")
                            .font(.system(size: typography.captionIcon))
                            .foregroundStyle(.tertiary)
                    }
                    Text(quote.text)
                        .font(.system(size: typography.secondary))
                        .lineSpacing(typography.secondary * 0.25)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 2.5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if let onClear {
                Button(action: onClear) {
                    #if os(macOS)
                    Image(systemName: "xmark.circle.fill")
                        .macIcon(.inlineMeta)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                    #else
                    Image(systemName: "xmark.circle.fill")
                        .mobileIcon(.compactAction)
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                        .hoverEffect(.highlight)
                    #endif
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct AIMarkdownContent: View {
    let markdown: String
    let fontSize: CGFloat

    var body: some View {
        StructuredText(markdown: markdown)
            .font(.system(size: fontSize))
            .textual.headingStyle(AIHeadingStyle())
            .textual.paragraphStyle(AIParagraphStyle())
            .textual.tableStyle(.overflow)
            .textual.tableCellStyle(AITableCellStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .textual.textSelection(.enabled)
    }
}

private struct AIParagraphStyle: StructuredText.ParagraphStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textual.lineSpacing(.fontScaled(0.38))
            .textual.blockSpacing(.fontScaled(top: 0.75))
    }
}

private struct AIHeadingStyle: StructuredText.HeadingStyle {
    private static let fontScales: [CGFloat] = [1.32, 1.20, 1.10, 1.04, 1.0, 1.0]
    private static let lineSpacings: [CGFloat] = [0.24, 0.26, 0.28, 0.3, 0.3, 0.3]
    private static let topSpacings: [CGFloat] = [1.1, 1.0, 0.9, 0.8, 0.7, 0.7]

    func makeBody(configuration: Configuration) -> some View {
        let level = min(max(configuration.headingLevel, 1), 6)
        let index = level - 1

        configuration.label
            .textual.fontScale(Self.fontScales[index])
            .textual.lineSpacing(.fontScaled(Self.lineSpacings[index]))
            .textual.blockSpacing(.fontScaled(top: Self.topSpacings[index], bottom: 0.4))
            .fontWeight(.semibold)
            .foregroundStyle(level == 6 ? .secondary : .primary)
    }
}

private struct AITableCellStyle: StructuredText.TableCellStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(configuration.row == 0 ? .semibold : .regular)
            .textual.lineSpacing(.fontScaled(0.28))
            .textual.padding(.fontScaled(0.45))
    }
}
