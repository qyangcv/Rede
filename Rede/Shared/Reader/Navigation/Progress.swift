import Foundation
import Kanna
import SwiftData
import os

struct ReadingPosition: Codable, Equatable {
    var chapter: Int
    var offset: Int
    var total: Int
    var ratio: Double

    var jsObject: [String: Any] {
        ["chapter": chapter, "offset": offset, "ratio": ratio]
    }
}

struct PageInfo: Codable, Equatable {
    var page: Int
    var pageCount: Int
    var start: Int?
    var excerpt: String
    var bookmarks: [String]
}

struct BookProgress: Equatable {
    let prefixSums: [Int]
    let total: Int

    init(chapterLengths: [Int]) {
        var sums: [Int] = []
        sums.reserveCapacity(chapterLengths.count + 1)
        var running = 0
        sums.append(0)
        for length in chapterLengths {
            running += max(length, 0)
            sums.append(running)
        }
        self.prefixSums = sums
        self.total = running
    }

    func progress(for position: ReadingPosition, page: PageInfo?) -> Double? {
        let chapter = position.chapter
        guard total > 0, chapter >= 0, chapter < prefixSums.count - 1 else { return nil }
        if chapter == prefixSums.count - 2, let page, page.pageCount > 0, page.page + 1 >= page.pageCount {
            return 1
        }
        let chapterLength = prefixSums[chapter + 1] - prefixSums[chapter]
        let chapterFraction: Double
        if position.offset >= 0, position.total > 0 {
            chapterFraction = min(max(Double(position.offset) / Double(position.total), 0), 1)
        } else if position.offset >= 0, chapterLength > 0 {
            chapterFraction = min(max(Double(position.offset) / Double(chapterLength), 0), 1)
        } else {
            chapterFraction = min(max(position.ratio, 0), 1)
        }
        let read = Double(prefixSums[chapter]) + Double(chapterLength) * chapterFraction
        return min(max(read / Double(total), 0), 1)
    }
}

struct PageViewport: Codable, Equatable {
    let columns: Int
    let contentLeft: Double
    let contentRight: Double
    let contentTop: Double
    let contentBottom: Double
    let width: Double
}

struct PageHighlightAnchor: Codable, Equatable, Identifiable {
    let id: String
    let top: Double
    let bottom: Double
    let midX: Double
    let widthRatio: Double
}

struct ProgressReport: Decodable {
    enum Source: String, Decodable {
        case layout, jump, turn, remote
    }

    let source: Source
    let hasSearchHit: Bool
    let position: ReadingPosition
    let page: PageInfo
    let anchors: [String: Int]
    let viewport: PageViewport?
    let highlights: [PageHighlightAnchor]

    private enum CodingKeys: String, CodingKey { case source, hasSearchHit, anchors, viewport, highlights }

    init(from decoder: any Decoder) throws {
        position = try ReadingPosition(from: decoder)
        page = try PageInfo(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(Source.self, forKey: .source)
        hasSearchHit = try container.decode(Bool.self, forKey: .hasSearchHit)
        anchors = try container.decode([String: Int].self, forKey: .anchors)
        viewport = try container.decodeIfPresent(PageViewport.self, forKey: .viewport)
        highlights = try container.decodeIfPresent([PageHighlightAnchor].self, forKey: .highlights) ?? []
    }
}

nonisolated extension EpubBook {
    func chapterTextStats(for item: EpubManifestItem) -> (length: Int, wordCount: Int) {
        let media = "local-name()='img' or local-name()='svg' or local-name()='video'"
        let excludedWord = "\(media) or local-name()='script' or local-name()='style' or local-name()='template' or local-name()='rt'"
        let body = "//*[local-name()='body']"
        guard item.isTextDocument,
              let data = try? fetcher.data(at: item.path),
              let doc = parseEpubDocument(data)
        else { return (0, 0) }
        let texts = doc.xpath("\(body)//text()[not(ancestor::*[\(media)])]").compactMap { $0.text }
        let visibleTexts = doc.xpath("\(body)//text()[not(ancestor::*[\(excludedWord)])]").compactMap { $0.text }
        let mediaCount = doc.xpath("\(body)//*[(\(media)) and not(ancestor::*[\(media)])]").count
        let words = countWords(visibleTexts.joined(separator: " "))
        let length = texts.reduce(0) { $0 + $1.utf16.count } + mediaCount
        return (length, words)
    }

    func textStats() -> (chapterLengths: [Int], wordCount: Int) {
        var wordCount = 0
        let lengths = model.spine.map { item -> Int in
            let stats = chapterTextStats(for: item)
            wordCount += stats.wordCount
            return stats.length
        }
        return (lengths, wordCount)
    }
}

nonisolated private func countWords(_ text: String) -> Int {
    var count = 0
    var inWord = false
    for scalar in text.unicodeScalars {
        if scalar.properties.isIdeographic {
            count += 1
            inWord = false
        } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
            if !inWord { count += 1 }
            inWord = true
        } else {
            inWord = false
        }
    }
    return count
}

