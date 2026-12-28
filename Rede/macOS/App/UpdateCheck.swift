import AppKit
import SwiftUI
import Sparkle

@Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    nonisolated private static let betaChannel = "beta"
    nonisolated private static let receiveBetaKey = "receiveBetaUpdates"

    @ObservationIgnored
    private var userDriver: UpdateUserDriver!
    @ObservationIgnored
    private var updaterInstance: SPUUpdater!
    @ObservationIgnored
    private var betaCheckTask: Task<Void, Never>?

    var receiveBetaUpdates: Bool {
        didSet {
            guard receiveBetaUpdates != oldValue else { return }
            UserDefaults.standard.set(receiveBetaUpdates, forKey: Self.receiveBetaKey)
            scheduleBetaCheckIfNeeded()
        }
    }

    var updater: SPUUpdater { updaterInstance }

    override init() {
        self.receiveBetaUpdates = UserDefaults.standard.bool(forKey: Self.receiveBetaKey)
        super.init()
        let driver = UpdateUserDriver(hostBundle: .main)
        self.userDriver = driver
        self.updaterInstance = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: driver,
            delegate: self
        )
        #if !DEBUG
        try? updaterInstance.start()
        #endif
    }

    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UserDefaults.standard.bool(forKey: Self.receiveBetaKey) ? [Self.betaChannel] : []
    }

    private func scheduleBetaCheckIfNeeded() {
        betaCheckTask?.cancel()
        betaCheckTask = nil
        guard receiveBetaUpdates else { return }
        betaCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.receiveBetaUpdates else { return }
            self.updaterInstance.checkForUpdatesInBackground()
        }
    }
}

@MainActor
private final class UpdateUserDriver: NSObject, SPUUserDriver {
    private static let downloadProgressWeight = 0.85

    private let hostBundle: Bundle
    private let standardDriver: SPUStandardUserDriver
    private let byteCountFormatter: ByteCountFormatter

    private var statusController: UpdateStatusWindowController?
    private var cancellation: (() -> Void)?
    private var installUpdateHandler: ((SPUUserUpdateChoice) -> Void)?
    private var retryTerminatingApplication: (() -> Void)?
    private var expectedContentLength: UInt64 = 0
    private var bytesDownloaded: UInt64 = 0
    private var currentProgress: Double = 0
    private var extractionBaseProgress: Double = 0
    private var isDownloading = false
    private var lastAlertCenter: NSPoint?

