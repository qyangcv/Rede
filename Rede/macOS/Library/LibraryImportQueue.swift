import CoreGraphics
import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class ImportQueueItem: Identifiable {
    enum State {
        case waiting
        case importing
        case converting(fraction: Double, stage: PdfConversionProgress.Stage)
        case completed
        case failed(Error)
    }

    let id = UUID()
    let url: URL
    let title: String
    let isPDF: Bool
    let category: BookCategory?
    let openAfterImport: Bool
    fileprivate(set) var state: State = .waiting
    fileprivate(set) var pageCount: Int?
    fileprivate let context: ModelContext
    @ObservationIgnored fileprivate var targetFraction: Double = 0
    @ObservationIgnored fileprivate var onOpen: ((Book) -> Void)?

    fileprivate init(url: URL, category: BookCategory?, openAfterImport: Bool,
                     context: ModelContext, onOpen: @escaping (Book) -> Void) {
        self.url = url
        title = url.deletingPathExtension().lastPathComponent
        isPDF = url.pathExtension.lowercased() == "pdf"
        self.category = category
        self.openAfterImport = openAfterImport
        self.context = context
        self.onOpen = openAfterImport ? onOpen : nil
    }

    fileprivate var isConverting: Bool {
        if case .converting = state { return true }
        return false
    }

    fileprivate var failedWhileDisabled: Bool {
        if case .failed(MinerUError.disabled) = state { return true }
        return false
    }

    fileprivate var failureMessage: String? {
        guard case .failed(let error) = state else { return nil }
        return "\(url.lastPathComponent)：\(error.localizedDescription)"
    }

    fileprivate func updateConversion(_ progress: PdfConversionProgress) {
        if progress.totalPages > 0, pageCount != progress.totalPages {
            pageCount = progress.totalPages
        }
        let stage = progress.stage
        guard case .converting(let displayed, let currentStage) = state, stage >= currentStage else { return }
        targetFraction = max(targetFraction, min(progress.fraction, 1))
        if stage > currentStage {
            state = .converting(fraction: displayed, stage: stage)
        }
    }

    var isCancellable: Bool {
        switch state {
        case .waiting, .converting: true
        case .importing, .completed, .failed: false
        }
    }

    var isFinished: Bool {
        switch state {
        case .waiting, .importing, .converting: false
        case .completed, .failed: true
        }
    }
}

@MainActor @Observable
final class LibraryImportQueue {
    private(set) var items: [ImportQueueItem] = []
    private(set) var hasPDFInBatch = false
    private(set) var hasPDFSettingsError = false
    @ObservationIgnored private var pdfTask: Task<Void, Never>?
    @ObservationIgnored private var smoothingTask: Task<Void, Never>?
    @ObservationIgnored private var activePDFID: UUID?
    @ObservationIgnored private var bookTask: Task<Void, Never>?
    @ObservationIgnored private var onFailures: (([String], Bool) -> Void)?
    @ObservationIgnored var onIdle: (() -> Void)?

    var hasItems: Bool { !items.isEmpty }
    var isActive: Bool { items.contains { !$0.isFinished } }
    var totalCount: Int { items.count }
    var completedCount: Int { items.count(where: \.isFinished) }
    var currentIndex: Int { min(completedCount + 1, max(totalCount, 1)) }
    var failedCount: Int { items.count { if case .failed = $0.state { true } else { false } } }
    var succeededCount: Int { items.count { if case .completed = $0.state { true } else { false } } }
    var canCancelAll: Bool { items.count(where: \.isCancellable) >= 2 }

    var overallFraction: Double {
        let progress = items.reduce(0.0) { result, item in
            switch item.state {
            case .waiting: result
            case .importing: result + 0.15
            case .converting(let fraction, _): result + fraction
            case .completed, .failed: result + 1
            }
        }
        return progress / Double(max(totalCount, 1))
    }

    var activePDFItem: ImportQueueItem? {
        items.first { $0.isPDF && !$0.isFinished }
    }

    static func formattedPercent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    func enqueue(_ urls: [URL], category: BookCategory?, openAfterImport: Bool = false,
                 in context: ModelContext, onOpen: @escaping (Book) -> Void,
                 onFailures: @escaping ([String], Bool) -> Void) {
        guard !urls.isEmpty else { return }
        if !isActive { dismissCompleted() }
        self.onFailures = onFailures
        let newItems = urls.map {
            ImportQueueItem(url: $0, category: category, openAfterImport: openAfterImport,
                            context: context, onOpen: onOpen)
        }
        let pdfItems = newItems.filter(\.isPDF)
        if !pdfItems.isEmpty {
            hasPDFInBatch = true
            Task.detached(priority: .utility) {
                for item in pdfItems {
                    let url = item.url
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    guard let count = CGPDFDocument(url as CFURL)?.numberOfPages, count > 0 else { continue }
                    await MainActor.run {
                        if item.pageCount == nil { item.pageCount = count }
                    }
                }
            }
        }
        items.append(contentsOf: newItems)
        if bookTask == nil { bookTask = startNext(isPDF: false) }
        if pdfTask == nil { pdfTask = startNext(isPDF: true) }
    }

