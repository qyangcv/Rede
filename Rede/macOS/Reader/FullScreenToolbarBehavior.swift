import AppKit
import SwiftUI

struct FullScreenToolbarBehavior: NSViewRepresentable {
    @Binding var isFullScreen: Bool
    @Binding var screenWidth: CGFloat

    func makeNSView(context: Context) -> ObserverView {
        ObserverView(onFullScreenChange: { fullScreen in
            if isFullScreen != fullScreen {
                isFullScreen = fullScreen
            }
        }, onScreenWidthChange: { width in
            if screenWidth != width {
                screenWidth = width
            }
        })
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        private let onFullScreenChange: (Bool) -> Void
        private let onScreenWidthChange: (CGFloat) -> Void
        private weak var observedWindow: NSWindow?
        private var delegateProxy: FullScreenDelegateProxy?

        init(onFullScreenChange: @escaping (Bool) -> Void, onScreenWidthChange: @escaping (CGFloat) -> Void) {
            self.onFullScreenChange = onFullScreenChange
            self.onScreenWidthChange = onScreenWidthChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        isolated deinit {
            detach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observedWindow else { return }
            detach()
            guard let window else { return }
            observedWindow = window
            installDelegate(on: window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.observedWindow === window else { return }
                self.installDelegate(on: window)
            }
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(handleWillEnterFullScreen),
                                      name: NSWindow.willEnterFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleWillExitFullScreen),
                                      name: NSWindow.willExitFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleDidExitFullScreen),
                                      name: NSWindow.didExitFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleScreenChange),
                                      name: NSWindow.didChangeScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(handleScreenChange),
                                      name: NSApplication.didChangeScreenParametersNotification, object: nil)
            let fullScreen = window.styleMask.contains(.fullScreen)
            let width = window.screen?.frame.width ?? NSScreen.main?.frame.width ?? 0
            DispatchQueue.main.async { [weak self] in
                self?.onFullScreenChange(fullScreen)
                self?.onScreenWidthChange(width)
            }
        }

        private func installDelegate(on window: NSWindow) {
            if let existing = delegateProxy, window.delegate === existing { return }
            let proxy = FullScreenDelegateProxy(target: window.delegate)
            delegateProxy = proxy
            window.delegate = proxy
        }

        private func detach() {
            NotificationCenter.default.removeObserver(self)
            if let window = observedWindow, let proxy = delegateProxy, window.delegate === proxy {
                window.delegate = proxy.target
            }
            delegateProxy = nil
            observedWindow = nil
        }

        @objc private func handleWillEnterFullScreen(_ notification: Notification) {
            onFullScreenChange(true)
        }

        @objc private func handleWillExitFullScreen(_ notification: Notification) {
            onFullScreenChange(false)
        }

        @objc private func handleDidExitFullScreen(_ notification: Notification) {
            onFullScreenChange(false)
        }

        @objc private func handleScreenChange(_ notification: Notification) {
            let width = observedWindow?.screen?.frame.width ?? NSScreen.main?.frame.width ?? 0
            onScreenWidthChange(width)
        }
    }

    final class FullScreenDelegateProxy: NSObject, NSWindowDelegate {
        nonisolated(unsafe) weak var target: (any NSWindowDelegate)?

        init(target: (any NSWindowDelegate)?) {
            self.target = target
            super.init()
        }

        override nonisolated func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(NSWindowDelegate.window(_:willUseFullScreenPresentationOptions:)) {
                return true
            }
            return target?.responds(to: aSelector) ?? super.responds(to: aSelector)
        }

        override nonisolated func forwardingTarget(for aSelector: Selector!) -> Any? {
            if aSelector == #selector(NSWindowDelegate.window(_:willUseFullScreenPresentationOptions:)) {
                return self
            }
            if let target, target.responds(to: aSelector) {
                return target
            }
            return super.forwardingTarget(for: aSelector)
        }

        func window(_ window: NSWindow,
                    willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = [])
            -> NSApplication.PresentationOptions {
            let base = target?.window?(window, willUseFullScreenPresentationOptions: proposedOptions) ?? proposedOptions
            return base.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
        }
    }
}
