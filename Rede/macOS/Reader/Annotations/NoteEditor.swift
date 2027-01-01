import AppKit
import SwiftUI

struct EditingNote: Equatable {
    let id: String
    var anchor: CGRect
    var draft: String
}

enum NoteEditorSurface {
    case margin(MarginSide)
    case floating
}

struct NoteEditorMetrics {
    let textScale: CGFloat
    let controlScale: CGFloat

    static var current: Self {
        Self(fontScale: Settings.shared.readerStyle.fontScale)
    }

    init(fontScale: Int, availableWidth: CGFloat? = nil) {
        let raw = CGFloat(fontScale) / 100
        self.textScale = min(max(1 + (raw - 1) * 0.6, 0.92), 1.6)
        let control = min(max(1 + (raw - 1) * 0.25, 0.95), 1.2)
        if let availableWidth {
            self.controlScale = min(control, max(0.85, availableWidth / 170))
        } else {
            self.controlScale = control
        }
    }

    var fontSize: CGFloat { 12.5 * textScale }
    var lineSpacing: CGFloat { 3 * textScale }
    var editorHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize)
        let lineHeight = ceil(font.ascender - font.descender + font.leading) + lineSpacing
        return lineHeight * 6 + 2
    }
    var dotSize: CGFloat { 12 * controlScale }
    var dotSpacing: CGFloat { 6 * controlScale }
    var iconSize: CGFloat { 12 * controlScale }
    var floatingWidth: CGFloat { 260 * textScale }
    var marginPadding: CGFloat { 8 * controlScale }
    var floatingPadding: CGFloat { 10 * textScale }
}

