import Foundation
import WebKit
import os

nonisolated enum EditorBridgeError: LocalizedError, Sendable {
    case notReady
    case javascriptError(String)
    case invalidResponse(String)
    case staleSession
    case webProcessTerminated

    var errorDescription: String? {
        switch self {
        case .notReady: "源码编辑器尚未初始化完成"
        case .javascriptError(let message): "编辑器脚本错误：\(message)"
        case .invalidResponse(let detail): "编辑器返回数据无效：\(detail)"
        case .staleSession: "编辑器会话已过期"
        case .webProcessTerminated: "编辑器渲染进程意外终止"
        }
    }
}

nonisolated struct EditorDocumentVersion: Equatable, Sendable {
    let generation: Int
    let revision: Int

    var jsObject: [String: Any] {
        [
            "generation": generation,
            "revision": revision,
        ]
    }
}

nonisolated struct EditorSnapshotItem: Decodable, Sendable {
    let entryID: String
    let generation: Int
    let revision: Int
    let text: String
}

nonisolated struct EditorSnapshotResponse: Decodable, Sendable {
    let sessionID: String
    let composing: Bool
    let snapshots: [EditorSnapshotItem]
}

nonisolated struct EditorSaveLockResponse: Decodable, Sendable {
    let sessionID: String
    let composing: Bool
    let locked: Bool
    let snapshots: [EditorSnapshotItem]
}

nonisolated struct EditorCaptureViewStatesResponse: Decodable, Sendable {
    let sessionID: String
    let states: [String: EditorDocumentViewState]
}

nonisolated struct EditorDocumentMutationResult: Decodable, Sendable {
    let ok: Bool
    let entryID: String
    let generation: Int?
    let revision: Int?
    let deferred: Bool
}

nonisolated struct EditorCommandResult: Decodable, Sendable {
    let ok: Bool
    let command: String
    let handled: Bool
    let composing: Bool?
}

nonisolated struct EditorPreviewProjectionPayload: Decodable, Sendable {
    let entryID: String
    let revision: Int
    let projectionRevision: Int?
    let docGeneration: Int?
    let docRevision: Int?
    let html: String
    let blocks: [PreviewBlock]
    let hasSyntaxError: Bool
}

nonisolated struct EditorDiagnosticPayload: Sendable {
    let from: Int?
    let to: Int?
    let line: Int?
    let column: Int?
    let severity: String
    let message: String
    let source: String?

    var jsObject: [String: Any] {
        var dict: [String: Any] = [
            "severity": severity,
            "message": message,
        ]
        if let from { dict["from"] = from }
        if let to { dict["to"] = to }
        if let line { dict["line"] = line }
        if let column { dict["column"] = column }
        if let source { dict["source"] = source }
        return dict
    }
}

nonisolated enum EditorBridgeEvent: Sendable {
    case ready(sessionID: String)
    case documentChanged(sessionID: String, entryID: String, generation: Int, revision: Int)
    case documentSnapshot(sessionID: String, entryID: String, generation: Int, revision: Int, text: String)
    case selectionChanged(sessionID: String, entryID: String, docGeneration: Int?, docRevision: Int?, line: Int, column: Int, offset: Int, blockID: String?)
    case viewportChanged(sessionID: String, entryID: String, scrollTop: Double, scrollLeft: Double)
    case historyChanged(sessionID: String, entryID: String, canUndo: Bool, canRedo: Bool)
    case compositionChanged(sessionID: String, entryID: String, composing: Bool)
}

@MainActor
final class CodeMirrorBridge: NSObject, WKNavigationDelegate {
    private static let log = Logger(subsystem: "Rede", category: "CodeMirrorBridge")
    static let messageChannel = "editorBridge"

    let webView: SourceWebView
    private(set) var activeSessionID: String?
    private(set) var isReady = false

    var onEvent: ((EditorBridgeEvent) -> Void)?
    var onWebProcessTerminated: (() -> Void)?

