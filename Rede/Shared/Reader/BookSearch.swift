import Foundation
import OpenCC
import WebKit
import ZIPFoundation

nonisolated struct BookSearch {
    struct Passage: Codable {
        let start: Int
        let units: [UInt16]
        let offsetMap: OffsetMap

        init(start: Int, units: [UInt16], offsetMap: OffsetMap = OffsetMap()) {
            self.start = start
            self.units = units
            self.offsetMap = offsetMap
        }

        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            start = try values.decode(Int.self)
            units = Array(try values.decode(String.self).utf16)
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
        return last.start + last.units.count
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
            let pEnd = passage.start + passage.units.count
            if pEnd <= clampedStart { continue }
            if pStart >= clampedEnd { break }
            var lo = max(0, clampedStart - pStart)
            var hi = min(passage.units.count, clampedEnd - pStart)
            if lo > 0, UTF16.isTrailSurrogate(passage.units[lo]) { lo -= 1 }
            if hi < passage.units.count, UTF16.isTrailSurrogate(passage.units[hi]) { hi += 1 }
            if lo < hi {
                if actualStart == nil { actualStart = pStart + lo }
                actualEnd = max(actualEnd, pStart + hi)
                parts.append(String(decoding: passage.units[lo..<hi], as: UTF16.self))
            }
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
    private static let cacheLock = NSLock()

    private static func cacheURL(id: String, root: URL) -> URL {
        root.appending(path: "Rede/BookSearch-v2", directoryHint: .isDirectory)
            .appendingPathComponent(id)
    }

    @MainActor
    static func prewarm(id: String, data: @autoclosure () -> Data?, spine: [EpubManifestItem],
                        tocAnchors: [[String]], cacheRoot: URL = .cachesDirectory) {
        let cache = cacheURL(id: id, root: cacheRoot)
        guard pending[cache] == nil, !FileManager.default.fileExists(atPath: cache.path),
              let data = data() else { return }
        _ = start(cache: cache, data: data, spine: spine, tocAnchors: tocAnchors, priority: .background)
    }

    @MainActor
    static func prepare(id: String, data: Data, spine: [EpubManifestItem],
                        tocAnchors: [[String]], cacheRoot: URL = .cachesDirectory) async throws -> BookSearch {
        try Task.checkCancellation()
        let cache = cacheURL(id: id, root: cacheRoot)
        let task = pending[cache] ?? start(cache: cache, data: data, spine: spine,
                                           tocAnchors: tocAnchors, priority: Task.currentPriority)
        let index = try await task.value
        try Task.checkCancellation()
        return index
    }

    @MainActor
    private static func start(cache: URL, data: Data, spine: [EpubManifestItem],
                              tocAnchors: [[String]], priority: TaskPriority) -> Task<BookSearch, Error> {
        let task = Task(priority: priority) {
            defer { if !Task.isCancelled { pending[cache] = nil } }
            return try await load(cache: cache, data: data, spine: spine, tocAnchors: tocAnchors)
        }
        pending[cache] = task
        return task
    }

    @MainActor
    static func removeCache(id: String, cacheRoot: URL = .cachesDirectory) {
        guard !id.isEmpty else { return }
        let cache = cacheURL(id: id, root: cacheRoot)
        pending.removeValue(forKey: cache)?.cancel()
        cacheLock.withLock {
            try? FileManager.default.removeItem(at: cache)
        }
    }

    @concurrent
    private static func load(cache: URL, data: Data, spine: [EpubManifestItem],
                             tocAnchors: [[String]]) async throws -> BookSearch {
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        if let bytes = try? Data(contentsOf: cache, options: .mappedIfSafe),
           let cached = try? decoder.decode(CachedIndex.self, from: bytes),
           cached.chapters.count == spine.count,
           cached.anchors.count == spine.count {
            let needsAnchors = tocAnchors.enumerated().contains { index, ids in
                index < cached.anchors.count && ids.contains { cached.anchors[index][$0] == nil }
            }
            if !needsAnchors {
                return BookSearch(chapters: cached.chapters, anchors: cached.anchors)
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
            let type = item.mediaType
            var source = ""
            if ["application/xhtml+xml", "text/html", "application/xml", "text/xml"].contains(type) {
                guard let entry = entries[item.path] else { throw EpubParsingError.entryNotFound(item.path) }
                var bytes = Data()
                _ = try archive.extract(entry) { bytes.append($0) }
                let utf16 = bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff])
                guard let text = String(data: bytes, encoding: utf16 ? .utf16 : .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                source = text
            }
            let ids = i < tocAnchors.count ? tocAnchors[i] : []
            batch.append(BatchItem(type: type, source: source, anchors: ids))
            if batch.count == 32 || i + 1 == spine.count {
                let json = try await extractor.extract(batch)
                let decoded = try decoder.decode([ExtractedChapter].self, from: Data(json.utf8))
                chapters += decoded.map { $0.passages }
                anchors += decoded.map { $0.anchors }
                batch.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        let encoded = try JSONEncoder().encode(CachedIndex(chapters: chapters, anchors: anchors))
        try cacheLock.withLock {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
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
        const blocks = "p,div,li,h1,h2,h3,h4,h5,h6,td,th,blockquote,section,article,pre,figcaption";
        return JSON.stringify(batch.map(({type, source, anchors}) => {
          if (!source) return { passages: [], anchors: {} };
          const chapter = parser.parseFromString(source, type);
          if (!chapter.body) throw new Error("Invalid EPUB chapter");
          const passages = [];
          const breaks = chapter.querySelectorAll("br,hr");
          let nextBreak = 0, owner, current;
          for (const unit of units(chapter)) {
            while (nextBreak < breaks.length &&
                   breaks[nextBreak].compareDocumentPosition(unit.node) & Node.DOCUMENT_POSITION_FOLLOWING) {
              current = null;
              nextBreak++;
            }
            const parent = unit.node.parentElement;
            if (!unit.text || parent.closest("script,style,template,[hidden]")) {
              current = null;
              continue;
            }
            const block = parent.closest(blocks);
            if (!current || block !== owner) {
              current = [unit.start, ""];
              passages.push(current);
              owner = block;
            }
            current[1] += unit.node.data;
          }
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