    func cancel(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id && $0.isCancellable }) else { return }
        let wasActivePDF = activePDFID == id
        items.removeAll { $0.id == id }
        item.onOpen = nil
        if wasActivePDF {
            cancelPDFTask()
            pdfTask = startNext(isPDF: true)
        }
        finishBatchIfIdle()
    }

    func cancelAll() {
        cancelPDFTask()
        for item in items where item.isCancellable { item.onOpen = nil }
        items.removeAll(where: \.isCancellable)
        finishBatchIfIdle()
    }

    private func cancelPDFTask() {
        let oldTask = pdfTask
        pdfTask = nil
        activePDFID = nil
        oldTask?.cancel()
    }

    func dismissCompleted() {
        guard !isActive else { return }
        hasPDFSettingsError = false
        hasPDFInBatch = false
        items.removeAll()
    }

    private func startNext(isPDF: Bool) -> Task<Void, Never>? {
        guard let item = items.first(where: {
            guard case .waiting = $0.state else { return false }
            return $0.isPDF == isPDF
        }) else { return nil }
        if isPDF {
            activePDFID = item.id
            item.state = .converting(fraction: 0, stage: .localParsing)
            startSmoothingIfNeeded()
        } else {
            item.state = .importing
        }
        return Task {
            await run(item)
            if isPDF {
                guard activePDFID == item.id else { return }
                activePDFID = nil
                pdfTask = startNext(isPDF: true)
            } else {
                bookTask = startNext(isPDF: false)
            }
        }
    }

    private func startSmoothingIfNeeded() {
        guard smoothingTask == nil else { return }
        smoothingTask = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.advanceConversionProgress()
            }
        }
    }

    private func advanceConversionProgress() {
        for item in items {
            guard case .converting(let displayed, let stage) = item.state else { continue }
            let target = item.targetFraction
            let softCap = switch stage {
            case .localParsing: min(max(target + 0.14, 0.24), 0.90)
            case .uploading: min(max(target + 0.08, 0.09), 0.10)
            case .parsing: min(max(target + 0.14, 0.24), 0.90)
            case .building: min(max(target + 0.05, 0.94), 0.95)
            }
            let next: Double
            if displayed < target {
                let step = max((target - displayed) * 0.24, 0.008)
                next = min(target, displayed + step)
            } else if softCap - displayed > 0.002 {
                next = displayed + (softCap - displayed) * 0.015
            } else {
                continue
            }
            if next - displayed >= 0.0005 {
                item.state = .converting(fraction: next, stage: stage)
            }
        }
    }

    private func run(_ item: ImportQueueItem) async {
        do {
            try Task.checkCancellation()
            let book = try await PdfToEpub.$progressHandler.withValue({ progress in
                DispatchQueue.main.async {
                    guard self.activePDFID == item.id else { return }
                    item.updateConversion(progress)
                }
            }) {
                try await BookImporter.importBook(from: item.url, into: item.context, category: item.category)
            }
            guard !Task.isCancelled, items.contains(where: { $0.id == item.id }) else { return }
            let onOpen = item.onOpen
            finish(item, as: .completed)
            onOpen?(book)
        } catch {
            guard !Task.isCancelled, items.contains(where: { $0.id == item.id }) else { return }
            if PdfToEpub.isCancellation(error) {
                items.removeAll { $0.id == item.id }
                item.onOpen = nil
                finishBatchIfIdle()
                return
            }
            switch error {
            case MinerUError.disabled, MinerUError.missingToken, MinerUError.invalidToken:
                hasPDFSettingsError = true
            default: break
            }
            finish(item, as: .failed(error))
        }
    }

    private func finish(_ item: ImportQueueItem, as state: ImportQueueItem.State) {
        item.state = state
        item.onOpen = nil
        finishBatchIfIdle()
    }

    private func finishBatchIfIdle() {
        if let smoothingTask, !items.contains(where: \.isConverting) {
            smoothingTask.cancel()
            self.smoothingTask = nil
        }
        if !hasPDFInBatch {
            clearFinishedIfIdle()
            return
        }
        guard !isActive else { return }
        let report = onFailures
        onFailures = nil
        let disabled = items.filter(\.failedWhileDisabled)
        if !disabled.isEmpty {
            items.removeAll(where: \.failedWhileDisabled)
        }
        if !hasItems {
            dismissCompleted()
            onIdle?()
        }
        if !disabled.isEmpty { report?(disabled.compactMap(\.failureMessage), true) }
    }

    private func clearFinishedIfIdle() {
        guard !isActive else { return }
        onIdle?()
        let messages = items.compactMap(\.failureMessage)
        let report = onFailures
        onFailures = nil
        if !messages.isEmpty { report?(messages, false) }
        dismissCompleted()
    }
}
