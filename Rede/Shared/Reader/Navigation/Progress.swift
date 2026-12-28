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
    func textStats() -> (chapterLengths: [Int], wordCount: Int) {
        let media = "local-name()='img' or local-name()='svg' or local-name()='video'"
        let excludedWord = "\(media) or local-name()='script' or local-name()='style' or local-name()='template' or local-name()='rt'"
        let body = "//*[local-name()='body']"
        var wordCount = 0
        let lengths = model.spine.map { item -> Int in
            guard item.isTextDocument,
                  let data = try? fetcher.data(at: item.path),
                  let doc = parseEpubDocument(data)
            else { return 0 }
            let texts = doc.xpath("\(body)//text()[not(ancestor::*[\(media)])]").compactMap { $0.text }
            let visibleTexts = doc.xpath("\(body)//text()[not(ancestor::*[\(excludedWord)])]").compactMap { $0.text }
            let mediaCount = doc.xpath("\(body)//*[(\(media)) and not(ancestor::*[\(media)])]").count
            wordCount += countWords(visibleTexts.joined(separator: " "))
            return texts.reduce(0) { $0 + $1.utf16.count } + mediaCount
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
    static let shared = ChapterLengthIndexer()
    private var running: Set<String> = []

    func ensure(_ book: Book, in context: ModelContext) {
        guard book.chapterLengths.isEmpty || book.wordCount == nil,
              let data = try? book.epubData(),
              running.insert(book.id).inserted else { return }
        let id = book.id
        Task {
            let stats = try? await Self.compute(data)
            running.remove(id)
            guard let stats,
                  let book = try? context.fetch(FetchDescriptor<Book>(
                      predicate: #Predicate { $0.id == id })).first
            else { return }
            book.chapterLengths = stats.chapterLengths
            book.wordCount = stats.wordCount
            try? context.save()
        }
    }

    @concurrent
    nonisolated private static func compute(_ data: Data) async throws -> (chapterLengths: [Int], wordCount: Int) {
        try parseEpub(data).textStats()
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
    private(set) var pending: ReadingPosition?
    private var nextSave: ContinuousClock.Instant?
    private var deadline: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    init(book: Book, context: ModelContext) {
        self.book = book
        self.context = context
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

    func flush() {
        task?.cancel()
        task = nil
        deadline = nil
        guard let position = pending, book.modelContext != nil else { return }
        if book.position != position { book.position = position }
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
