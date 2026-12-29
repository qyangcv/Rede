import AppKit
import SwiftUI

struct EssayTextView: NSViewRepresentable {
    let draft: EssayDraft
    let fontSize: CGFloat
    let ink: NSColor

    func makeCoordinator() -> Coordinator {
        Coordinator()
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

        let textView = EssayNSTextView()
        textView.focusRingType = .none
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        textView.isRichText = true
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]

        textView.typography = EssayTypography(fontSize: fontSize, ink: ink)
        textView.string = draft.text
        textView.restyle()
        textView.attach(draft)

        scrollView.documentView = textView
        context.coordinator.textView = textView

        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        let typography = EssayTypography(fontSize: fontSize, ink: ink)
        if textView.typography != typography {
            textView.typography = typography
            textView.restyle()
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.textView?.detach()
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        weak var textView: EssayNSTextView?

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? EssayNSTextView, !textView.hasMarkedText() else { return }
            textView.draft?.edit(textView.string)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? EssayNSTextView)?.updateTypingAttributes()
        }

        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters), let textView else { return }
            textView.typography.style(textStorage)
        }
    }
}

struct EssayTypography: Equatable {
    let fontSize: CGFloat
    let ink: NSColor

    var titleFont: NSFont {
        .systemFont(ofSize: (fontSize * 1.3).rounded(), weight: .semibold)
    }

    var bodyFont: NSFont {
        .systemFont(ofSize: fontSize)
    }

    private var lineSpacing: CGFloat {
        (fontSize * 0.3).rounded()
    }

    var titleParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: titleFont, paragraphSpacing: (fontSize * 0.7).rounded())
    }

    var bodyParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: bodyFont, paragraphSpacing: (fontSize * 0.5).rounded())
    }

    var titleAttributes: [NSAttributedString.Key: Any] {
        [
            .font: titleFont,
            .foregroundColor: ink,
            .paragraphStyle: titleParagraphStyle,
        ]
    }

    var bodyAttributes: [NSAttributedString.Key: Any] {
        [
            .font: bodyFont,
            .foregroundColor: ink,
            .paragraphStyle: bodyParagraphStyle,
        ]
    }

    private func paragraphStyle(font: NSFont, paragraphSpacing: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.tabStops = []
        style.defaultTabInterval = ("中中" as NSString).size(withAttributes: [.font: font]).width
        return style
    }

    func titleRange(in string: NSString) -> NSRange {
        string.paragraphRange(for: NSRange(location: 0, length: 0))
    }

    func isTitle(at location: Int, in string: NSString) -> Bool {
        string.paragraphRange(for: NSRange(location: location, length: 0)).location == 0
    }

    func style(_ storage: NSTextStorage) {
        let string = storage.string as NSString
        let title = titleRange(in: string)
        storage.addAttributes(titleAttributes, range: title)
        let bodyStart = NSMaxRange(title)
        if bodyStart < string.length {
            storage.addAttributes(bodyAttributes, range: NSRange(location: bodyStart, length: string.length - bodyStart))
        }
    }
}

final class EssayNSTextView: NSTextView {
    var typography = EssayTypography(fontSize: 16, ink: .labelColor)
    private(set) weak var draft: EssayDraft?
    private let placeholderView = EssayPlaceholderView()
    private var defaultObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    func attach(_ draft: EssayDraft) {
        self.draft = draft
        draft.readEditor = { [weak self] commitMarkedText in
            self?.readText(commitMarkedText: commitMarkedText)
        }
    }

    func detach() {
        draft?.flush(commitMarkedText: true)
        removeObservers()
        draft = nil
    }

    private func readText(commitMarkedText: Bool) -> String? {
        if hasMarkedText() {
            guard commitMarkedText else { return nil }
            unmarkText()
        }
        return string
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            updateTypingAttributes()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            draft?.flush(commitMarkedText: false)
        }
        return resigned
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            draft?.flush(commitMarkedText: true)
            removeObservers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObservers()
        guard let window else { return }
        let center = NotificationCenter.default
        defaultObservers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.flush(commitMarkedText: false) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.close() }
            },
            center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.flush(commitMarkedText: false) }
            },
            center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.close() }
            },
        ]
        workspaceObservers = [
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.flush(commitMarkedText: false) }
            },
        ]
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for observer in defaultObservers {
            center.removeObserver(observer)
        }
        defaultObservers.removeAll()
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspace.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    func restyle() {
        if placeholderView.superview == nil {
            addSubview(placeholderView)
        }
        font = typography.titleFont
        textColor = typography.ink
        defaultParagraphStyle = typography.titleParagraphStyle
        placeholderView.font = typography.titleFont
        placeholderView.paragraphStyle = typography.titleParagraphStyle
        if let textStorage {
            typography.style(textStorage)
        }
        updateTypingAttributes()
        updatePlaceholder()
        layoutPlaceholder()
    }

    func updateTypingAttributes() {
        guard !hasMarkedText() else { return }
        let location = selectedRange().location
        let attributes = typography.isTitle(at: location, in: string as NSString)
            ? typography.titleAttributes
            : typography.bodyAttributes
        let previousFont = typingAttributes[.font] as? NSFont
        let nextFont = attributes[.font] as? NSFont
        typingAttributes = attributes
        if previousFont != nextFont, let textLayoutManager, location == (string as NSString).length {
            textLayoutManager.invalidateLayout(for: textLayoutManager.documentRange)
        }
    }

    override func layout() {
        super.layout()
        layoutPlaceholder()
    }

    private func layoutPlaceholder() {
        let size = placeholderView.intrinsicContentSize
        placeholderView.frame = NSRect(origin: textContainerOrigin, size: size)
    }

    private func updatePlaceholder() {
        placeholderView.isHidden = !string.isEmpty || hasMarkedText()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updatePlaceholder()
    }

    override func unmarkText() {
        super.unmarkText()
        updatePlaceholder()
    }

    override func didChangeText() {
        super.didChangeText()
        updatePlaceholder()
    }

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }
}

private final class EssayPlaceholderView: NSView {
    var font: NSFont = .systemFont(ofSize: 20, weight: .semibold) {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var paragraphStyle: NSParagraphStyle = .default {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var intrinsicContentSize: NSSize {
        (EssayDraft.placeholder as NSString).size(withAttributes: [
            .font: font,
            .paragraphStyle: paragraphStyle,
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.placeholderTextColor,
            .paragraphStyle: paragraphStyle,
        ]
        (EssayDraft.placeholder as NSString).draw(at: .zero, withAttributes: attributes)
    }
}
