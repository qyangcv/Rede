import WebKit
import os

struct JSBridge {
    private static let log = Logger(subsystem: "Rede", category: "JSBridge")
    let webView: WKWebView

    @discardableResult
    func call(_ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
        } catch {
            Self.log.error("\(body, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

extension Decodable {
    init?(jsValue: Any) {
        guard JSONSerialization.isValidJSONObject(jsValue),
              let data = try? JSONSerialization.data(withJSONObject: jsValue),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = value
    }
}

extension JSBridge {
    func open(paths: [String], title: String, language: String, style: [String: String], start: ReadingPosition?,
              tocAnchors: [[String]], annotations: [AnnotationMark], conversion: ChineseConversion? = nil) async {
        await call("return reader.open(paths, language, style, start, tocAnchors, annotations, conversion, title)",
                   ["paths": paths, "title": title, "language": language, "style": style,
                    "start": start?.jsObject ?? NSNull(), "tocAnchors": tocAnchors,
                    "annotations": annotations.map(\.jsObject),
                    "conversion": conversion?.rawValue ?? NSNull()])
    }
    func setConversion(_ conversion: ChineseConversion?) async {
        await call("return reader.setConversion(mode)", ["mode": conversion?.rawValue ?? NSNull()])
    }
    func setStyle(_ vars: [String: String]) async {
        await call("return reader.setStyle(vars)", ["vars": vars])
    }
    func setAnnotations(_ marks: [AnnotationMark]) async {
        await call("reader.setAnnotations(list)", ["list": marks.map(\.jsObject)])
    }
    func turn(_ step: Int) async {
        await call("return reader.turn(step)", ["step": step])
    }
    func jump(chapter: Int, anchor: String?) async {
        await call("return reader.jump(chapter, anchor)", ["chapter": chapter, "anchor": anchor ?? ""])
    }
    func restore(_ position: ReadingPosition, source: ProgressReport.Source) async {
        await call("return reader.restore(position, source)", ["position": position.jsObject, "source": source.rawValue])
    }
    func showSearchHit(chapter: Int, start: Int, end: Int) async {
        await call("return reader.showSearchHit(chapter, start, end)",
                   ["chapter": chapter, "start": start, "end": end])
    }

    func clearSearchHit() async {
        await call("reader.clearSearchHit()")
    }

    func setActiveHighlight(_ id: String?) async {
        await call("reader.setActiveHighlight(id)", ["id": id ?? NSNull()])
    }

    func peek(from position: ReadingPosition, step: Int) async -> ProgressReport? {
        await call("return reader.peek(position, step)", ["position": position.jsObject, "step": step])
            .flatMap { ProgressReport(jsValue: $0) }
    }
    func takeSelection() async -> TextSelection? {
        await call("return reader.takeSelection()").flatMap { TextSelection(jsValue: $0) }
    }
}
