import AppKit
import SwiftUI
import WebKit

final class PreviewWebView: WKWebView {
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        #if DEBUG
        isInspectable = true
        #endif
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let allowedIdentifiers: Set<String> = [
            "WKMenuItemIdentifierCopy",
            "WKMenuItemIdentifierCopyImage",
            "WKMenuItemIdentifierInspectElement",
        ]
        for item in menu.items {
            guard let id = item.identifier?.rawValue, allowedIdentifiers.contains(id) else {
                menu.removeItem(item)
                continue
            }
        }
    }
}

struct PreviewWebViewContainer: NSViewRepresentable {
    let webView: PreviewWebView

    func makeNSView(context: Context) -> PreviewWebView {
        webView
    }

    func updateNSView(_ nsView: PreviewWebView, context: Context) {}
}
