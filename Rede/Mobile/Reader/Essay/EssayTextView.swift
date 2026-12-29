import SwiftUI
import UIKit

struct EssayTextView: UIViewRepresentable {
    let draft: EssayDraft
    let fontSize: CGFloat
    let ink: UIColor
    let horizontalInset: CGFloat
    let autoFocus: Bool
    @Binding var isEditing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> EssayUITextView {
        let textView = EssayUITextView()
        textView.delegate = context.coordinator
        textView.textStorage.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.tintColor = .tintColor
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.allowsEditingTextAttributes = false
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.textContainer.lineFragmentPadding = 0
        textView.typography = EssayTypography(fontSize: fontSize, ink: ink)
        textView.updateInsets(horizontalInset)
        textView.text = draft.text
        textView.restyle()
        textView.updatePlaceholder()
        textView.attach(draft)

        context.coordinator.textView = textView

        if autoFocus {
            DispatchQueue.main.async {
                textView.becomeFirstResponder()
            }
        }
        return textView
    }

    func updateUIView(_ textView: EssayUITextView, context: Context) {
        context.coordinator.parent = self
        textView.updateInsets(horizontalInset)

        let typography = EssayTypography(fontSize: fontSize, ink: ink)
        if textView.typography != typography {
            textView.typography = typography
            textView.restyle()
        }
    }

    static func dismantleUIView(_ textView: EssayUITextView, coordinator: Coordinator) {
        coordinator.isDismantling = true
        coordinator.textView?.detach()
    }

    final class Coordinator: NSObject, UITextViewDelegate, NSTextStorageDelegate {
        var parent: EssayTextView
        weak var textView: EssayUITextView?
        var isDismantling = false

        init(parent: EssayTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard !isDismantling else { return }
            parent.isEditing = true
            (textView as? EssayUITextView)?.updateTypingAttributes()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            (textView as? EssayUITextView)?.draft?.flush(commitMarkedText: false)
            guard !isDismantling else { return }
            parent.isEditing = false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let essayView = textView as? EssayUITextView else { return }
            essayView.updatePlaceholder()
            guard essayView.markedTextRange == nil else { return }
            essayView.draft?.edit(essayView.text)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            (textView as? EssayUITextView)?.updateTypingAttributes()
        }

        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters), let textView else { return }
            textView.typography.style(textStorage)
        }
    }
}

struct EssayTypography: Equatable {
    let fontSize: CGFloat
    let ink: UIColor

    var titleFont: UIFont {
        .systemFont(ofSize: (fontSize * 1.3).rounded(), weight: .semibold)
    }

    var bodyFont: UIFont {
        .systemFont(ofSize: fontSize)
    }

    private var lineSpacing: CGFloat {
        (fontSize * 0.3).rounded()
    }

    var titleParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: titleFont, paragraphSpacing: (fontSize * 0.5).rounded())
    }

    var bodyParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: bodyFont, paragraphSpacing: (fontSize * 0.4).rounded())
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

    private func paragraphStyle(font: UIFont, paragraphSpacing: CGFloat) -> NSParagraphStyle {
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

final class EssayUITextView: UITextView {
    var typography = EssayTypography(fontSize: 17, ink: .label)
    private(set) weak var draft: EssayDraft?
    private var observers: [NSObjectProtocol] = []
    private let placeholderLabel = UILabel()
    private var currentHorizontalInset: CGFloat = -1

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configurePlaceholder()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configurePlaceholder() {
        placeholderLabel.text = EssayDraft.placeholder
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 1
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = textContainerInset
        let width = max(0, bounds.width - inset.left - inset.right)
        let height = placeholderLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        placeholderLabel.frame = CGRect(x: inset.left, y: inset.top, width: width, height: height)
    }

    func updateInsets(_ horizontalInset: CGFloat) {
        guard abs(horizontalInset - currentHorizontalInset) > 0.5 else { return }
        currentHorizontalInset = horizontalInset
        textContainerInset = UIEdgeInsets(top: 16, left: horizontalInset, bottom: 24, right: horizontalInset)
        setNeedsLayout()
    }

    func updatePlaceholder() {
        placeholderLabel.isHidden = !text.isEmpty || markedTextRange != nil
    }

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
        if markedTextRange != nil {
            guard commitMarkedText else { return nil }
            unmarkText()
        }
        return text
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            draft?.flush(commitMarkedText: true)
            removeObservers()
        }
        super.willMove(toWindow: newWindow)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        removeObservers()
        guard window != nil else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.flush(commitMarkedText: false) }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.flush(commitMarkedText: false) }
            },
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.draft?.close() }
            },
        ]
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    func restyle() {
        let selection = selectedRange
        font = typography.titleFont
        textColor = typography.ink
        placeholderLabel.font = typography.titleFont
        setNeedsLayout()
        typography.style(textStorage)
        let length = (text as NSString).length
        let clampedLocation = min(selection.location, length)
        let clampedLength = min(selection.length, length - clampedLocation)
        selectedRange = NSRange(location: clampedLocation, length: clampedLength)
        updateTypingAttributes()
    }

    func updateTypingAttributes() {
        guard markedTextRange == nil else { return }
        let nsString = text as NSString
        let location = min(selectedRange.location, nsString.length)
        let attributes = typography.isTitle(at: location, in: nsString)
            ? typography.titleAttributes
            : typography.bodyAttributes
        let previousFont = typingAttributes[.font] as? UIFont
        let nextFont = attributes[.font] as? UIFont
        typingAttributes = attributes
        if previousFont != nextFont, let textLayoutManager, location == nsString.length {
            textLayoutManager.invalidateLayout(for: textLayoutManager.documentRange)
        }
    }

    override func paste(_ sender: Any?) {
        guard let string = UIPasteboard.general.string else { return }
        insertText(string)
    }
}
