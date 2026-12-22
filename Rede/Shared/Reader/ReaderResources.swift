import WebKit
import UniformTypeIdentifiers

final class ReaderResources {
    let tocIndex: TOCIndex
    let book: EpubBook
    private let mediaTypes: [String: String]
    private var sanitizedStylesheets: [String: Data] = [:]

    init(book: EpubBook) {
        self.book = book
        self.tocIndex = TOCIndex(model: book.model)
        self.mediaTypes = Dictionary(
            book.model.manifest.values.map { ($0.path, $0.mediaType) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func resource(at path: String) throws -> (mime: String, data: Data) {
        let mime = mimeType(for: path)
        guard mime == "text/css" else { return (mime, try book.fetcher.data(at: path)) }
        if let cached = sanitizedStylesheets[path] { return (mime, cached) }
        let raw = try book.fetcher.data(at: path)
        let cleaned = EpubStylesheet.sanitize(raw, at: path, hasEntry: book.fetcher.contains)
        sanitizedStylesheets[path] = cleaned
        return (mime, cleaned)
    }

    private func mimeType(for path: String) -> String {
        if let type = mediaTypes[path] { return type }
        let ext = (path as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
}

final class EpubSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "epub"
    static let baseURL = URL(string: "\(scheme)://book/")!

    private let resources: ReaderResources

    init(resources: ReaderResources) {
        self.resources = resources
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let path = String(url.path(percentEncoded: false).dropFirst())

        do {
            let (mime, data) = try resources.resource(at: path)
            let response = URLResponse(url: url,
                                       mimeType: mime,
                                       expectedContentLength: data.count,
                                       textEncodingName: nil)
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) { }
}

final class AppResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "rede"
    private static let allowed: Set<String> = [
        "paper.js", "paper-fibers.png", "paper-pulp.png",
        "reader.html", "offsets.js", "justify.js", "marks.js", "notes.js", "reader.js", "reader.css",
        "ReadiumCSS-before.css", "ReadiumCSS-default.css", "ReadiumCSS-after.css",
    ]

    static func data(named name: String) throws -> Data {
        if name == "fonts.css" { return Data(ReaderFont.fontFaceCSS.utf8) }
        if let url = ReaderFont.fontFile(at: name) { return try Data(contentsOf: url, options: .mappedIfSafe) }
        guard allowed.contains(name),
              let url = Bundle.main.url(forResource: name, withExtension: nil)
        else { throw URLError(.fileDoesNotExist) }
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
            let ext = (name as NSString).pathExtension
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                "Content-Type": name.hasPrefix("fonts/") ? mime : "\(mime); charset=utf-8",
                "Content-Length": String(data.count),
                "Access-Control-Allow-Origin": "*",
            ])!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
