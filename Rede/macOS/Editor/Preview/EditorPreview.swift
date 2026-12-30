import Foundation
import WebKit

@MainActor
final class EditorPreview: NSObject, WKNavigationDelegate {
    private static let messageChannel = "previewBridge"

    let webView: PreviewWebView
    let schemeHandler: PreviewSchemeHandler

    var onBlockClick: ((String, Int) -> Void)?
    var onNavigateInternalLink: ((String, String?) -> Void)?
    var onScrollChange: ((Double) -> Void)?
    var onRestoredLoadFinished: (() -> Void)?

    private(set) var currentPath: String?
    private(set) var currentProjectionRevision: Int = 0
    private(set) var currentWorkspaceRevision: Int = 0
    private(set) var lastKnownScrollY: Double = 0
    private var activePreviewURL: URL?
    private var loadSequence = 0
    private var navigationRevisions: [ObjectIdentifier: Int] = [:]
    private var pendingScrollBlockID: String?
    private var pendingHighlightOnlyBlockID: String?
    private var pendingScrollY: Double?
    private var isRestoringInitialScrollLoad = false
    private var isLoading = false

    init(workspaceID: String) {
        let schemeHandler = PreviewSchemeHandler(workspaceID: workspaceID)
        self.schemeHandler = schemeHandler

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: PreviewSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false

        let relay = PreviewMessageRelay()
        configuration.userContentController.add(relay, contentWorld: .defaultClient, name: Self.messageChannel)
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.helperScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        ))

        self.webView = PreviewWebView(frame: .zero, configuration: configuration)

        super.init()

        relay.owner = self
        webView.navigationDelegate = self
    }

    func updateRevision(
        workspaceRevision: Int,
        projection: PreviewProjection?,
        resolveResource: @escaping (String) -> (data: Data, mimeType: String)?,
        preserveScroll: Bool,
        highlightBlockID: String? = nil,
        initialScrollY: Double? = nil,
        restoreHighlightBlockID: String? = nil
    ) {
        guard let projection else {
            return
        }

        let authority = schemeHandler.authority(
            workspaceRevision: workspaceRevision,
            projectionRevision: projection.revision
        )
        let state = PreviewSchemeHandler.RevisionState(
            authority: authority,
            workspaceRevision: workspaceRevision,
            projectionRevision: projection.revision,
            projection: projection,
            resolveResource: resolveResource
        )
        schemeHandler.update(state: state)

        guard let targetURL = schemeHandler.previewURL(
            workspaceRevision: workspaceRevision,
            projectionRevision: projection.revision,
            path: projection.path
        ) else { return }

        let sameDocument = currentPath == projection.path
        currentPath = projection.path
        currentProjectionRevision = projection.revision
        currentWorkspaceRevision = workspaceRevision
        pendingScrollBlockID = initialScrollY == nil ? highlightBlockID : nil
        pendingHighlightOnlyBlockID = restoreHighlightBlockID
        loadSequence += 1
        let capturedSequence = loadSequence

        if let initialScrollY {
            pendingScrollY = max(0, initialScrollY)
            lastKnownScrollY = max(0, initialScrollY)
            isRestoringInitialScrollLoad = true
            startLoad(url: targetURL, projectionRevision: projection.revision)
        } else if sameDocument && preserveScroll {
            isRestoringInitialScrollLoad = false
            Task { [weak self] in
                guard let self else { return }
                let scrollY = await self.captureScrollY()
                guard self.loadSequence == capturedSequence else { return }
                self.pendingScrollY = scrollY
                self.startLoad(url: targetURL, projectionRevision: projection.revision)
            }
        } else {
            pendingScrollY = nil
            lastKnownScrollY = 0
            isRestoringInitialScrollLoad = false
            startLoad(url: targetURL, projectionRevision: projection.revision)
        }
    }

    func reloadForStylesheetChange(
        workspaceRevision: Int,
        projection: PreviewProjection,
        resolveResource: @escaping (String) -> (data: Data, mimeType: String)?
    ) {
        updateRevision(
            workspaceRevision: workspaceRevision,
            projection: projection,
            resolveResource: resolveResource,
            preserveScroll: true,
            highlightBlockID: nil
        )
    }

    func scrollToBlock(_ blockID: String) {
        pendingScrollBlockID = blockID
        guard !isLoading else { return }
        applyScrollToBlock(blockID)
    }

    func clear() {
        loadSequence += 1
        currentPath = nil
        currentProjectionRevision = 0
        lastKnownScrollY = 0
        activePreviewURL = nil
        navigationRevisions.removeAll()
        pendingScrollBlockID = nil
        pendingHighlightOnlyBlockID = nil
        pendingScrollY = nil
        isLoading = false
        webView.loadHTMLString("", baseURL: nil)
    }

    private func startLoad(url: URL, projectionRevision: Int) {
        activePreviewURL = url
        isLoading = true
        if let navigation = webView.load(URLRequest(url: url)) {
            navigationRevisions[ObjectIdentifier(navigation)] = projectionRevision
        }
    }

    func captureScrollY() async -> Double? {
        guard currentPath != nil else { return nil }
        guard !isLoading else { return pendingScrollY ?? lastKnownScrollY }
        let result = try? await webView.callAsyncJavaScript(
            "return window.scrollY || document.documentElement.scrollTop || 0;",
            arguments: [:],
            in: nil,
            contentWorld: .defaultClient
        )
        if let value = (result as? NSNumber)?.doubleValue {
            lastKnownScrollY = max(0, value)
            return lastKnownScrollY
        }
        return lastKnownScrollY
    }

    private func applyScrollToBlock(_ blockID: String) {
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                "window.__redePreview && window.__redePreview.scrollToBlock(blockID);",
                arguments: ["blockID": blockID],
                in: nil,
                contentWorld: .defaultClient
            )
        }
    }

    private func applyHighlightOnlyBlock(_ blockID: String) {
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                "window.__redePreview && window.__redePreview.highlightBlock(blockID);",
                arguments: ["blockID": blockID],
                in: nil,
                contentWorld: .defaultClient
            )
        }
    }

    private func restoreScrollY(_ y: Double) {
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                "window.scrollTo(0, y);",
                arguments: ["y": y],
                in: nil,
                contentWorld: .defaultClient
            )
        }
    }

    private func configureHelperRevision(_ revision: Int) {
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                "window.__redePreview && window.__redePreview.setRevision(rev);",
                arguments: ["rev": revision],
                in: nil,
                contentWorld: .defaultClient
            )
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let finishedRevision = navigationRevisions.removeValue(forKey: ObjectIdentifier(navigation)),
              finishedRevision == currentProjectionRevision
        else { return }
        isLoading = false
        configureHelperRevision(finishedRevision)
        let wasRestoring = isRestoringInitialScrollLoad
        isRestoringInitialScrollLoad = false
        if let savedY = pendingScrollY {
            pendingScrollY = nil
            restoreScrollY(savedY)
        }
        if let highlightID = pendingHighlightOnlyBlockID {
            pendingHighlightOnlyBlockID = nil
            applyHighlightOnlyBlock(highlightID)
        }
        if let blockID = pendingScrollBlockID {
            pendingScrollBlockID = nil
            applyScrollToBlock(blockID)
        }
        if wasRestoring {
            onRestoredLoadFinished?()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if let failedRevision = navigationRevisions.removeValue(forKey: ObjectIdentifier(navigation)),
           failedRevision == currentProjectionRevision {
            isLoading = false
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if let failedRevision = navigationRevisions.removeValue(forKey: ObjectIdentifier(navigation)),
           failedRevision == currentProjectionRevision {
            isLoading = false
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = false

        guard navigationAction.targetFrame?.isMainFrame == true else {
            return (.cancel, preferences)
        }

        guard let url = navigationAction.request.url else {
            return (.cancel, preferences)
        }

        if url.absoluteString == "about:blank" {
            return (.allow, preferences)
        }

        guard let parsed = schemeHandler.parsedRequest(from: url) else {
            return (.cancel, preferences)
        }

        if navigationAction.navigationType == .linkActivated {
            onNavigateInternalLink?(parsed.path, url.fragment)
            return (.cancel, preferences)
        }

        guard let expectedURL = activePreviewURL,
              url.standardized == expectedURL.standardized
        else {
            return (.cancel, preferences)
        }

        return (.allow, preferences)
    }

    fileprivate func handleBridgeMessage(_ body: Any) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String
        else { return }

        if type == "blockClick",
           let blockID = dict["blockID"] as? String,
           let revision = (dict["previewRevision"] as? NSNumber)?.intValue,
           revision > 0,
           revision == currentProjectionRevision {
            onBlockClick?(blockID, revision)
        } else if type == "scrollChanged",
                  let scrollY = (dict["scrollY"] as? NSNumber)?.doubleValue,
                  let revision = (dict["previewRevision"] as? NSNumber)?.intValue,
                  revision > 0,
                  revision == currentProjectionRevision {
            lastKnownScrollY = max(0, scrollY)
            onScrollChange?(lastKnownScrollY)
        }
    }

    private static let helperScript = """
    (function() {
      if (window.__redePreview) return;
      const MIN_HORIZONTAL_INSET = 14;
      let currentRevision = 0;
      let activeHighlight = null;
      let savedInlinePadding = null;
      let appliedLeft = false;
      let appliedRight = false;

      function parsePx(value) {
        const n = parseFloat(value);
        return Number.isFinite(n) ? n : 0;
      }

      function restorePadding(body) {
        if (!savedInlinePadding) return;
        if (appliedLeft) {
          if (savedInlinePadding.leftValue) {
            body.style.setProperty('padding-left', savedInlinePadding.leftValue, savedInlinePadding.leftPriority);
          } else {
            body.style.removeProperty('padding-left');
          }
          appliedLeft = false;
        }
        if (appliedRight) {
          if (savedInlinePadding.rightValue) {
            body.style.setProperty('padding-right', savedInlinePadding.rightValue, savedInlinePadding.rightPriority);
          } else {
            body.style.removeProperty('padding-right');
          }
          appliedRight = false;
        }
      }

      function ensureHorizontalPadding() {
        const html = document.documentElement;
        const body = document.body;
        if (!html || !body) return;

        restorePadding(body);

        const htmlStyle = window.getComputedStyle(html);
        const bodyStyle = window.getComputedStyle(body);
        const baseBodyPaddingLeft = parsePx(bodyStyle.paddingLeft);
        const baseBodyPaddingRight = parsePx(bodyStyle.paddingRight);
        const baseLeft = parsePx(htmlStyle.paddingLeft) + parsePx(bodyStyle.marginLeft) + baseBodyPaddingLeft;
        const baseRight = parsePx(htmlStyle.paddingRight) + parsePx(bodyStyle.marginRight) + baseBodyPaddingRight;

        const needsLeft = baseLeft < MIN_HORIZONTAL_INSET;
        const needsRight = baseRight < MIN_HORIZONTAL_INSET;

        if (!needsLeft && !needsRight) return;

        if (!savedInlinePadding) {
          savedInlinePadding = {
            leftValue: body.style.getPropertyValue('padding-left'),
            leftPriority: body.style.getPropertyPriority('padding-left'),
            rightValue: body.style.getPropertyValue('padding-right'),
            rightPriority: body.style.getPropertyPriority('padding-right')
          };
        }

        if (needsLeft) {
          const nextLeft = baseBodyPaddingLeft + (MIN_HORIZONTAL_INSET - baseLeft);
          body.style.paddingLeft = nextLeft + 'px';
          appliedLeft = true;
        }
        if (needsRight) {
          const nextRight = baseBodyPaddingRight + (MIN_HORIZONTAL_INSET - baseRight);
          body.style.paddingRight = nextRight + 'px';
          appliedRight = true;
        }
      }

      ensureHorizontalPadding();
      window.addEventListener('load', ensureHorizontalPadding);
      window.addEventListener('resize', ensureHorizontalPadding);

      function ensureHighlightStyle() {
        if (document.getElementById('__rede-preview-style')) return;
        const style = document.createElement('style');
        style.id = '__rede-preview-style';
        style.textContent = '[data-rede-active="true"] { outline: 2px solid rgba(10, 132, 255, 0.55); outline-offset: 2px; border-radius: 3px; transition: outline-color 0.25s ease; }';
        (document.head || document.documentElement).appendChild(style);
      }

      function markActive(el) {
        if (activeHighlight && activeHighlight !== el) {
          activeHighlight.removeAttribute('data-rede-active');
        }
        activeHighlight = el;
        if (el) {
          ensureHighlightStyle();
          el.setAttribute('data-rede-active', 'true');
        }
      }

      function isComfortablyVisible(el) {
        const rect = el.getBoundingClientRect();
        const vh = window.innerHeight || document.documentElement.clientHeight;
        if (rect.height === 0 && rect.width === 0) return true;
        const margin = Math.min(48, vh * 0.12);
        return rect.top >= margin && rect.bottom <= (vh - margin);
      }

      document.addEventListener('click', function(event) {
        if (event.target && event.target.closest && event.target.closest('a[href]')) {
          return;
        }
        const target = event.target && event.target.closest ? event.target.closest('[data-rede-block]') : null;
        if (!target) return;
        const blockID = target.getAttribute('data-rede-block');
        if (!blockID || currentRevision <= 0) return;
        markActive(target);
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.previewBridge) {
          window.webkit.messageHandlers.previewBridge.postMessage({
            type: 'blockClick',
            blockID: blockID,
            previewRevision: currentRevision
          });
        }
      }, true);

      let scrollTimer = null;
      window.addEventListener('scroll', function() {
        if (currentRevision <= 0) return;
        if (scrollTimer !== null) clearTimeout(scrollTimer);
        scrollTimer = setTimeout(function() {
          scrollTimer = null;
          if (currentRevision <= 0) return;
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.previewBridge) {
            window.webkit.messageHandlers.previewBridge.postMessage({
              type: 'scrollChanged',
              scrollY: window.scrollY || document.documentElement.scrollTop || 0,
              previewRevision: currentRevision
            });
          }
        }, 350);
      }, { passive: true });

      window.__redePreview = {
        setRevision: function(rev) {
          currentRevision = rev;
        },
        highlightBlock: function(blockID) {
          if (!blockID) return;
          const escaped = CSS && CSS.escape ? CSS.escape(blockID) : blockID.replace(/"/g, '\\\\"');
          const el = document.querySelector('[data-rede-block="' + escaped + '"]');
          if (!el) return;
          markActive(el);
        },
        scrollToBlock: function(blockID) {
          if (!blockID) return;
          const escaped = CSS && CSS.escape ? CSS.escape(blockID) : blockID.replace(/"/g, '\\\\"');
          const el = document.querySelector('[data-rede-block="' + escaped + '"]');
          if (!el) return;
          markActive(el);
          if (!isComfortablyVisible(el)) {
            el.scrollIntoView({ behavior: 'smooth', block: 'center', inline: 'nearest' });
          }
        }
      };
    })();
    """
}

private final class PreviewMessageRelay: NSObject, WKScriptMessageHandler {
    weak var owner: EditorPreview?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.handleBridgeMessage(message.body)
    }
}
