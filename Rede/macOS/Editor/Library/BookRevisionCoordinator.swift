import Foundation
import SwiftData

nonisolated struct BookStatsBaseline: Equatable, Sendable {
    let chapterLengths: [Int]
    let wordCount: Int?
    let textStatsDigest: String?

    init(chapterLengths: [Int], wordCount: Int?, textStatsDigest: String?) {
        self.chapterLengths = chapterLengths
        self.wordCount = wordCount
        self.textStatsDigest = textStatsDigest
    }

    @MainActor
    init(book: Book) {
        self.chapterLengths = book.chapterLengths
        self.wordCount = book.wordCount
        self.textStatsDigest = book.textStatsDigest
    }
}

nonisolated enum PreparedBookTextStats: Equatable, Sendable {
    case computed(chapterLengths: [Int], wordCount: Int, digest: String)
    case deferredRecompute
}

nonisolated struct PreparedBookRevision: Sendable {
    let bookID: Book.ID
    let baseDigest: String
    let candidateData: Data
    let candidateDigest: String
    let wasRepackaged: Bool
    let diagnostics: [EditorDiagnostic]
    let changeReport: BookChangeReport
    let candidateTitle: String
    let candidateAuthor: String
    let candidateCover: Data?
    let textStats: PreparedBookTextStats
    let preparedBaseArchive: BaseArchive
    let preparedBaseline: PreparedWorkspaceBaseline
    let preparedEpub: EpubBook

    var chapterLengths: [Int]? {
        if case .computed(let lengths, _, _) = textStats { return lengths }
        return nil
    }

    var wordCount: Int? {
        if case .computed(_, let count, _) = textStats { return count }
        return nil
    }

    var blockingDiagnostics: [EditorDiagnostic] {
        diagnostics.filter { $0.severity == .error }
    }

    var hasBlockingDiagnostics: Bool {
        !blockingDiagnostics.isEmpty
    }
}

nonisolated struct AffectedRelatedDataSummary: Equatable, Sendable {
    let affectedBookmarkCount: Int
    let affectedHighlightCount: Int
    let affectedAIConversationCount: Int
    let affectedAIMessageCount: Int
    let readingPositionAffected: Bool
    let tocAffectedWithAnnotations: Bool

    var affectedAnnotationCount: Int {
        affectedBookmarkCount + affectedHighlightCount
    }

    var affectedAIRecordCount: Int {
        affectedAIConversationCount + affectedAIMessageCount
    }

    var hasBlockingRelatedData: Bool {
        affectedAnnotationCount > 0 || affectedAIRecordCount > 0 || tocAffectedWithAnnotations
    }
}

nonisolated enum BookRevisionBlockReason: Equatable, Sendable {
    case validationErrors([EditorDiagnostic])
    case conflict(EditorConflict)
    case affectedRelatedData(AffectedRelatedDataSummary)
    case relatedDataUnavailable(String)

    var message: String {
        switch self {
        case .validationErrors(let diagnostics):
            let first = diagnostics.first?.message ?? "存在结构或语法错误"
            return "EPUB 校验发现 \(diagnostics.count) 个阻断性错误（\(first)），请修复后再保存。"
        case .conflict(let conflict):
            return conflict.message
        case .affectedRelatedData(let summary):
            var parts: [String] = []
            if summary.affectedHighlightCount > 0 { parts.append("\(summary.affectedHighlightCount) 条高亮/笔记") }
            if summary.affectedBookmarkCount > 0 { parts.append("\(summary.affectedBookmarkCount) 个书签") }
            if summary.affectedAIMessageCount > 0 { parts.append("\(summary.affectedAIMessageCount) 条 AI 引用") }
            if summary.affectedAIConversationCount > 0 { parts.append("\(summary.affectedAIConversationCount) 个 AI 对话锚点") }
            if summary.tocAffectedWithAnnotations { parts.append("目录关联标注") }
            let detail = parts.joined(separator: "、")
            return "本次修改涉及正文偏移或章节结构变化，会影响已有 \(detail)。请使用“另存为副本”保存。"
        case .relatedDataUnavailable(let detail):
            return "无法核验书籍关联的标注或 AI 记录（\(detail)），为防止数据错位已禁止原地保存，请使用“另存为副本”。"
        }
    }
}

