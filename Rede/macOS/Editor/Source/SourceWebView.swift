import AppKit
import SwiftUI
import WebKit

final class SourceWebView: WKWebView {
    var onAppearanceChange: ((NSAppearance) -> Void)?
    var onUndoAction: (() -> Void)?
    var onRedoAction: (() -> Void)?
    var onFindAction: ((NSFindPanelAction) -> Void)?
    var canPerformEditorUndo: (() -> Bool)?
    var canPerformEditorRedo: (() -> Bool)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        #if DEBUG
        isInspectable = true
        #endif
        setValue(false, forKey: "drawsBackground")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?(effectiveAppearance)
    }

    @objc func undo(_ sender: Any?) {
        onUndoAction?()
    }

    @objc func redo(_ sender: Any?) {
        onRedoAction?()
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        let rawTag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? Int(NSFindPanelAction.showFindPanel.rawValue)
        let action = NSFindPanelAction(rawValue: UInt(rawTag)) ?? .showFindPanel
        onFindAction?(action)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            return canPerformEditorUndo?() ?? false
        case #selector(redo(_:)):
            return canPerformEditorRedo?() ?? false
        case #selector(performFindPanelAction(_:)):
            return true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}

struct SourceWebViewContainer: NSViewRepresentable {
    let webView: SourceWebView

    func makeNSView(context: Context) -> SourceWebView {
        webView
    }

    func updateNSView(_ nsView: SourceWebView, context: Context) {}
}
