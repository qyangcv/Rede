import OpenCC
import WebKit
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
    private let tocIndex: TOCIndex
    let book: EpubBook
    var spineIndex: SpineIndex { tocIndex.spine }
    var tocAnchors: [[String]] { tocIndex.tocAnchors }
    private(set) var toc: [TOCItem]
    let webView: ReaderWebView

    private let bridge: JSBridge
    private var shellNavigation: WKNavigation?
    private(set) var style: [String: String] = [:]
    private static let log = Logger(subsystem: "Rede", category: "Reader")

    static let progressChannel = "reading_progress"
    static let gestureChannel = "gesture"
    static let conversionChannel = "chinese_convert"

    private(set) var position: ReadingPosition?
    private(set) var reportedSearchHit = false
    private(set) var conversion: ChineseConversion?
    private var anchors: [String: Int] = [:]

    var onProgress: ((ProgressReport, TOCItem?) -> Void)?
    var onContentTermination: (() -> Void)?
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

    convenience init(book: EpubBook, start: ReadingPosition?, conversion: ChineseConversion? = nil) {
        self.init(book: book, tocIndex: TOCIndex(model: book.model), start: start, conversion: conversion)
    }

    convenience init(replicaOf main: Reader) {
        self.init(book: main.book, tocIndex: main.tocIndex, start: main.position, conversion: main.conversion)
    }

    private init(book: EpubBook, tocIndex: TOCIndex, start: ReadingPosition?, conversion: ChineseConversion?) {
        self.book = book
        self.tocIndex = tocIndex
        self.position = start
        self.conversion = conversion
        self.toc = tocIndex.items(using: conversion)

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
        if shellNavigation != nil {
            if self.style != style { apply(style) }
            return
        }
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
        let paths = spineIndex.paths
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
        shellNavigation = nil
        ready = false
        selecting = false
        onContentTermination?()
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

    private func apply(_ style: [String: String]) {
        self.style = style
        guard ready else { return }
        Task { await bridge.setStyle(style) }
    }

    func requestLayout() {
        guard ready else { return }
        Task { _ = await bridge.call("return reflow()") }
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

    @discardableResult
    private func painted() async -> Bool {
        await bridge.call("await paper.ready; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true") as? Bool == true
    }

    func snapshot() async -> PlatformImage? {
        guard ready, !Task.isCancelled, let navigation = shellNavigation else { return nil }
        for _ in 0..<2 {
            guard await painted(), !Task.isCancelled, navigation === shellNavigation,
                  !webView.bounds.isEmpty else { return nil }
            do {
                return try await webView.takeSnapshot(configuration: nil)
            } catch {
                guard !Task.isCancelled, navigation === shellNavigation else { return nil }
                Self.log.error("Page snapshot failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return nil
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
        tocIndex.itemIndex(chapter: chapter, offset: offset, anchors: anchors).map { toc[$0] }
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
        self.toc = tocIndex.items(using: conversion)
        guard ready else { return }
        Task { await bridge.setConversion(conversion) }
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