nonisolated enum BookRevisionEligibility: Equatable, Sendable {
    case allowed
    case requiresPositionConfirmation(chapter: Int, fallbackChapter: Int?)
    case blocked(BookRevisionBlockReason)
}

nonisolated struct BookRevisionCommitOptions: Equatable, Sendable {
    var allowReadingPositionReset: Bool
    var confirmedResetChapter: Int?
    var syncLibraryMetadata: Bool

    init(
        allowReadingPositionReset: Bool = false,
        confirmedResetChapter: Int? = nil,
        syncLibraryMetadata: Bool = false
    ) {
        self.allowReadingPositionReset = allowReadingPositionReset
        self.confirmedResetChapter = confirmedResetChapter
        self.syncLibraryMetadata = syncLibraryMetadata
    }
}

nonisolated struct BookRevisionCommitResult: Equatable, Sendable {
    let bookID: Book.ID
    let contentDigest: String
    let editedAt: Date
    let coordinateVersion: String?
    let didBumpCoordinateVersion: Bool
    let changeReport: BookChangeReport
}

nonisolated enum BookRevisionError: LocalizedError, Sendable {
    case blocked(BookRevisionBlockReason)
    case confirmationRequired(chapter: Int)
    case bookNotFound(Book.ID)

    var errorDescription: String? {
        switch self {
        case .blocked(let reason):
            return reason.message
        case .confirmationRequired(let chapter):
            return "第 \(chapter + 1) 章的正文或结构已变化，保存后阅读位置将重置至章首，请确认后重试。"
        case .bookNotFound:
            return "书库中未找到对应的书籍。"
        }
    }
}

@MainActor
enum BookRevisionCoordinator {
    static func prepare(
        snapshot: WorkspaceSnapshot,
        statsBaseline: BookStatsBaseline? = nil
    ) async throws -> PreparedBookRevision {
        try await prepareOffMain(snapshot: snapshot, statsBaseline: statsBaseline)
    }