@MainActor
final class ChapterLengthIndexer {
    private struct Job {
        let token: UUID
        let bookID: String
        let digest: String?
        let task: Task<Void, Never>
    }

    static let shared = ChapterLengthIndexer()
    private var jobs: [PersistentIdentifier: Job] = [:]

    func ensure(_ book: Book, in context: ModelContext, preparsedEpub: EpubBook? = nil) {
        let editedDigest: String? = if let file = book.file, file.editedAt != nil,
                                       let digest = file.contentDigest, !digest.isEmpty {
            digest
        } else {
            nil
        }
        let missingStats = book.chapterLengths.isEmpty || book.wordCount == nil
        let digestStale = editedDigest != nil && book.textStatsDigest != editedDigest
        guard missingStats || digestStale else { return }

        let modelID = book.persistentModelID
        let id = book.id
        if let existing = jobs[modelID] {
            if existing.digest == editedDigest { return }
            existing.task.cancel()
            jobs.removeValue(forKey: modelID)
        }

        let rawData: Data?
        if preparsedEpub != nil {
            rawData = nil
        } else {
            guard let data = try? book.epubData() else { return }
            rawData = data
        }

        let token = UUID()
        let task = Task { [weak self] in
            let stats = try? await Self.compute(data: rawData, preparsedEpub: preparsedEpub)
            guard !Task.isCancelled else { return }
            if self?.jobs[modelID]?.token == token {
                self?.jobs.removeValue(forKey: modelID)
            }
            guard let stats else { return }
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.persistentModelID == modelID })
            descriptor.fetchLimit = 1
            guard let fetched = try? context.fetch(descriptor).first, !fetched.isDeleted else { return }
            let latestEditedDigest: String? = if let file = fetched.file, file.editedAt != nil,
                                                 let digest = file.contentDigest, !digest.isEmpty {
                digest
            } else {
                nil
            }
            guard latestEditedDigest == editedDigest else { return }
            fetched.chapterLengths = stats.chapterLengths
            fetched.wordCount = stats.wordCount
            if let editedDigest {
                fetched.textStatsDigest = editedDigest
            }
            try? context.save()
        }
        jobs[modelID] = Job(token: token, bookID: id, digest: editedDigest, task: task)
    }

    func invalidate(bookID: String) {
        let keys = jobs.compactMap { $0.value.bookID == bookID ? $0.key : nil }
        for key in keys {
            jobs.removeValue(forKey: key)?.task.cancel()
        }
    }

    @concurrent
    nonisolated private static func compute(
        data: Data?,
        preparsedEpub: EpubBook?
    ) async throws -> (chapterLengths: [Int], wordCount: Int) {
        try Task.checkCancellation()
        if let preparsedEpub {
            return preparsedEpub.textStats()
        }
        guard let data else { throw LibraryError.fileNotSynced }
        return try parseEpub(data).textStats()
    }
}

@MainActor
final class ProgressStore {
    private static let quietPeriod: Duration = .seconds(1)
    private static let minimumInterval: Duration = .seconds(3)
    private static let maximumDelay: Duration = .seconds(5)
    private static let log = Logger(subsystem: "Rede", category: "ReadingProgress")

    private let book: Book
    private let context: ModelContext
    private let coordinateVersion: String?
    private(set) var pending: ReadingPosition?
    private var nextSave: ContinuousClock.Instant?
    private var deadline: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    init(book: Book, context: ModelContext, coordinateVersion: String? = nil) {
        self.book = book
        self.context = context
        self.coordinateVersion = coordinateVersion
    }

    func record(_ position: ReadingPosition, immediately: Bool) {
        guard immediately || pending != position || task == nil else { return }
        pending = position
        if immediately {
            flush()
            return
        }
        task?.cancel()
        let now = ContinuousClock.now
        let limit = deadline ?? now + Self.maximumDelay
        deadline = limit
        let wake = min(max(now + Self.quietPeriod, nextSave ?? now), limit)
        task = Task { [weak self] in
            try? await Task.sleep(until: wake, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func discardPending() {
        task?.cancel()
        task = nil
        deadline = nil
        pending = nil
    }

    func flush() {
        task?.cancel()
        task = nil
        deadline = nil
        guard let position = pending, book.modelContext != nil, !book.isDeleted else {
            pending = nil
            return
        }
        guard coordinateVersion == book.file?.coordinateVersion else {
            pending = nil
            return
        }
        if book.position != position || book.positionCoordinateVersion != coordinateVersion {
            book.position = position
            book.positionCoordinateVersion = coordinateVersion
        }
        do {
            if context.hasChanges {
                try context.save()
                nextSave = .now + Self.minimumInterval
            }
            pending = nil
        } catch {
            Self.log.error("保存阅读进度失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