struct NoteEditor: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var draft: String
    let color: HighlightColor
    let hasSavedNote: Bool
    let surface: NoteEditorSurface
    var availableWidth: CGFloat? = nil
    let onChangeColor: (HighlightColor) -> Void
    let onDelete: () -> Void
    let onCommit: () -> Void

    @State private var hasInput = false

    private var metrics: NoteEditorMetrics {
        NoteEditorMetrics(fontScale: Settings.shared.readerStyle.fontScale, availableWidth: availableWidth)
    }

    private var accentAlignment: Alignment {
        if case .margin(.leading) = surface {
            return .trailing
        }
        return .leading
    }

    private var deleteLabel: String {
        hasSavedNote || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "移除高亮与笔记"
            : "移除高亮"
    }

    var body: some View {
        let metrics = self.metrics
        VStack(alignment: .leading, spacing: 6 * metrics.controlScale) {
            ZStack(alignment: .topLeading) {
                if !hasInput {
                    Text("添加笔记")
                        .font(.system(size: metrics.fontSize))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                NoteEditorTextView(
                    text: $draft,
                    hasInput: $hasInput,
                    fontSize: metrics.fontSize,
                    lineSpacing: metrics.lineSpacing,
                    onCommit: onCommit
                )
                .frame(height: metrics.editorHeight)
            }
            HStack(spacing: 4 * metrics.controlScale) {
                HighlightColorDots(selection: color, size: metrics.dotSize, spacing: metrics.dotSpacing, onSelect: onChangeColor)

                Spacer(minLength: 4)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: metrics.iconSize, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help(deleteLabel)
                .accessibilityLabel(deleteLabel)

                Button(action: onCommit) {
                    Image(systemName: "checkmark")
                        .font(.system(size: metrics.iconSize, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("确认")
                .accessibilityLabel("确认")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(surfacePadding(metrics))
        .modifier(SurfaceModifier(surface: surface, scheme: scheme, width: metrics.floatingWidth))
        .overlay(alignment: accentAlignment) {
            Capsule()
                .fill(color.accent.opacity(0.85))
                .frame(width: 2)
                .padding(.vertical, surfacePadding(metrics))
        }
        .onAppear {
            hasInput = !draft.isEmpty
        }
    }

    private func surfacePadding(_ metrics: NoteEditorMetrics) -> CGFloat {
        switch surface {
        case .margin: metrics.marginPadding
        case .floating: metrics.floatingPadding
        }
    }
}

private struct SurfaceModifier: ViewModifier {
    let surface: NoteEditorSurface
    let scheme: ColorScheme
    let width: CGFloat

    func body(content: Content) -> some View {
        switch surface {
        case .margin:
            content
                .background(
                    Settings.shared.readerStyle.background.embeddedCardSwatch(for: scheme),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .shadow(color: .black.opacity(scheme == .dark ? 0.18 : 0.05), radius: 1.5, y: 0.5)
        case .floating:
            content
                .frame(width: width)
                .readerFloatingCard()
        }
    }
}

struct NoteEditorOverlay: View {
    let anchor: CGRect
    @Binding var draft: String
    let color: HighlightColor
    let hasSavedNote: Bool
    let onChangeColor: (HighlightColor) -> Void
    let onDelete: () -> Void
    let onCommit: () -> Void

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(.rect)
                .onTapGesture(perform: onCommit)

            NoteEditorLayout(anchor: anchor) {
                NoteEditor(
                    draft: $draft,
                    color: color,
                    hasSavedNote: hasSavedNote,
                    surface: .floating,
                    onChangeColor: onChangeColor,
                    onDelete: onDelete,
                    onCommit: onCommit
                )
            }
        }
    }
}

private struct NoteEditorLayout: Layout {
    let anchor: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let area = CGRect(
            x: bounds.minX + 16,
            y: bounds.minY + 48,
            width: max(0, bounds.width - 32),
            height: max(0, bounds.height - 64)
        )
        let cardSize = card.sizeThatFits(.unspecified)
        let width = min(cardSize.width, area.width)
        let height = min(cardSize.height, area.height)
        let above = max(0, anchor.minY - area.minY - 10)
        let below = max(0, area.maxY - anchor.maxY - 10)
        let x = min(max(area.minX, anchor.midX - width / 2), area.maxX - width)
        let rawY = below >= height || below >= above ? anchor.maxY + 10 : anchor.minY - 10 - height
        let y = min(max(area.minY, rawY), area.maxY - height)
        card.place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: height))
    }
}

struct NoteEditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var hasInput: Bool
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let onCommit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.focusRingType = .none
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = EditorTextView()
        textView.focusRingType = .none
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0

        applyTypography(to: textView)
        textView.string = text
        textView.onMarkedTextChange = { [weak coordinator = context.coordinator] hasMarked in
            coordinator?.updateInputState(hasMarked: hasMarked)
        }
        textView.onCancel = onCommit

        scrollView.documentView = textView
        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? EditorTextView else { return }
        textView.onCancel = onCommit
        applyTypography(to: textView)
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
            hasInput = !text.isEmpty
        }
    }

    private func applyTypography(to textView: EditorTextView) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let font = NSFont.systemFont(ofSize: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ]
        textView.typingAttributes = attributes
        textView.defaultParagraphStyle = style
        textView.font = font
        textView.textColor = .labelColor
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.isDismantled = true
    }

    final class EditorTextView: NSTextView {
        var onMarkedTextChange: ((Bool) -> Void)?
        var onCancel: (() -> Void)?

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            onMarkedTextChange?(hasMarkedText())
        }

        override func unmarkText() {
            super.unmarkText()
            onMarkedTextChange?(hasMarkedText())
        }

        override func cancelOperation(_ sender: Any?) {
            onCancel?()
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76 {
                onCancel?()
                return
            }
            super.keyDown(with: event)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditorTextView
        var isDismantled = false
        private var hasMarked = false

        init(_ parent: NoteEditorTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            hasMarked = textView.hasMarkedText()
            parent.text = textView.string
            parent.hasInput = !textView.string.isEmpty || hasMarked
        }

        func textDidEndEditing(_ notification: Notification) {
            guard !isDismantled, (notification.object as? NSView)?.window != nil else { return }
            parent.onCommit()
        }

        func updateInputState(hasMarked: Bool) {
            self.hasMarked = hasMarked
            let active = !parent.text.isEmpty || hasMarked
            if parent.hasInput != active {
                parent.hasInput = active
            }
        }
    }
}
