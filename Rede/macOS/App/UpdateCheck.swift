import SwiftUI
import Sparkle

@Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    nonisolated private static let betaChannel = "beta"
    nonisolated private static let receiveBetaKey = "receiveBetaUpdates"

    @ObservationIgnored
    private var controller: SPUStandardUpdaterController!
    @ObservationIgnored
    private var betaCheckTask: Task<Void, Never>?

    var receiveBetaUpdates: Bool {
        didSet {
            guard receiveBetaUpdates != oldValue else { return }
            UserDefaults.standard.set(receiveBetaUpdates, forKey: Self.receiveBetaKey)
            scheduleBetaCheckIfNeeded()
        }
    }

    var updater: SPUUpdater { controller.updater }

    override init() {
        self.receiveBetaUpdates = UserDefaults.standard.bool(forKey: Self.receiveBetaKey)
        super.init()
        #if DEBUG
        let startingUpdater = false
        #else
        let startingUpdater = true
        #endif
        self.controller = SPUStandardUpdaterController(
            startingUpdater: startingUpdater,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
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
            self.controller.updater.checkForUpdatesInBackground()
        }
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