    init(hostBundle: Bundle) {
        self.hostBundle = hostBundle
        self.standardDriver = SPUStandardUserDriver(hostBundle: hostBundle, delegate: nil)
        let formatter = ByteCountFormatter()
        formatter.zeroPadsFractionDigits = true
        self.byteCountFormatter = formatter
        super.init()
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standardDriver.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        standardDriver.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        standardDriver.showUpdateFound(with: appcastItem, state: state) { [weak self] choice in
            if let frame = NSApp.windows.first(where: { $0.identifier?.rawValue == "SUUpdateAlert2" })?.frame {
                self?.lastAlertCenter = NSPoint(x: frame.midX, y: frame.midY)
            }
            reply(choice)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        standardDriver.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        standardDriver.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        standardDriver.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        resetStatusWindow()
        standardDriver.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        bytesDownloaded = 0
        expectedContentLength = 0
        currentProgress = 0
        extractionBaseProgress = 0
        isDownloading = true

        let controller = ensureStatusController(closable: false)
        controller.setTitle("正在下载更新…")
        controller.setStatusText(nil)
        controller.setIndeterminate(false)
        controller.setProgress(0)
        controller.setButton(title: "取消", enabled: true, isDefault: false, target: self, action: #selector(cancelDownload(_:)))
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        self.expectedContentLength = expectedContentLength
        if expectedContentLength == 0 {
            statusController?.setIndeterminate(true)
        }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        bytesDownloaded += length

        if expectedContentLength > 0 {
            let fraction = min(Double(bytesDownloaded) / Double(expectedContentLength), 1.0)
            let mapped = fraction * Self.downloadProgressWeight
            currentProgress = max(currentProgress, mapped)
            statusController?.setProgress(currentProgress)

            let downloadedText = byteCountFormatter.string(fromByteCount: Int64(bytesDownloaded))
            let totalText = byteCountFormatter.string(fromByteCount: Int64(max(bytesDownloaded, expectedContentLength)))
            statusController?.setStatusText("\(downloadedText) / \(totalText)")
        } else {
            let downloadedText = byteCountFormatter.string(fromByteCount: Int64(bytesDownloaded))
            statusController?.setStatusText("已下载 \(downloadedText)")
        }
    }

    func showDownloadDidStartExtractingUpdate() {
        cancellation = nil

        let controller = ensureStatusController(closable: false)
        controller.setTitle("正在解压更新…")
        controller.setStatusText(nil)
        controller.setButton(title: "取消", enabled: false, isDefault: false, target: nil, action: nil)

        if isDownloading && expectedContentLength > 0 {
            extractionBaseProgress = max(currentProgress, Self.downloadProgressWeight)
            currentProgress = extractionBaseProgress
            controller.setIndeterminate(false)
            controller.setProgress(currentProgress)
        } else {
            extractionBaseProgress = 0
            currentProgress = 0
            controller.setIndeterminate(false)
            controller.setProgress(0)
        }
        isDownloading = false
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        let clamped = min(max(progress, 0), 1)
        let mapped = extractionBaseProgress + (1.0 - extractionBaseProgress) * clamped
        currentProgress = max(currentProgress, mapped)
        statusController?.setProgress(currentProgress)
    }

    func showReady(toInstallAndRelaunch installUpdateHandler: @escaping (SPUUserUpdateChoice) -> Void) {
        self.installUpdateHandler = installUpdateHandler
        showReadyToInstall(action: #selector(installAndRestart(_:)), closable: false)
        NSApp.requestUserAttention(.informationalRequest)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        if applicationTerminated {
            let controller = ensureStatusController(closable: false)
            controller.setTitle("正在安装更新…")
            controller.setStatusText(nil)
            controller.setIndeterminate(true)
            controller.setButtonEnabled(false)
        } else {
            statusController?.close()
            statusController = nil
            self.retryTerminatingApplication = retryTerminatingApplication
        }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        resetStatusWindow()
        standardDriver.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func dismissUpdateInstallation() {
        resetStatusWindow()
        standardDriver.dismissUpdateInstallation()
    }

    func showUpdateInFocus() {
        if let statusController {
            statusController.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else if retryTerminatingApplication != nil {
            showReadyToInstall(action: #selector(retryTermination(_:)), closable: true)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            standardDriver.showUpdateInFocus()
        }
    }

    private func ensureStatusController(closable: Bool) -> UpdateStatusWindowController {
        if let statusController {
            return statusController
        }
        let appName = hostBundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? hostBundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Rede"
        let controller = UpdateStatusWindowController(
            windowTitle: "正在更新 \(appName)",
            centerPoint: lastAlertCenter,
            closable: closable
        )
        statusController = controller
        controller.showWindow(self)
        return controller
    }

    private func showReadyToInstall(action: Selector, closable: Bool) {
        let controller = ensureStatusController(closable: closable)
        currentProgress = 1.0
        controller.setTitle("准备安装")
        controller.setStatusText(nil)
        controller.setIndeterminate(false)
        controller.setProgress(1.0)
        controller.setButton(title: "安装并重新启动", enabled: true, isDefault: true, target: self, action: action)
    }

    private func resetStatusWindow() {
        statusController?.close()
        statusController = nil
        cancellation = nil
        installUpdateHandler = nil
        retryTerminatingApplication = nil
        expectedContentLength = 0
        bytesDownloaded = 0
        currentProgress = 0
        extractionBaseProgress = 0
        isDownloading = false
        lastAlertCenter = nil
    }

    @objc private func cancelDownload(_ sender: Any?) {
        let handler = cancellation
        cancellation = nil
        handler?()
    }

    @objc private func installAndRestart(_ sender: Any?) {
        let handler = installUpdateHandler
        installUpdateHandler = nil
        handler?(.install)
    }

    @objc private func retryTermination(_ sender: Any?) {
        retryTerminatingApplication?()
    }
}

@MainActor
private final class UpdateStatusWindowController: NSWindowController {
    private let titleField = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let statusTextField = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)

    init(windowTitle: String, centerPoint: NSPoint?, closable: Bool) {
        var styleMask: NSWindow.StyleMask = [.titled, .miniaturizable]
        if closable {
            styleMask.insert(.closable)
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 107),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("RedeUpdateStatus")
        window.title = windowTitle
        window.isReleasedWhenClosed = false
        window.allowsToolTipsWhenApplicationIsInactive = false
        window.autorecalculatesKeyViewLoop = false
        window.collectionBehavior = .fullScreenAuxiliary
        window.contentMinSize = NSSize(width: 213, height: 107)

        super.init(window: window)
        shouldCascadeWindows = false

        setupContent(in: window)
        if let centerPoint {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: centerPoint.x - size.width / 2, y: centerPoint.y - size.height / 2))
        } else {
            window.center()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    private func setupContent(in window: NSWindow) {
        guard let contentView = window.contentView else { return }

        let imageView = NSImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.refusesFirstResponder = true
        imageView.imageAlignment = .alignLeft
        imageView.imageScaling = .scaleAxesIndependently
        imageView.image = NSApp.applicationIconImage
        contentView.addSubview(imageView)

        let statusContainer = NSView()
        statusContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(statusContainer)

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.focusRingType = .none
        titleField.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        titleField.textColor = .controlTextColor
        titleField.setContentHuggingPriority(.defaultHigh, for: .vertical)
        titleField.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusContainer.addSubview(titleField)

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.style = .bar
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.doubleValue = 0
        progressBar.isIndeterminate = false
        progressBar.setContentHuggingPriority(.defaultHigh, for: .vertical)
        statusContainer.addSubview(progressBar)

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.controlSize = .large
        actionButton.setContentHuggingPriority(.defaultHigh, for: .vertical)
        contentView.addSubview(actionButton)

        statusTextField.translatesAutoresizingMaskIntoConstraints = false
        statusTextField.font = .monospacedDigitSystemFont(ofSize: 0, weight: .regular)
        statusTextField.focusRingType = .none
        statusTextField.textColor = .controlTextColor
        statusTextField.isHidden = true
        statusTextField.setContentHuggingPriority(.defaultHigh, for: .vertical)
        statusTextField.setContentCompressionResistancePriority(.required, for: .horizontal)
        contentView.addSubview(statusTextField)

        NSLayoutConstraint.activate([
            titleField.topAnchor.constraint(equalTo: statusContainer.topAnchor),
            titleField.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor),
            titleField.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor),

            progressBar.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 8),
            progressBar.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor),
            progressBar.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor),

            imageView.widthAnchor.constraint(equalToConstant: 64),
            imageView.heightAnchor.constraint(equalToConstant: 64),
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            statusContainer.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
            statusContainer.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
            statusContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            statusTextField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
            statusTextField.firstBaselineAnchor.constraint(equalTo: actionButton.firstBaselineAnchor),

            actionButton.topAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: 8),
            actionButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            actionButton.leadingAnchor.constraint(greaterThanOrEqualTo: statusTextField.trailingAnchor, constant: 25),
            actionButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            actionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
        ])
    }

    func setTitle(_ title: String) {
        titleField.stringValue = title
    }

    func setStatusText(_ text: String?) {
        statusTextField.stringValue = text ?? ""
        statusTextField.isHidden = text == nil
    }

    func setIndeterminate(_ indeterminate: Bool) {
        if progressBar.isIndeterminate != indeterminate {
            progressBar.isIndeterminate = indeterminate
        }
        if indeterminate {
            progressBar.startAnimation(self)
        } else {
            progressBar.stopAnimation(self)
        }
    }

    func setProgress(_ value: Double) {
        progressBar.doubleValue = min(max(value, 0), 1)
    }

    func setButton(title: String, enabled: Bool, isDefault: Bool, target: AnyObject?, action: Selector?) {
        actionButton.title = title
        actionButton.target = target
        actionButton.action = action
        actionButton.keyEquivalent = isDefault ? "\r" : ""
        actionButton.isEnabled = enabled
    }

    func setButtonEnabled(_ enabled: Bool) {
        actionButton.isEnabled = enabled
    }
}

@Observable
final class CheckForUpdatesViewModel {
    var canCheckForUpdates = false
    private var observation: NSKeyValueObservation?

    init(updater: SPUUpdater) {
        observation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.canCheckForUpdates = updater.canCheckForUpdates
            }
        }
    }
}

struct CheckForUpdatesView: View {
    let updater: SPUUpdater
    @State private var model: CheckForUpdatesViewModel

    init(updater: SPUUpdater) {
        self.updater = updater
        _model = State(initialValue: CheckForUpdatesViewModel(updater: updater))
    }

    var body: some View {
        Button("检查更新", action: updater.checkForUpdates)
            .disabled(!model.canCheckForUpdates)
    }
}
