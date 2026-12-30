import Foundation
import OpenCC
import Synchronization
import WebKit
import ZIPFoundation

nonisolated struct BookSearch {
    struct Passage: Codable {
        let start: Int
        let canonicalLength: Int
        let units: [UInt16]
        let offsetMap: OffsetMap

        init(start: Int, canonicalLength: Int, units: [UInt16], offsetMap: OffsetMap) {
            self.start = start
            self.canonicalLength = canonicalLength
            self.units = units
            self.offsetMap = offsetMap
        }

        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            start = try values.decode(Int.self)
            units = Array(try values.decode(String.self).utf16)
            canonicalLength = units.count
            offsetMap = OffsetMap()
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.unkeyedContainer()
            try values.encode(start)
            try values.encode(String(decoding: units, as: UTF16.self))
        }
    }

    struct Hit {
        let chapter: Int
        let passage: Int
        let offset: Int
    }

    struct Snippet {
        let before: String
        let match: String
        let after: String
    }

    struct TextSlice: Sendable {
        let text: String
        let start: Int
        let end: Int
        let totalLength: Int
    }

    fileprivate struct BatchItem: Sendable {
        let type: String
        let source: String
        let anchors: [String]
    }

    private struct ExtractedChapter: Decodable {
        let passages: [Passage]
        let anchors: [String: Int]
    }

    private struct CachedIndex: Codable {
        let chapters: [[Passage]]
        let anchors: [[String: Int]]
        let attemptedAnchors: [Set<String>]?
    }

    private let chapters: [[Passage]]
    private let anchors: [[String: Int]]

    var chapterCount: Int { chapters.count }

    func anchorOffset(chapter: Int, fragment: String) -> Int? {
        guard chapter >= 0, chapter < anchors.count else { return nil }
        return anchors[chapter][fragment]
    }

    func chapterLength(_ chapter: Int) -> Int {
        guard chapter >= 0, chapter < chapters.count else { return 0 }
        guard let last = chapters[chapter].last else { return 0 }
        return last.start + last.canonicalLength
    }

    func readChapter(_ chapter: Int, offset: Int = 0, length: Int = 8000) -> TextSlice? {
        guard chapter >= 0, chapter < chapters.count else { return nil }
        let passages = chapters[chapter]
        let totalLength = chapterLength(chapter)
        guard totalLength > 0 else {
            return TextSlice(text: "", start: 0, end: 0, totalLength: 0)
        }
        let clampedStart = min(max(0, offset), totalLength)
        let clampedLength = min(max(1, length), 50000)
        let clampedEnd = min(clampedStart + clampedLength, totalLength)
        var parts: [String] = []
        var actualStart: Int?
        var actualEnd = clampedStart
        for passage in passages {
            let pStart = passage.start
            let pEnd = pStart + passage.canonicalLength
            if pEnd <= clampedStart { continue }
            if pStart >= clampedEnd { break }
            let local = (max(pStart, clampedStart) - pStart)..<(min(pEnd, clampedEnd) - pStart)
            let display = passage.offsetMap.canonicalRangeToDisplay(local)
            guard !display.isEmpty else { continue }
            var lo = display.lowerBound
            var hi = display.upperBound
            if lo > 0, UTF16.isTrailSurrogate(passage.units[lo]) { lo -= 1 }
            if hi < passage.units.count, UTF16.isTrailSurrogate(passage.units[hi]) { hi += 1 }
            let canonical = passage.offsetMap.displayRangeToCanonical(lo..<hi)
            if actualStart == nil { actualStart = pStart + canonical.lowerBound }
            actualEnd = pStart + canonical.upperBound
            parts.append(String(decoding: passage.units[lo..<hi], as: UTF16.self))
        }
        return TextSlice(
            text: parts.joined(separator: "\n"),
            start: actualStart ?? clampedStart,
            end: actualEnd,
            totalLength: totalLength
        )
    }

    @concurrent
    func search(_ query: String) async throws -> [Hit] {
        let pattern = Array(query.utf16)
        guard !pattern.isEmpty else { return [] }
        var prefix = Array(repeating: 0, count: pattern.count)
        var length = 0
        for i in 1..<pattern.count {
            while length > 0, pattern[length] != pattern[i] { length = prefix[length - 1] }
            if pattern[length] == pattern[i] { length += 1 }
            prefix[i] = length
        }

        var hits: [Hit] = []
        for (chapterIndex, chapter) in chapters.enumerated() {
            try Task.checkCancellation()
            for (passageIndex, passage) in chapter.enumerated() {
                var matched = 0
                for (i, unit) in passage.units.enumerated() {
                    while matched > 0, unit != pattern[matched] { matched = prefix[matched - 1] }
                    if unit == pattern[matched] {
                        matched += 1
                        if matched == pattern.count {
                            hits.append(Hit(chapter: chapterIndex, passage: passageIndex, offset: i + 1 - matched))
                            matched = 0
                        }
                    }
                }
            }
        }
        return hits
    }

    func range(of hit: Hit, length: Int) -> Range<Int> {
        let passage = chapters[hit.chapter][hit.passage]
        let canonical = passage.offsetMap.displayRangeToCanonical(hit.offset..<(hit.offset + length))
        return (passage.start + canonical.lowerBound)..<(passage.start + canonical.upperBound)
    }

    @concurrent
    func applying(_ conversion: ChineseConversion?) async throws -> BookSearch {
        guard let conversion else { return self }
        var convertedChapters: [[Passage]] = []
        convertedChapters.reserveCapacity(chapters.count)
        for chapter in chapters {
            try Task.checkCancellation()
            var convertedPassages: [Passage] = []
            convertedPassages.reserveCapacity(chapter.count)
            for passage in chapter {
                let text = String(decoding: passage.units, as: UTF16.self)
                let mapped = conversion.convertWithMapping(text)
                convertedPassages.append(Passage(
                    start: passage.start,
                    canonicalLength: passage.canonicalLength,
                    units: Array(mapped.text.utf16),
                    offsetMap: mapped.offsetMap
                ))
            }
            convertedChapters.append(convertedPassages)
        }
        return BookSearch(chapters: convertedChapters, anchors: anchors)
    }

    func snippet(_ hit: Hit, length: Int) -> Snippet {
        let units = chapters[hit.chapter][hit.passage].units
        let end = hit.offset + length
        var from = max(0, hit.offset - 22)
        var to = min(end + 22, units.count)
        if from > 0, UTF16.isTrailSurrogate(units[from]) { from -= 1 }
        if to < units.count, UTF16.isTrailSurrogate(units[to]) { to += 1 }
        func context(_ range: Range<Int>) -> String {
            String(decoding: units[range], as: UTF16.self).replacing(/\s+/, with: " ")
        }
        return Snippet(before: context(from..<hit.offset),
                       match: String(decoding: units[hit.offset..<end], as: UTF16.self),
                       after: context(end..<to))
    }

    @MainActor private static var pending: [URL: Task<BookSearch, Error>] = [:]
    private static let activeCacheKeys = Mutex<[String: String]>([:])
    private static let cacheLock = NSLock()

    static let expiredDirectory = AppPaths.caches.appending(path: "Rede/BookSearch-v1", directoryHint: .isDirectory)

    static func cacheDirectory(root: URL = AppPaths.caches) -> URL {
        root.appending(path: "Rede/BookSearch-v2", directoryHint: .isDirectory)
    }

    static func bookID(forCacheItemName name: String) -> String {
        if let dash = name.firstIndex(of: "-") {
            return String(name[..<dash])
        }
        return name
    }

    static func registerCacheKey(_ key: String, for id: String) {
        activeCacheKeys.withLock { map in
            map[id] = key == id ? nil : key
        }
    }

    static func resolvedCacheKey(for id: String) -> String {
        activeCacheKeys.withLock { $0[id] ?? id }
    }

    private static func cacheURL(cacheKey: String, root: URL) -> URL {
        cacheDirectory(root: root).appendingPathComponent(cacheKey)
    }

    @MainActor
    static func prewarm(id: String, cacheKey: String? = nil, data: @autoclosure () -> Data?,
                        spine: [EpubManifestItem], tocAnchors: [[String]],
                        cacheRoot: URL = AppPaths.caches) {
        let key = cacheKey ?? resolvedCacheKey(for: id)
        let cache = cacheURL(cacheKey: key, root: cacheRoot)
        guard pending[cache] == nil, !FileManager.default.fileExists(atPath: cache.path),
              let data = data() else { return }
        _ = start(id: id, cache: cache, data: data, spine: spine, tocAnchors: tocAnchors, priority: .background)
    }

    @MainActor
    static func prepare(id: String, cacheKey: String? = nil, data: Data, spine: [EpubManifestItem],
                        tocAnchors: [[String]], cacheRoot: URL = AppPaths.caches) async throws -> BookSearch {
        try Task.checkCancellation()
        let key = cacheKey ?? resolvedCacheKey(for: id)
        let cache = cacheURL(cacheKey: key, root: cacheRoot)
        let task = pending[cache] ?? start(id: id, cache: cache, data: data,
                                           spine: spine, tocAnchors: tocAnchors, priority: Task.currentPriority)
        let index = try await task.value
        try Task.checkCancellation()
        return index
    }

    @MainActor
    private static func start(id: String, cache: URL, data: Data,
                              spine: [EpubManifestItem], tocAnchors: [[String]],
                              priority: TaskPriority) -> Task<BookSearch, Error> {
        let directory = cache.deletingLastPathComponent().standardizedFileURL
        for url in Array(pending.keys) where url != cache
            && url.deletingLastPathComponent().standardizedFileURL == directory
            && bookID(forCacheItemName: url.lastPathComponent) == id {
            pending.removeValue(forKey: url)?.cancel()
        }
        let task = Task(priority: priority) {
            defer { if !Task.isCancelled { pending[cache] = nil } }
            return try await load(id: id, cache: cache, data: data, spine: spine, tocAnchors: tocAnchors)
        }
        pending[cache] = task
        return task
    }

    @MainActor
    static func removeCache(id: String, cacheRoot: URL = AppPaths.caches) {
        _ = activeCacheKeys.withLock { $0.removeValue(forKey: id) }
        try? clearCache(id: id, cacheRoot: cacheRoot)
    }

    @MainActor
    static func clearCache(id: String, cacheRoot: URL = AppPaths.caches) throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
        let directory = cacheDirectory(root: cacheRoot)
        let standardized = directory.standardizedFileURL
        for url in Array(pending.keys) where url.deletingLastPathComponent().standardizedFileURL == standardized
            && bookID(forCacheItemName: url.lastPathComponent) == id {
            pending.removeValue(forKey: url)?.cancel()
        }
        try cacheLock.withLock {
            try removeBookCaches(id: id, in: directory, keeping: nil)
        }
    }

    @MainActor
    static func clearAllCaches() throws {
        let directory = cacheDirectory()
        for url in Array(pending.keys) where url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL {
            pending.removeValue(forKey: url)?.cancel()
        }
        try cacheLock.withLock {
            try removeIfPresent(directory)
        }
    }

    static func clearExpiredCache() throws {
        try removeIfPresent(expiredDirectory)
    }

    private static func removeBookCaches(id: String, in directory: URL, keeping keptName: String?) throws {
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return
        }
        for item in items {
            let name = item.lastPathComponent
            if name != keptName, bookID(forCacheItemName: name) == id {
                try removeIfPresent(item)
            }
        }
    }

    private static func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {}
    }

    @concurrent
    private static func load(id: String, cache: URL, data: Data,
                             spine: [EpubManifestItem], tocAnchors: [[String]]) async throws -> BookSearch {
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        var requested = spine.indices.map { $0 < tocAnchors.count ? Set(tocAnchors[$0]) : [] }
        if let bytes = try? Data(contentsOf: cache, options: .mappedIfSafe),
           let cached = try? decoder.decode(CachedIndex.self, from: bytes),
           cached.chapters.count == spine.count,
           cached.anchors.count == spine.count {
            let attempted = cached.attemptedAnchors ?? cached.anchors.map { Set($0.keys) }
            if attempted.count == spine.count {
                if requested.indices.allSatisfy({ requested[$0].isSubset(of: attempted[$0]) }) {
                    return BookSearch(chapters: cached.chapters, anchors: cached.anchors)
                }
                for i in requested.indices { requested[i].formUnion(attempted[i]) }
            }
        }

        let archive = try Archive(data: data, accessMode: .read)
        let entries = Dictionary(archive.lazy.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let extractor = try await SearchTextExtractor()
        var chapters: [[Passage]] = []
        var anchors: [[String: Int]] = []
        var batch: [BatchItem] = []
        for (i, item) in spine.enumerated() {
            try Task.checkCancellation()
            var source = ""
            if item.isTextDocument {
                guard let entry = entries[item.path] else { throw EpubParsingError.entryNotFound(item.path) }
                var bytes = Data()
                _ = try archive.extract(entry) { bytes.append($0) }
                guard let text = String(data: bytes, encoding: epubTextEncoding(bytes)) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                source = text
            }
            batch.append(BatchItem(type: item.mediaType, source: source, anchors: Array(requested[i])))
            if batch.count == 32 || i + 1 == spine.count {
                let json = try await extractor.extract(batch)
                let decoded = try decoder.decode([ExtractedChapter].self, from: Data(json.utf8))
                chapters += decoded.map { $0.passages }
                anchors += decoded.map { $0.anchors }
                batch.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        let encoded = try JSONEncoder().encode(CachedIndex(chapters: chapters, anchors: anchors, attemptedAnchors: requested))
        try cacheLock.withLock {
            try Task.checkCancellation()
            let directory = cache.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if cache.lastPathComponent != id {
                try removeBookCaches(id: id, in: directory, keeping: cache.lastPathComponent)
            }
            try encoded.write(to: cache, options: .atomic)
        }
        return BookSearch(chapters: chapters, anchors: anchors)
    }
}

@MainActor
private final class SearchTextExtractor {
    private let webView = WKWebView()
    private let script: String

    init() throws {
        let offsets = try AppResourceSchemeHandler.data(named: "offsets.js")
        script = String(decoding: offsets, as: UTF8.self) + "\n" + """
        const parser = new DOMParser();
        return JSON.stringify(batch.map(({type, source, anchors}) => {
          if (!source) return { passages: [], anchors: {} };
          const chapter = parser.parseFromString(source, type);
          if (!chapter.body) throw new Error("Invalid EPUB chapter");
          const passages = textBlocks(chapter).map(({ start, text }) => [start, text]);
          const resolvedAnchors = anchors && anchors.length ? anchorOffsets(chapter, anchors) : {};
          return { passages, anchors: resolvedAnchors };
        }));
        """
    }

    func extract(_ batch: [BookSearch.BatchItem]) async throws -> String {
        let payload: [[String: Any]] = batch.map { ["type": $0.type, "source": $0.source, "anchors": $0.anchors] }
        let result = try await webView.callAsyncJavaScript(script, arguments: ["batch": payload],
                                                           contentWorld: .defaultClient)
        guard let json = result as? String else { throw CocoaError(.coderInvalidValue) }
        return json
    }
}
