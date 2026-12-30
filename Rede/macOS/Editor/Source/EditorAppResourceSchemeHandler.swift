import Foundation
import UniformTypeIdentifiers
import WebKit

final class EditorAppResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "rede-editor"
    static let baseURL = URL(string: "\(scheme)://editor/")!

    private static let allowed: Set<String> = [
        "epub-editor.html",
        "epub-editor.js",
        "epub-editor.css",
    ]

    static func data(named name: String) throws -> Data {
        guard allowed.contains(name),
              let url = Bundle.main.url(forResource: name, withExtension: nil)
        else {
            throw URLError(.fileDoesNotExist)
        }
        return try Data(contentsOf: url)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let name = String(url.path(percentEncoded: false).dropFirst())
        do {
            let data = try Self.data(named: name)
            let mime = Self.mimeType(for: name)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "\(mime); charset=utf-8",
                    "Content-Length": String(data.count),
                    "Cache-Control": "no-store",
                ]
            )!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static func mimeType(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html": "text/html"
        case "js": "text/javascript"
        case "css": "text/css"
        default: UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
