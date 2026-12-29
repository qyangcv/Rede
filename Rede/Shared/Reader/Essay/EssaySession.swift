import Foundation
import Observation
import SwiftData
import os

@Observable
final class EssayDraft {
    static let placeholder = "写点什么…"
    private static let log = Logger(subsystem: "Rede", category: "Essay")
    private static let coalesceDelay: Duration = .milliseconds(300)
    private static let maxSaveInterval: Duration = .milliseconds(1500)

    private let bookID: String
    private let context: ModelContext
    private(set) var essay: Essay?
    private(set) var text: String
    private var lastSavedText: String
    private var dirtySince: ContinuousClock.Instant?
    private var saveTask: Task<Void, Never>?
    private(set) var isClosed = false

    @ObservationIgnored var readEditor: ((Bool) -> String?)?

    init(essay: Essay?, bookID: String, context: ModelContext) {
        self.essay = essay
        self.bookID = bookID
        self.context = context
        let initial = essay?.text ?? ""
        text = initial
        lastSavedText = initial
    }

    var isBlank: Bool {
        text.allSatisfy(\.isWhitespace)
    }

    func edit(_ newText: String) {
        guard !isClosed, newText != text else { return }
        text = newText

        if text == lastSavedText || (essay == nil && isBlank) {
            cancelScheduledSave()
            dirtySince = nil
            return
        }

        if essay == nil {
            persist()
            return
        }

        let now = ContinuousClock.now
        if let dirtySince, dirtySince.duration(to: now) >= Self.maxSaveInterval {
            persist()
            return
        }
        if dirtySince == nil {
            dirtySince = now
        }
        scheduleSave()
    }

    func flush(commitMarkedText: Bool = false) {
        guard !isClosed else { return }
        if let latest = readEditor?(commitMarkedText), latest != text {
            text = latest
        }
        persist()
    }

    func close() {
        guard !isClosed else { return }
        flush(commitMarkedText: true)
        isClosed = true
        readEditor = nil
        cancelScheduledSave()
        if let essay, isBlank {
            context.delete(essay)
            self.essay = nil
            saveContext()
        }
    }

    func delete() {
        isClosed = true
        readEditor = nil
        cancelScheduledSave()
        guard let essay else { return }
        context.delete(essay)
        self.essay = nil
        saveContext()
    }

    private func scheduleSave() {
        cancelScheduledSave()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.coalesceDelay)
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func cancelScheduledSave() {
        saveTask?.cancel()
        saveTask = nil
    }

    private func persist() {
        cancelScheduledSave()
        dirtySince = nil
        guard !isClosed, text != lastSavedText else { return }
        if let essay {
            let now = Date.now
            essay.text = text
            essay.updated = now
            essay.updatedAt = now
        } else if !isBlank {
            let created = Essay(bookID: bookID, text: text)
            context.insert(created)
            essay = created
        } else {
            lastSavedText = text
            return
        }
        if saveContext() {
            lastSavedText = text
        }
    }

    @discardableResult
    private func saveContext() -> Bool {
        guard context.hasChanges else { return true }
        do {
            try context.save()
            return true
        } catch {
            Self.log.error("保存随笔失败：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

@Observable
final class EssaySession {
    private var bookID = ""
    private var context: ModelContext?
    private(set) var draft: EssayDraft?

    func prepare(bookID: String, context: ModelContext) {
        let sameBook = self.bookID == bookID && self.context === context
        self.bookID = bookID
        self.context = context
        if sameBook, let draft, !draft.isClosed {
            return
        }
        let target: Essay?
        if sameBook, let previous = draft?.essay, !previous.isDeleted, previous.modelContext != nil {
            target = previous
        } else {
            target = latestEssay(bookID: bookID, context: context)
        }
        draft = EssayDraft(essay: target, bookID: bookID, context: context)
    }

    func open(_ essay: Essay?) {
        guard let context else { return }
        draft?.close()
        draft = EssayDraft(essay: essay, bookID: bookID, context: context)
    }

    func deleteCurrent(next: Essay?) {
        guard let draft else { return }
        draft.delete()
        open(next)
    }

    func close() {
        draft?.close()
    }

    private func latestEssay(bookID: String, context: ModelContext) -> Essay? {
        var descriptor = FetchDescriptor<Essay>(
            predicate: #Predicate { $0.bookID == bookID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.created, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}
