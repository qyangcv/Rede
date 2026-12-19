import OpenCC
import WebKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class EpubSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "epub"
    static let baseURL = URL(string: "\(scheme)://book/")!

    let book: EpubBook
    private let mediaTypes: [String: String]
    private var sanitizedStylesheets: [String: Data] = [:]

    init(book: EpubBook) {
        self.book = book
        self.mediaTypes = Dictionary(
            book.model.manifest.values.map { ($0.path, $0.mediaType) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let path = String(url.path(percentEncoded: false).dropFirst())

        do {
            let mime = mimeType(for: path)
            let data: Data
            if mime == "text/css" {
                if let cached = sanitizedStylesheets[path] {
                    data = cached
                } else {
                    let raw = try book.fetcher.data(at: path)
                    let cleaned = EpubStylesheet.sanitize(raw, at: path, hasEntry: book.fetcher.contains)
                    sanitizedStylesheets[path] = cleaned
                    data = cleaned
                }
            } else {
                data = try book.fetcher.data(at: path)
            }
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

    private func mimeType(for path: String) -> String {
        if let type = mediaTypes[path] { return type }
        let ext = (path as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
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

struct WebRect: Decodable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct HighlightHit: Decodable, Equatable {
    let id: String
    let rect: WebRect
}

enum ReaderGesture {
    case tap(x: Double)
    case turn(PageDirection)
    case highlight(HighlightHit)
}

enum AnnotationAction {
    case highlightSelection(HighlightColor)
    case noteSelection(HighlightColor)
    case setColor(id: String, HighlightColor)
    case editNote(HighlightHit)
    case delete(id: String)
}

final class Reader: NSObject,  WKNavigationDelegate {
    let book: EpubBook
    let webView: ReaderWebView
    private let rawToc: [TOCItem]
    let tocAnchors: [[String]]
    private(set) var toc: [TOCItem]
    let spineIndex: [String: Int]

    private let bridge: JSBridge
    private var shellNavigation: WKNavigation?
    private var style: [String: String] = [:]

    static let progressChannel = "reading_progress"
    static let gestureChannel = "gesture"
    static let conversionChannel = "chinese_convert"

    private(set) var position: ReadingPosition?
    private(set) var reportedSearchHit = false
    private(set) var conversion: ChineseConversion?
    private var anchors: [String: Int] = [:]

    var onProgress: ((ProgressReport, TOCItem?) -> Void)?
    var onPageLayout: ((PageViewport?, [PageHighlightAnchor]) -> Void)?
    var onPublicationNote: ((PublicationNote?) -> Void)?
    var onLink: ((Int, String?) -> Void)?
    var onGesture: ((ReaderGesture) -> Void)?
    var onJump: ((Task<Void, Never>) -> Void)?
    var onTurn: (() -> Void)?
    var onAnnotationAction: ((AnnotationAction) -> Void)?
    var onCopyHighlight: ((String) -> Void)?
    var onAskAISelection: (() -> Void)?
    var onAskAIHighlight: ((String) -> Void)?
    fileprivate(set) var contextHighlight: HighlightHit?
    var onSelectionChange: ((Bool) -> Void)?
    var onSelectionRect: ((CGRect?) -> Void)?
    fileprivate(set) var selecting = false {
        didSet { if selecting != oldValue { onSelectionChange?(selecting) } }
    }

    private(set) var annotations: [AnnotationMark] = []
    private var ready = false

    init(book: EpubBook, start: ReadingPosition?, conversion: ChineseConversion? = nil) {
        self.book = book
        self.position = start
        self.conversion = conversion
        let flattened = TOCItem.flatten(book.model.toc)
        var anchorsByPath: [String: [String]] = [:]
        for item in flattened {
            if let fragment = item.entry.fragment {
                anchorsByPath[item.entry.path, default: []].append(fragment)
            }
        }
        self.tocAnchors = book.model.spine.map { anchorsByPath[$0.path] ?? [] }
        self.rawToc = flattened
        self.toc = Self.convertTOC(flattened, using: conversion)
        self.spineIndex = Dictionary(book.model.spine.enumerated().map { ($1.path, $0) },
                                     uniquingKeysWith: { first, _ in first })

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(EpubSchemeHandler(book: book), forURLScheme: EpubSchemeHandler.scheme)
        config.setURLSchemeHandler(AppResourceSchemeHandler(), forURLScheme: AppResourceSchemeHandler.scheme)

        config.userContentController.addScriptMessageHandler(PublicationDocumentRelay(book: book),
                                                             contentWorld: .page, name: "publicationDocument")
        let relay = MessageRelay()
        config.userContentController.add(relay, name: Self.progressChannel)
        config.userContentController.add(relay, name: Self.gestureChannel)
        config.userContentController.addScriptMessageHandler(ConversionRelay(), contentWorld: .page,
                                                             name: Self.conversionChannel)

        self.webView = ReaderWebView(frame: .zero, configuration: config)

        #if DEBUG
        self.webView.isInspectable = true
        #endif

        self.bridge = JSBridge(webView: webView)

        super.init()

        relay.reader = self
        webView.navigationDelegate = self
    }

    func open(style: [String: String]) {
        self.style = style
        ready = false
        guard let html = try? AppResourceSchemeHandler.data(named: "reader.html") else { return }
        injectInitialStyle(style)
        shellNavigation = webView.load(html, mimeType: "text/html",
                                       characterEncodingName: "utf-8", baseURL: EpubSchemeHandler.baseURL)
    }

    private func injectInitialStyle(_ style: [String: String]) {
        guard let data = try? JSONEncoder().encode(style) else { return }
        let json = String(decoding: data, as: UTF8.self)
        let source = """
            for (const [name, value] of Object.entries(\(json)))
              document.documentElement.style.setProperty(name, value);
            """
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === shellNavigation else { return }
        ready = true
        let paths = book.model.spine.map(\.path)
        let language = book.model.metadata.language
        let title = book.model.metadata.title
        let style = style
        let annotations = annotations
        let conversion = conversion
        Task {
            await bridge.open(paths: paths, title: title, language: language, style: style, start: position,
                              tocAnchors: tocAnchors, annotations: annotations, conversion: conversion)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        open(style: style)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return .allow }

        if navigationAction.navigationType == .linkActivated {
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            #endif
        }
        return .cancel
    }

    func apply(_ style: [String: String]) {
        self.style = style
        Task { await bridge.setStyle(style) }
    }

    func go(to entry: EpubTocEntry) {
        guard let index = spineIndex[entry.path] else { return }
        jump(chapter: index, anchor: entry.fragment)
    }

    func jump(chapter: Int, anchor: String?) {
        let jump = Task {
            await bridge.jump(chapter: chapter, anchor: anchor)
            focus()
        }
        onJump?(jump)
    }

    func go(to position: ReadingPosition) {
        let jump = Task {
            await bridge.restore(position, source: .jump)
            focus()
        }
        onJump?(jump)
    }

    func showSearchHit(chapter: Int, start: Int, end: Int) {
        let jump = Task { await bridge.showSearchHit(chapter: chapter, start: start, end: end) }
        onJump?(jump)
        focus()
    }

    func clearSearchHit() {
        guard ready else { return }
        Task { await bridge.clearSearchHit() }
    }

    func setActiveHighlight(_ id: String?) {
        guard ready else { return }
        Task { await bridge.setActiveHighlight(id) }
    }

    @discardableResult
    func turn(_ step: Int) -> Task<Void, Never> {
        onTurn?()
        return Task { await bridge.turn(step) }
    }

    func show(_ position: ReadingPosition) async {
        await bridge.restore(position, source: .turn)
        await painted()
    }

    private func painted() async {
        await bridge.call("await paper.ready; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))")
    }

    func snapshot() async -> PlatformImage? {
        await painted()
        return try? await webView.takeSnapshot(configuration: nil)
    }

    func restore(_ position: ReadingPosition) {
        self.position = position
        guard ready else { return }
        let jump = Task { await bridge.restore(position, source: .remote) }
        onJump?(jump)
    }

    fileprivate func receive(_ report: ProgressReport) {
        position = report.position
        reportedSearchHit = report.hasSearchHit
        anchors = report.anchors
        onPageLayout?(report.viewport, report.highlights)
        onProgress?(report, tocItem(chapter: report.position.chapter, offset: report.position.offset, anchors: report.anchors))
    }

    func peek(from position: ReadingPosition, step: Int) async -> RenderedPage? {
        guard let report = await bridge.peek(from: position, step: step),
              let image = await snapshot() else { return nil }
        return RenderedPage(image: image, position: report.position, page: report.page,
                            chapter: tocItem(chapter: report.position.chapter, offset: report.position.offset,
                                             anchors: report.anchors))
    }

    func tocItem(at offset: Int) -> TOCItem? {
        guard let position else { return nil }
        return tocItem(chapter: position.chapter, offset: offset, anchors: anchors)
    }

    func tocItem(chapter: Int, offset: Int, anchors: [String: Int]) -> TOCItem? {
        let target = (chapter, offset < 0 ? Int.max : offset)
        let keys = toc.indices.compactMap { i -> (Int, Int, Int)? in
            let entry = toc[i].entry
            guard let spine = spineIndex[entry.path] else { return nil }
            return (spine, entry.fragment.flatMap { anchors[$0] } ?? 0, i)
        }
        return keys.filter { ($0.0, $0.1) <= target }.max { $0 < $1 }.map { toc[$0.2] }
    }

    func hasNote(_ id: String) -> Bool {
        annotations.first { $0.id == id }?.hasNote ?? false
    }

    func highlightColor(of id: String) -> HighlightColor {
        annotations.first { $0.id == id }?.color ?? .yellow
    }

    func takeSelection() async -> TextSelection? {
        await bridge.takeSelection()
    }

    func setAnnotations(_ marks: [AnnotationMark]) {
        annotations = marks
        guard ready else { return }
        Task { await bridge.setAnnotations(marks) }
    }

    func setConversion(_ conversion: ChineseConversion?) {
        guard self.conversion != conversion else { return }
        self.conversion = conversion
        self.toc = Self.convertTOC(rawToc, using: conversion)
        guard ready else { return }
        Task { await bridge.setConversion(conversion) }
    }

    private static func convertTOC(_ items: [TOCItem], using conversion: ChineseConversion?) -> [TOCItem] {
        guard let conversion else { return items }
        var path: [EpubTocEntry] = []
        return items.map { item in
            let entry = item.entry
            let converted = EpubTocEntry(
                id: entry.id,
                title: conversion.convert(entry.title),
                path: entry.path,
                fragment: entry.fragment,
                children: []
            )
            path.removeLast(path.count - item.depth)
            path.append(converted)
            return TOCItem(entry: converted, path: path)
        }
    }
}

private final class ConversionRelay: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any],
              let modeRaw = body["mode"] as? String,
              let mode = ChineseConversion(rawValue: modeRaw),
              let texts = body["texts"] as? [String] else {
            return (nil, "Invalid conversion payload")
        }
        let result = await Self.convertBatch(texts, mode: mode)
        return (["texts": result.texts, "spans": result.spans], nil)
    }

    @concurrent
    nonisolated private static func convertBatch(
        _ texts: [String],
        mode: ChineseConversion
    ) async -> (texts: [String], spans: [[[Int]]]) {
        var outTexts: [String] = []
        var outSpans: [[[Int]]] = []
        outTexts.reserveCapacity(texts.count)
        outSpans.reserveCapacity(texts.count)
        for text in texts {
            let mapped = mode.convertWithMapping(text)
            outTexts.append(mapped.text)
            outSpans.append(mapped.offsetMap.spans.map { [$0.srcStart, $0.srcEnd, $0.dstStart, $0.dstEnd] })
        }
        return (outTexts, outSpans)
    }
}

private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var reader: Reader?

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        switch message.name {
        case Reader.progressChannel: receiveProgress(message.body)
        case Reader.gestureChannel: receiveGesture(message.body)
        default: break
        }
    }

    private func receiveProgress(_ body: Any) {
        guard let report = ProgressReport(jsValue: body) else { return }
        reader?.receive(report)
    }

    private func receiveGesture(_ body: Any) {
        guard let body = body as? [String: Any], let reader else { return }
        switch body["type"] as? String {
        case "tap":
            if let x = body["x"] as? Double { reader.onGesture?(.tap(x: x)) }
        case "highlight":
            if let hit = HighlightHit(jsValue: body) { reader.onGesture?(.highlight(hit)) }
        case "context":
            reader.selecting = body["selecting"] as? Bool ?? false
            reader.contextHighlight = body["highlight"].flatMap { HighlightHit(jsValue: $0) }
        case "selection":
            let active = body["active"] as? Bool ?? false
            reader.selecting = active
            let rect = active ? body["rect"].flatMap { WebRect(jsValue: $0)?.cgRect } : nil
            reader.onSelectionRect?(rect)
        case "publicationNote":
            if let note = PublicationNote(jsValue: body) { reader.onPublicationNote?(note) }
        case "dismissPublicationNote":
            reader.onPublicationNote?(nil)
        case "link":
            if let chapter = body["chapter"] as? Int {
                let anchor = (body["anchor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                reader.onLink?(chapter, anchor)
            }
        default:
            break
        }
    }
}