    static func evaluateEligibility(
        for prepared: PreparedBookRevision,
        in context: ModelContext
    ) -> BookRevisionEligibility {
        if prepared.hasBlockingDiagnostics {
            return .blocked(.validationErrors(prepared.blockingDiagnostics))
        }

        do {
            if let conflict = try EditorConflictDetector.detect(
                bookID: prepared.bookID,
                baseDigest: prepared.baseDigest,
                in: context
            ) {
                return .blocked(.conflict(conflict))
            }
        } catch {
            return .blocked(.relatedDataUnavailable(error.localizedDescription))
        }

        let book: Book
        let annotations: [Annotation]
        let conversations: [AIConversation]
        let messages: [AIMessage]
        do {
            let bookID = prepared.bookID
            let books = try context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.id == bookID }))
            guard let found = books.first(where: { $0.file != nil }) ?? books.first else {
                return .blocked(.conflict(.bookDeleted))
            }
            book = found
            annotations = try AnnotationStore.fetchAll(bookID: bookID, in: context)
            conversations = try AIStore.fetchConversations(bookID: bookID, in: context)
            messages = try AIStore.fetchMessages(bookID: bookID, in: context)
        } catch {
            return .blocked(.relatedDataUnavailable(error.localizedDescription))
        }

        let report = prepared.changeReport
        let currentVersion = book.file?.coordinateVersion
        let affectedChapters = report.affectedChapters

        var affectedBookmarks = 0
        var affectedHighlights = 0
        var tocAffectedWithAnnotations = false

        for annotation in annotations where annotation.coordinateVersion == currentVersion {
            guard let kind = annotation.kind else { continue }
            if affectedChapters.contains(annotation.chapter) {
                switch kind {
                case .bookmark: affectedBookmarks += 1
                case .highlight: affectedHighlights += 1
                }
            }
            if report.changedTOCRelationships, annotation.tocID != nil {
                tocAffectedWithAnnotations = true
            }
        }

        var affectedConversations = 0
        for conversation in conversations where conversation.coordinateVersion == currentVersion {
            let anchorHit = conversation.anchorChapter.map { affectedChapters.contains($0) } ?? false
            let titleHit = conversation.titleAnchorChapter.map { affectedChapters.contains($0) } ?? false
            if anchorHit || titleHit {
                affectedConversations += 1
            }
        }

        var affectedMessages = 0
        for message in messages where message.coordinateVersion == currentVersion {
            if let chapter = message.anchorChapter, affectedChapters.contains(chapter) {
                affectedMessages += 1
            }
        }

        var readingPositionAffected = false
        var fallbackChapter: Int?
        if let position = book.position,
           book.positionCoordinateVersion == currentVersion,
           affectedChapters.contains(position.chapter) {
            readingPositionAffected = true
            if let mappedChapter = report.baseToCandidateSpineIndex[position.chapter] {
                fallbackChapter = mappedChapter
            } else if report.candidateSpineCount > 0 {
                fallbackChapter = min(max(0, position.chapter), report.candidateSpineCount - 1)
            }
        }

        let summary = AffectedRelatedDataSummary(
            affectedBookmarkCount: affectedBookmarks,
            affectedHighlightCount: affectedHighlights,
            affectedAIConversationCount: affectedConversations,
            affectedAIMessageCount: affectedMessages,
            readingPositionAffected: readingPositionAffected,
            tocAffectedWithAnnotations: tocAffectedWithAnnotations
        )

        if summary.hasBlockingRelatedData {
            return .blocked(.affectedRelatedData(summary))
        }
        if summary.readingPositionAffected {
            return .requiresPositionConfirmation(
                chapter: book.position?.chapter ?? 0,
                fallbackChapter: fallbackChapter
            )
        }
        return .allowed
    }

    static func commit(
        _ prepared: PreparedBookRevision,
        options: BookRevisionCommitOptions = BookRevisionCommitOptions(),
        in context: ModelContext,
        flushActiveReader: @MainActor (Book.ID) -> Void,
        onPublish: @MainActor (Book) -> Void
    ) throws -> BookRevisionCommitResult {
        flushActiveReader(prepared.bookID)

        let eligibility = evaluateEligibility(for: prepared, in: context)
        let resetChapter: Int??
        switch eligibility {
        case .allowed:
            resetChapter = nil
        case .requiresPositionConfirmation(let chapter, let fallback):
            guard options.allowReadingPositionReset,
                  options.confirmedResetChapter == chapter else {
                throw BookRevisionError.confirmationRequired(chapter: chapter)
            }
            resetChapter = .some(fallback)
        case .blocked(let reason):
            throw BookRevisionError.blocked(reason)
        }

        let bookID = prepared.bookID
        let books = try context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.id == bookID }))
        guard let book = books.first(where: { $0.file != nil }) ?? books.first else {
            throw BookRevisionError.bookNotFound(bookID)
        }
        guard let file = book.file else {
            throw BookRevisionError.blocked(.conflict(.fileNotSynced))
        }
        guard file.resolvedContentDigest() == prepared.baseDigest else {
            let current = file.resolvedContentDigest() ?? ""
            throw BookRevisionError.blocked(.conflict(.remoteRevisionChanged(
                baseDigest: prepared.baseDigest,
                currentDigest: current,
                editedAt: file.editedAt
            )))
        }

        if !prepared.changeReport.hasAnyChange {
            return BookRevisionCommitResult(
                bookID: bookID,
                contentDigest: prepared.candidateDigest,
                editedAt: file.editedAt ?? .now,
                coordinateVersion: file.coordinateVersion,
                didBumpCoordinateVersion: false,
                changeReport: prepared.changeReport
            )
        }

        if context.hasChanges {
            try context.save()
        }

        let oldCoordinateVersion = file.coordinateVersion
        let didBumpCoordinateVersion = prepared.changeReport.hasCoordinateSpaceChange
        let newCoordinateVersion = didBumpCoordinateVersion ? UUID().uuidString : oldCoordinateVersion
        let editedAt = Date.now

        let annotations = try AnnotationStore.fetchAll(bookID: bookID, in: context)
        let conversations = try AIStore.fetchConversations(bookID: bookID, in: context)
        let messages = try AIStore.fetchMessages(bookID: bookID, in: context)

        do {
            file.data = prepared.candidateData
            file.contentDigest = prepared.candidateDigest
            file.editedAt = editedAt
            file.coordinateVersion = newCoordinateVersion

            if didBumpCoordinateVersion {
                for annotation in annotations where annotation.coordinateVersion == oldCoordinateVersion {
                    annotation.coordinateVersion = newCoordinateVersion
                }
                for conversation in conversations where conversation.coordinateVersion == oldCoordinateVersion {
                    conversation.coordinateVersion = newCoordinateVersion
                }
                for message in messages where message.coordinateVersion == oldCoordinateVersion {
                    message.coordinateVersion = newCoordinateVersion
                }
            }

            if let targetChapter = resetChapter {
                if let chapter = targetChapter {
                    book.position = ReadingPosition(chapter: chapter, offset: 0, total: 0, ratio: 0)
                    book.positionCoordinateVersion = newCoordinateVersion
                } else {
                    book.position = nil
                    book.positionCoordinateVersion = nil
                }
            } else if didBumpCoordinateVersion,
                      book.position != nil,
                      book.positionCoordinateVersion == oldCoordinateVersion {
                book.positionCoordinateVersion = newCoordinateVersion
            }

            switch prepared.textStats {
            case .computed(let chapterLengths, let wordCount, let digest):
                book.chapterLengths = chapterLengths
                book.wordCount = wordCount
                book.textStatsDigest = digest
            case .deferredRecompute:
                book.chapterLengths = []
                book.wordCount = nil
                book.textStatsDigest = nil
            }

            if prepared.changeReport.changedCover {
                book.cover = prepared.candidateCover
            }

            if options.syncLibraryMetadata {
                let trimmedTitle = prepared.candidateTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedTitle.isEmpty {
                    book.name = trimmedTitle
                }
                let trimmedAuthor = prepared.candidateAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedAuthor.isEmpty {
                    book.author = trimmedAuthor
                }
            }

            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        BookSearch.removeCache(id: bookID)
        BookSearch.registerCacheKey(book.contentKey, for: bookID)
        ChapterLengthIndexer.shared.invalidate(bookID: bookID)
        if case .deferredRecompute = prepared.textStats {
            ChapterLengthIndexer.shared.ensure(book, in: context, preparsedEpub: prepared.preparedEpub)
        }
        onPublish(book)

        return BookRevisionCommitResult(
            bookID: bookID,
            contentDigest: prepared.candidateDigest,
            editedAt: editedAt,
            coordinateVersion: newCoordinateVersion,
            didBumpCoordinateVersion: didBumpCoordinateVersion,
            changeReport: prepared.changeReport
        )
    }

    static func exportCopy(
        from snapshot: WorkspaceSnapshot,
        to destinationURL: URL
    ) async throws -> EpubWriteResult {
        try await exportCopyOffMain(snapshot: snapshot, to: destinationURL)
    }

    static func saveCopyAsNewBook(
        from snapshot: WorkspaceSnapshot,
        name: String? = nil,
        author: String? = nil,
        category: BookCategory? = nil,
        in context: ModelContext
    ) async throws -> Book {
        let built = try await buildCopyBookOffMain(snapshot: snapshot)
        let resolvedID = try uniqueBookID(for: built.data, in: context)
        let resolvedName: String = {
            if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !built.title.isEmpty {
                return built.title
            }
            return "未命名副本"
        }()
        let resolvedAuthor = author ?? built.author

        if context.hasChanges {
            try context.save()
        }

        let book = Book(id: resolvedID, name: resolvedName, author: resolvedAuthor)
        do {
            book.sourceFormat = "epub"
            book.cover = built.cover
            let file = BookFile(data: built.data)
            file.contentDigest = built.digest
            file.editedAt = .now
            book.file = file

            context.insert(book)
            book.assign(to: category)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        ChapterLengthIndexer.shared.ensure(book, in: context, preparsedEpub: built.epub)
        return book
    }

    private static func uniqueBookID(for data: Data, in context: ModelContext) throws -> String {
        var candidate = BookImporter.fileID(of: data)
        for _ in 0..<16 {
            let checkID = candidate
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == checkID })
            descriptor.fetchLimit = 1
            if try context.fetchCount(descriptor) == 0 {
                return candidate
            }
            var salted = data
            salted.append(contentsOf: UUID().uuidString.utf8)
            candidate = BookImporter.fileID(of: salted)
        }
        return String(EpubContentDigest.sha256(Data(UUID().uuidString.utf8)).prefix(8))
    }

    private nonisolated struct BuiltCopyBook: Sendable {
        let data: Data
        let digest: String
        let title: String
        let author: String
        let cover: Data?
        let epub: EpubBook
    }

    @concurrent
    nonisolated private static func prepareOffMain(
        snapshot: WorkspaceSnapshot,
        statsBaseline: BookStatsBaseline?
    ) async throws -> PreparedBookRevision {
        try Task.checkCancellation()
        let diagnostics = EpubPackageValidator.validateForSave(snapshot: snapshot)
        let blockingErrors = diagnostics.filter { $0.severity == .error }
        if !blockingErrors.isEmpty {
            throw BookRevisionError.blocked(.validationErrors(blockingErrors))
        }

        let writeResult = try EpubPackageWriter.write(snapshot: snapshot)
        try Task.checkCancellation()

        let candidateEpub = try parseEpub(writeResult.data)
        guard !candidateEpub.model.spine.isEmpty else {
            throw LibraryError.emptyContent
        }

        let baseEpub = writeResult.wasRepackaged
            ? try parseEpub(snapshot.baseArchive.data)
            : candidateEpub

        let changeReport = try await BookChangeAnalysis.analyze(
            snapshot: snapshot,
            candidateDigest: writeResult.digest,
            candidateEpub: candidateEpub,
            baseEpub: baseEpub
        )
        try Task.checkCancellation()

        let textStats: PreparedBookTextStats
        if let baseline = statsBaseline,
           baseline.textStatsDigest == snapshot.baseDigest,
           let baseWordCount = baseline.wordCount,
           baseline.chapterLengths.count == baseEpub.model.spine.count,
           changeReport.changedSpinePositions.isEmpty,
           candidateEpub.model.spine.count == baseEpub.model.spine.count {
            if changeReport.changedSpineSourceChapters.isEmpty {
                textStats = .computed(
                    chapterLengths: baseline.chapterLengths,
                    wordCount: baseWordCount,
                    digest: writeResult.digest
                )
            } else {
                var lengths = baseline.chapterLengths
                var totalWords = baseWordCount
                for index in changeReport.changedSpineSourceChapters
                    where index >= 0 && index < baseEpub.model.spine.count {
                    try Task.checkCancellation()
                    let oldStats = baseEpub.chapterTextStats(for: baseEpub.model.spine[index])
                    let newStats = candidateEpub.chapterTextStats(for: candidateEpub.model.spine[index])
                    lengths[index] = newStats.length
                    totalWords = max(0, totalWords - oldStats.wordCount + newStats.wordCount)
                }
                textStats = .computed(
                    chapterLengths: lengths,
                    wordCount: totalWords,
                    digest: writeResult.digest
                )
            }
        } else {
            textStats = .deferredRecompute
        }

        let coverData = changeReport.changedCover ? BookImporter.thumbnail(of: candidateEpub) : nil

        let preparedBaseArchive: BaseArchive
        let preparedBaseline: PreparedWorkspaceBaseline
        if writeResult.wasRepackaged {
            preparedBaseArchive = try EpubWorkspace.prepareBaselineArchive(
                from: writeResult.data,
                precomputedDigest: writeResult.digest
            )
            preparedBaseline = try EpubWorkspace.prepareBaseline(
                baseArchive: preparedBaseArchive,
                existingEntryIDByPath: snapshot.entryIDByPath,
                precomputedPackage: writeResult.updatedModifiedTimestamp ? nil : snapshot.package
            )
        } else {
            preparedBaseArchive = snapshot.baseArchive
            preparedBaseline = try EpubWorkspace.prepareBaseline(
                baseArchive: snapshot.baseArchive,
                existingEntryIDByPath: snapshot.entryIDByPath,
                precomputedPackage: snapshot.package
            )
        }

        return PreparedBookRevision(
            bookID: snapshot.bookID,
            baseDigest: snapshot.baseDigest,
            candidateData: writeResult.data,
            candidateDigest: writeResult.digest,
            wasRepackaged: writeResult.wasRepackaged,
            diagnostics: diagnostics,
            changeReport: changeReport,
            candidateTitle: candidateEpub.model.metadata.title,
            candidateAuthor: candidateEpub.model.metadata.author,
            candidateCover: coverData,
            textStats: textStats,
            preparedBaseArchive: preparedBaseArchive,
            preparedBaseline: preparedBaseline,
            preparedEpub: candidateEpub
        )
    }

    @concurrent
    nonisolated private static func exportCopyOffMain(
        snapshot: WorkspaceSnapshot,
        to destinationURL: URL
    ) async throws -> EpubWriteResult {
        try Task.checkCancellation()
        let diagnostics = EpubPackageValidator.validateForSave(snapshot: snapshot)
        let blockingErrors = diagnostics.filter { $0.severity == .error }
        if !blockingErrors.isEmpty {
            throw BookRevisionError.blocked(.validationErrors(blockingErrors))
        }
        let writeResult = try EpubPackageWriter.write(snapshot: snapshot)
        try Task.checkCancellation()
        let granted = destinationURL.startAccessingSecurityScopedResource()
        defer { if granted { destinationURL.stopAccessingSecurityScopedResource() } }
        try writeResult.data.write(to: destinationURL, options: .atomic)
        return writeResult
    }

    @concurrent
    nonisolated private static func buildCopyBookOffMain(snapshot: WorkspaceSnapshot) async throws -> BuiltCopyBook {
        try Task.checkCancellation()
        let diagnostics = EpubPackageValidator.validateForSave(snapshot: snapshot)
        let blockingErrors = diagnostics.filter { $0.severity == .error }
        if !blockingErrors.isEmpty {
            throw BookRevisionError.blocked(.validationErrors(blockingErrors))
        }
        let writeResult = try EpubPackageWriter.write(snapshot: snapshot)
        try Task.checkCancellation()
        let epub = try parseEpub(writeResult.data)
        guard !epub.model.spine.isEmpty else {
            throw LibraryError.emptyContent
        }
        return BuiltCopyBook(
            data: writeResult.data,
            digest: writeResult.digest,
            title: epub.model.metadata.title.trimmingCharacters(in: .whitespacesAndNewlines),
            author: epub.model.metadata.author,
            cover: BookImporter.thumbnail(of: epub),
            epub: epub
        )
    }
}

extension AnnotationStore {
    static func fetchAll(bookID: String, in context: ModelContext) throws -> [Annotation] {
        let descriptor = FetchDescriptor<Annotation>(
            predicate: #Predicate { $0.bookID == bookID },
            sortBy: [SortDescriptor(\.chapter), SortDescriptor(\.start)]
        )
        return try context.fetch(descriptor)
    }
}

extension AIStore {
    static func fetchConversations(bookID: String, in context: ModelContext) throws -> [AIConversation] {
        let descriptor = FetchDescriptor<AIConversation>(
            predicate: #Predicate { $0.bookID == bookID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        return try context.fetch(descriptor)
    }

    static func fetchMessages(bookID: String, in context: ModelContext) throws -> [AIMessage] {
        let descriptor = FetchDescriptor<AIMessage>(
            predicate: #Predicate { $0.bookID == bookID },
            sortBy: [SortDescriptor(\.orderIndex), SortDescriptor(\.createdAt)]
        )
        return try context.fetch(descriptor)
    }
}
