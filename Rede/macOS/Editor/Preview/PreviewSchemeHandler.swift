import Foundation
import UniformTypeIdentifiers
import WebKit

final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "epub-preview"

    struct RevisionState {
        let authority: String
        let workspaceRevision: Int
        let projectionRevision: Int
        let projection: PreviewProjection?
        let resolveResource: (String) -> (data: Data, mimeType: String)?
    }

    let workspaceID: String
    private var statesByAuthority: [String: RevisionState] = [:]
    private var authorityOrder: [String] = []
    private static let maxCachedAuthorities = 6

    init(workspaceID: String) {
        self.workspaceID = workspaceID.lowercased()
        super.init()
    }

    func authority(workspaceRevision: Int, projectionRevision: Int) -> String {
        "\(workspaceID)-w\(workspaceRevision)-p\(projectionRevision)"
    }

    func update(state: RevisionState) {
        let key = state.authority.lowercased()
        statesByAuthority[key] = state
        authorityOrder.removeAll { $0 == key }
        authorityOrder.append(key)
        while authorityOrder.count > Self.maxCachedAuthorities {
            let evicted = authorityOrder.removeFirst()
            statesByAuthority.removeValue(forKey: evicted)
        }
    }

    func previewURL(workspaceRevision: Int, projectionRevision: Int, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = authority(workspaceRevision: workspaceRevision, projectionRevision: projectionRevision)
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        components.path = "/\(trimmed)"
        return components.url
    }

    func parsedRequest(from url: URL) -> (authority: String, path: String)? {
        guard url.scheme?.lowercased() == Self.scheme,
              let host = url.host?.lowercased(),
              host.hasPrefix("\(workspaceID)-w")
        else { return nil }
        let rawPath = url.path(percentEncoded: false)
        let entryPath = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        return (host, entryPath)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let parsed = parsedRequest(from: url),
              let state = statesByAuthority[parsed.authority]
        else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        if let projection = state.projection, projection.path == parsed.path {
            let data = Data(projection.html.utf8)
            let mime = projection.isXHTML ? "application/xhtml+xml" : "text/html"
            respond(urlSchemeTask: urlSchemeTask, url: url, data: data, mimeType: mime)
            return
        }

        guard let resolved = state.resolveResource(parsed.path) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        respond(urlSchemeTask: urlSchemeTask, url: url, data: resolved.data, mimeType: resolved.mimeType)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private func respond(urlSchemeTask: any WKURLSchemeTask, url: URL, data: Data, mimeType: String) {
        var headers: [String: String] = [
            "Content-Type": Self.contentTypeHeader(for: mimeType),
            "Content-Length": String(data.count),
            "Cache-Control": "no-store",
        ]
        if Self.isDocumentCapableMIME(mimeType) {
            headers["Content-Security-Policy"] = "default-src 'self' data:; script-src 'none'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none';"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.unknown))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    private static func isDocumentCapableMIME(_ mimeType: String) -> Bool {
        let lower = mimeType.lowercased()
        return lower == "application/xhtml+xml"
            || lower == "text/html"
            || lower == "image/svg+xml"
            || lower == "application/xml"
            || lower == "text/xml"
    }

    private static func contentTypeHeader(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "application/xhtml+xml", "text/html", "text/css", "application/xml", "text/xml", "image/svg+xml":
            return "\(mimeType); charset=utf-8"
        default:
            return mimeType
        }
    }

    static func inferredMIMEType(for path: String, manifestType: String?) -> String {
        if let manifestType, !manifestType.isEmpty {
            return manifestType
        }
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "xhtml", "xht": return "application/xhtml+xml"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "svg": return "image/svg+xml"
        case "opf": return "application/oebps-package+xml"
        case "ncx": return "application/x-dtbncx+xml"
        case "xml": return "application/xml"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "otf": return "font/otf"
        case "ttf": return "font/ttf"
        default:
            return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