    private var readyContinuations: [CheckedContinuation<Void, Never>] = []
    private var hasStartedLoad = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(
            EditorAppResourceSchemeHandler(),
            forURLScheme: EditorAppResourceSchemeHandler.scheme
        )

        let relay = EditorBridgeMessageRelay()
        configuration.userContentController.add(relay, name: Self.messageChannel)

        self.webView = SourceWebView(frame: .zero, configuration: configuration)

        super.init()

        relay.bridge = self
        webView.navigationDelegate = self
    }

    func loadIfNeeded() {
        guard !hasStartedLoad else { return }
        hasStartedLoad = true
        isReady = false
        activeSessionID = nil
        let url = EditorAppResourceSchemeHandler.baseURL.appendingPathComponent("epub-editor.html")
        webView.load(URLRequest(url: url))
    }

    func reload() {
        hasStartedLoad = false
        isReady = false
        activeSessionID = nil
        loadIfNeeded()
    }

    func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { continuation in
            readyContinuations.append(continuation)
        }
    }

    func openDocument(
        entryID: String,
        generation: Int,
        revision: Int,
        path: String,
        language: String,
        text: String,
        activate: Bool = true,
        readOnly: Bool = false,
        viewState: EditorDocumentViewState? = nil
    ) async -> Result<EditorDocumentMutationResult, EditorBridgeError> {
        var payload: [String: Any] = [
            "entryID": entryID,
            "generation": generation,
            "revision": revision,
            "path": path,
            "language": language,
            "text": text,
            "activate": activate,
            "readOnly": readOnly,
        ]
        if let viewState {
            payload["viewState"] = [
                "selectionAnchor": viewState.selectionAnchor,
                "selectionHead": viewState.selectionHead,
                "scrollTop": viewState.scrollTop,
                "scrollLeft": viewState.scrollLeft,
                "foldedRanges": viewState.foldedRanges.map { ["from": $0.from, "to": $0.to] },
            ] as [String: Any]
        }
        return await callDecodable(
            "return window.redeEditor.openDocument(payload);",
            arguments: ["payload": payload]
        )
    }

    func activateDocument(entryID: String) async -> Result<EditorDocumentMutationResult, EditorBridgeError> {
        await callDecodable(
            "return window.redeEditor.activateDocument(payload);",
            arguments: ["payload": ["entryID": entryID]]
        )
    }

    func closeDocument(entryID: String, generation: Int? = nil) async -> Result<EditorDocumentMutationResult, EditorBridgeError> {
        var payload: [String: Any] = ["entryID": entryID]
        if let generation {
            payload["generation"] = generation
        }
        return await callDecodable(
            "return window.redeEditor.closeDocument(payload);",
            arguments: ["payload": payload]
        )
    }

    func applyExternalText(
        entryID: String,
        generation: Int,
        revision: Int,
        text: String
    ) async -> Result<EditorDocumentMutationResult, EditorBridgeError> {
        await callDecodable(
            "return window.redeEditor.applyExternalText(payload);",
            arguments: [
                "payload": [
                    "entryID": entryID,
                    "generation": generation,
                    "revision": revision,
                    "text": text,
                ]
            ]
        )
    }

    func setTheme(_ theme: EditorThemePayload) async -> Result<Void, EditorBridgeError> {
        await callVoid(
            "return window.redeEditor.setTheme(payload);",
            arguments: ["payload": theme.jsObject]
        )
    }

    func setDiagnostics(entryID: String, diagnostics: [EditorDiagnosticPayload]) async -> Result<Void, EditorBridgeError> {
        await callVoid(
            "return window.redeEditor.setDiagnostics(payload);",
            arguments: [
                "payload": [
                    "entryID": entryID,
                    "diagnostics": diagnostics.map(\.jsObject),
                ]
            ]
        )
    }

    func executeCommand(_ command: String, payload: [String: Any] = [:]) async -> Result<EditorCommandResult, EditorBridgeError> {
        var args: [String: Any] = ["command": command]
        if !payload.isEmpty {
            args["payload"] = payload
        }
        return await callDecodable(
            "return window.redeEditor.executeCommand(args);",
            arguments: ["args": args]
        )
    }

    func requestSnapshot(confirmedRevisions: [String: EditorDocumentVersion]) async -> Result<EditorSnapshotResponse, EditorBridgeError> {
        let encoded = confirmedRevisions.mapValues(\.jsObject)
        let result: Result<EditorSnapshotResponse, EditorBridgeError> = await callDecodable(
            "return window.redeEditor.requestSnapshot(payload);",
            arguments: ["payload": ["confirmedRevisions": encoded]]
        )
        if case .success(let response) = result,
           let expectedSession = activeSessionID,
           response.sessionID != expectedSession {
            return .failure(.staleSession)
        }
        return result
    }

    func lockForSave(confirmedRevisions: [String: EditorDocumentVersion]) async -> Result<EditorSaveLockResponse, EditorBridgeError> {
        let encoded = confirmedRevisions.mapValues(\.jsObject)
        let result: Result<EditorSaveLockResponse, EditorBridgeError> = await callDecodable(
            "return window.redeEditor.lockForSave(payload);",
            arguments: ["payload": ["confirmedRevisions": encoded]]
        )
        if case .success(let response) = result,
           let expectedSession = activeSessionID,
           response.sessionID != expectedSession {
            return .failure(.staleSession)
        }
        return result
    }

    func releaseSaveLock() async -> Result<Void, EditorBridgeError> {
        await callVoid("return window.redeEditor.releaseSaveLock();")
    }

    func captureViewStates() async -> Result<EditorCaptureViewStatesResponse, EditorBridgeError> {
        let result: Result<EditorCaptureViewStatesResponse, EditorBridgeError> = await callDecodable(
            "return window.redeEditor.captureViewStates();"
        )
        if case .success(let response) = result,
           let expectedSession = activeSessionID,
           response.sessionID != expectedSession {
            return .failure(.staleSession)
        }
        return result
    }

    func buildPreviewProjection(
        entryID: String,
        projectionRevision: Int,
        docGeneration: Int?,
        docRevision: Int?,
        text: String,
        isXHTML: Bool
    ) async -> Result<EditorPreviewProjectionPayload, EditorBridgeError> {
        var payload: [String: Any] = [
            "entryID": entryID,
            "revision": projectionRevision,
            "projectionRevision": projectionRevision,
            "text": text,
            "isXHTML": isXHTML,
        ]
        if let docGeneration {
            payload["docGeneration"] = docGeneration
        }
        if let docRevision {
            payload["docRevision"] = docRevision
        }
        return await callDecodable(
            "return window.redeEditor.buildPreviewProjection(payload);",
            arguments: ["payload": payload]
        )
    }

    func focus() async -> Result<Void, EditorBridgeError> {
        webView.window?.makeFirstResponder(webView)
        return await callVoid("return window.redeEditor.focus();")
    }

    private func callVoid(_ script: String, arguments: [String: Any] = [:]) async -> Result<Void, EditorBridgeError> {
        guard isReady else { return .failure(.notReady) }
        do {
            _ = try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
            return .success(())
        } catch {
            Self.log.error("JS call failed: \(error.localizedDescription, privacy: .public)")
            return .failure(.javascriptError(error.localizedDescription))
        }
    }

    private func callDecodable<T: Decodable>(
        _ script: String,
        arguments: [String: Any] = [:]
    ) async -> Result<T, EditorBridgeError> {
        guard isReady else { return .failure(.notReady) }
        do {
            let raw = try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
            guard let raw else {
                return .failure(.invalidResponse("empty result"))
            }
            guard JSONSerialization.isValidJSONObject(raw) else {
                return .failure(.invalidResponse("non-JSON result"))
            }
            let data = try JSONSerialization.data(withJSONObject: raw)
            let decoded = try JSONDecoder().decode(T.self, from: data)
            return .success(decoded)
        } catch let error as EditorBridgeError {
            return .failure(error)
        } catch {
            Self.log.error("JS decodable call failed: \(error.localizedDescription, privacy: .public)")
            return .failure(.javascriptError(error.localizedDescription))
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme?.lowercased() == EditorAppResourceSchemeHandler.scheme {
            return .allow
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        hasStartedLoad = false
        activeSessionID = nil
        Self.log.error("SourceWebView content process terminated")
        onWebProcessTerminated?()
    }

    fileprivate func handleMessage(_ body: Any) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String
        else { return }

        if type == "ready" {
            guard let sessionID = dict["sessionID"] as? String else { return }
            activeSessionID = sessionID
            isReady = true
            let continuations = readyContinuations
            readyContinuations.removeAll()
            for continuation in continuations {
                continuation.resume()
            }
            onEvent?(.ready(sessionID: sessionID))
            return
        }

        guard let sessionID = dict["sessionID"] as? String,
              sessionID == activeSessionID
        else { return }

        switch type {
        case "documentChanged":
            guard let entryID = dict["entryID"] as? String,
                  let generation = (dict["generation"] as? NSNumber)?.intValue,
                  let revision = (dict["revision"] as? NSNumber)?.intValue
            else { return }
            onEvent?(.documentChanged(sessionID: sessionID, entryID: entryID, generation: generation, revision: revision))

        case "documentSnapshot":
            guard let entryID = dict["entryID"] as? String,
                  let generation = (dict["generation"] as? NSNumber)?.intValue,
                  let revision = (dict["revision"] as? NSNumber)?.intValue,
                  let text = dict["text"] as? String
            else { return }
            onEvent?(.documentSnapshot(sessionID: sessionID, entryID: entryID, generation: generation, revision: revision, text: text))

        case "selectionChanged":
            guard let entryID = dict["entryID"] as? String,
                  let line = (dict["line"] as? NSNumber)?.intValue,
                  let column = (dict["column"] as? NSNumber)?.intValue,
                  let offset = (dict["offset"] as? NSNumber)?.intValue
            else { return }
            let docGeneration = (dict["docGeneration"] as? NSNumber)?.intValue
            let docRevision = (dict["docRevision"] as? NSNumber)?.intValue
            let blockID = dict["blockID"] as? String
            onEvent?(.selectionChanged(
                sessionID: sessionID,
                entryID: entryID,
                docGeneration: docGeneration,
                docRevision: docRevision,
                line: line,
                column: column,
                offset: offset,
                blockID: blockID
            ))

        case "viewportChanged":
            guard let entryID = dict["entryID"] as? String,
                  let scrollTop = (dict["scrollTop"] as? NSNumber)?.doubleValue,
                  let scrollLeft = (dict["scrollLeft"] as? NSNumber)?.doubleValue
            else { return }
            onEvent?(.viewportChanged(
                sessionID: sessionID,
                entryID: entryID,
                scrollTop: scrollTop,
                scrollLeft: scrollLeft
            ))

        case "historyChanged":
            guard let entryID = dict["entryID"] as? String,
                  let canUndo = (dict["canUndo"] as? NSNumber)?.boolValue,
                  let canRedo = (dict["canRedo"] as? NSNumber)?.boolValue
            else { return }
            onEvent?(.historyChanged(sessionID: sessionID, entryID: entryID, canUndo: canUndo, canRedo: canRedo))

        case "compositionChanged":
            guard let entryID = dict["entryID"] as? String,
                  let composing = (dict["composing"] as? NSNumber)?.boolValue
            else { return }
            onEvent?(.compositionChanged(sessionID: sessionID, entryID: entryID, composing: composing))

        default:
            break
        }
    }
}

private final class EditorBridgeMessageRelay: NSObject, WKScriptMessageHandler {
    weak var bridge: CodeMirrorBridge?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        bridge?.handleMessage(message.body)
    }
}
