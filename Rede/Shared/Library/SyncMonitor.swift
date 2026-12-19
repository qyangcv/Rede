import Foundation
import CloudKit
import CoreData
import SwiftData
import Observation
import os

@Observable
final class SyncMonitor {
    static let shared = SyncMonitor()
    static let didImport = Notification.Name("SyncMonitor.didImport")
    private static let log = Logger(subsystem: "Rede", category: "Sync")

    enum Status: Equatable {
        case off
        case noAccount
        case syncing
        case synced
        case failed(String)
    }

    private(set) var lastSynced: Date?
    private var accountAvailable: Bool?
    private var running: [UUID: NSPersistentCloudKitContainer.EventType] = [:]
    private var failures: [NSPersistentCloudKitContainer.EventType: String] = [:]
    private var pendingSave: Date?
    @ObservationIgnored private var exportTimer: Timer?
    @ObservationIgnored private var exportCompletion: (() -> Void)?

    private init() {}

    enum ImportPhase {
        case syncing, done, problem

        var title: String {
            switch self {
            case .syncing: "正在从 iCloud 同步"
            case .done: "已同步"
            case .problem: "iCloud 同步出错"
            }
        }

        var symbol: String {
            switch self {
            case .syncing: "arrow.trianglehead.2.clockwise.rotate.90.icloud"
            case .done: "checkmark.icloud"
            case .problem: "exclamationmark.icloud"
            }
        }
    }

    var importActivity: ImportPhase? {
        if hasProblem { return .problem }
        return running.values.contains(.import) ? .syncing : nil
    }

    func updateImportIndicator(from phase: ImportPhase?, show: (ImportPhase?) -> Void) async {
        if let activity = importActivity {
            show(activity)
            return
        }
        guard phase == .syncing else { show(nil); return }
        do {
            try await Task.sleep(for: .seconds(1))
            guard importActivity == nil else { return }
            show(.done)
            try await Task.sleep(for: .seconds(2))
            show(nil)
        } catch {}
    }

    var status: Status {
        guard CloudSync.isActive else { return .off }
        if accountAvailable == false { return .noAccount }
        if let failure = failures.values.first { return .failed(failure) }
        return pendingSave == nil && running.isEmpty && lastSynced != nil ? .synced : .syncing
    }

    var hasProblem: Bool {
        switch status {
        case .noAccount, .failed: true
        case .off, .syncing, .synced: false
        }
    }

    var summary: String {
        switch status {
        case .off: "未开启"
        case .noAccount: "未登录 iCloud，或在系统设置中关闭了 Rede 的 iCloud"
        case .syncing: "正在同步"
        case .synced: "已同步"
        case .failed(let message): message
        }
    }

    func start() {
        guard CloudSync.isActive else { return }
        let center = NotificationCenter.default
        center.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { notification in
            guard let context = notification.object as? ModelContext else { return }
            let id = ObjectIdentifier(context)
            MainActor.assumeIsolated {
                if id == ObjectIdentifier(ModelContainer.library.mainContext) { self.pendingSave = .now }
            }
        }
        center.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification,
                           object: nil, queue: .main) { notification in
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event else { return }
            MainActor.assumeIsolated { self.receive(event) }
        }
        center.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.refreshAccount() }
        }
        refreshAccount()
    }

    var needsExport: Bool {
        accountAvailable != false && (pendingSave != nil || running.values.contains(.export))
    }

    func waitForExport(timeout: TimeInterval, completion: @escaping () -> Void) {
        exportTimer?.invalidate()
        exportCompletion = completion
        let timer = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishWaiting() }
        }
        exportTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func cancelWait() {
        exportTimer?.invalidate()
        exportTimer = nil
        exportCompletion = nil
    }

    private func finishWaiting() {
        let completion = exportCompletion
        cancelWait()
        completion?()
    }

    private func refreshAccount() {
        Task {
            guard let status = try? await CKContainer(identifier: CloudSync.container).accountStatus() else { return }
            accountAvailable = status == .available
            if !needsExport { finishWaiting() }
        }
    }

    private func receive(_ event: NSPersistentCloudKitContainer.Event) {
        guard let end = event.endDate else {
            running[event.identifier] = event.type
            return
        }
        running[event.identifier] = nil

        if event.succeeded {
            Self.log.info("\(event.description, privacy: .public)")
            failures[event.type] = nil
            if event.type == .export, let pendingSave, event.startDate >= pendingSave {
                self.pendingSave = nil
            }
            if event.type != .setup { lastSynced = end }
            if event.type == .import { NotificationCenter.default.post(name: Self.didImport, object: nil) }
        } else {
            Self.log.error("\(event.description, privacy: .public) error=\(String(describing: event.error), privacy: .public)")
            failures[event.type] = event.error.map(Self.describe) ?? "同步失败"
        }
        if event.type == .export, !event.succeeded || !needsExport { finishWaiting() }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        let innermost = underlying(of: error)
        switch innermost.code {
        case .quotaExceeded: return "iCloud 空间已满"
        case .notAuthenticated: return "未登录 iCloud"
        case .networkUnavailable, .networkFailure: return "网络不可用"
        case .serverRejectedRequest, .invalidArguments: return "服务暂时不可用，请稍后重试"
        default: return innermost.localizedDescription
        }
    }

    nonisolated private static func underlying(of error: CKError) -> CKError {
        var current = error
        for _ in 0..<5 {
            let partial = current.partialErrorsByItemID?.values.compactMap { $0 as? CKError }.first
            guard let next = partial ?? current.userInfo[NSUnderlyingErrorKey] as? CKError else { return current }
            current = next
        }
        return current
    }
}
