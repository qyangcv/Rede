import AppKit
import SwiftUI

struct AIComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var isFocused: Bool
    let placeholder: String
    let fontSize: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let focusTrigger: Int
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.focusRingType = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = ComposerNSTextView()
        textView.focusRingType = .none
        textView.delegate = context.coordinator
        textView.placeholderText = placeholder
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = AIFont.nsFont(size: fontSize)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.string = text
        textView.onSubmit = { context.coordinator.parent.onSubmit() }
        textView.onFocusChange = { focused in
            DispatchQueue.main.async {
                if context.coordinator.parent.isFocused != focused {
                    context.coordinator.parent.isFocused = focused
                }
            }
        }
        textView.onLayoutChange = { [weak textView] in
            guard let textView else { return }
            context.coordinator.recalculateHeight(for: textView)
        }

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.lastFocusTrigger = focusTrigger

        DispatchQueue.main.async {
            context.coordinator.recalculateHeight(for: textView)
        }

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }

        var needsHeightUpdate = false

        if textView.placeholderText != placeholder {
            textView.placeholderText = placeholder
            textView.needsDisplay = true
        }

        if abs((textView.font?.pointSize ?? 0) - fontSize) > 0.1 {
            textView.font = AIFont.nsFont(size: fontSize)
            textView.needsDisplay = true
            needsHeightUpdate = true
        }

        if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
            textView.needsDisplay = true
            needsHeightUpdate = true
        }

        if needsHeightUpdate {
            context.coordinator.recalculateHeight(for: textView)
        }

        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AIComposerTextView
        weak var textView: ComposerNSTextView?
        var lastFocusTrigger = 0

        init(parent: AIComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? ComposerNSTextView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
            textView.needsDisplay = true
            recalculateHeight(for: textView)
        }

        func recalculateHeight(for textView: ComposerNSTextView) {
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return }
            let width = textView.bounds.width
            guard width > 0 else { return }
            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height + textView.textContainerInset.height * 2
            let clamped = min(max(ceil(usedHeight), parent.minHeight), parent.maxHeight)
            if abs(parent.height - clamped) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.height = clamped
                }
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var placeholderText = ""
    var onSubmit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onLayoutChange: (() -> Void)?

    private var lastWidth: CGFloat = 0

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastWidth) > 0.5 {
            lastWidth = newSize.width
            onLayoutChange?()
        }
    }

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        if isReturnKey(event), !hasMarkedText() {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers.contains(.command) {
                insertNewlineIgnoringFieldEditor(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isReturnKey(event) {
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers.isEmpty {
                onSubmit?()
            } else {
                insertNewlineIgnoringFieldEditor(nil)
            }
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholderText.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.placeholderTextColor
        ]
        let origin = textContainerOrigin
        placeholderText.draw(at: NSPoint(x: origin.x, y: origin.y), withAttributes: attributes)
    }

    private func isReturnKey(_ event: NSEvent) -> Bool {
        event.keyCode == 36 || event.keyCode == 76
    }
}
