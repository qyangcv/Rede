import UIKit

final class BackgroundUpload {
    static let shared = BackgroundUpload()

    private var task: UIBackgroundTaskIdentifier = .invalid

    private init() {}

    func begin() {
        guard SyncMonitor.shared.needsExport, task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "iCloud 上传") { [weak self] in
            self?.end()
        }
        guard task != .invalid else { return }
        SyncMonitor.shared.waitForExport(timeout: 25) { [weak self] in self?.end() }
    }

    func end() {
        guard task != .invalid else { return }
        SyncMonitor.shared.cancelWait()
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
