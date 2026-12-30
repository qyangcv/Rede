import Foundation
import WebKit

nonisolated struct BookChangeReport: Equatable, Sendable {
    let baseDigest: String
    let candidateDigest: String
    let baseSpineCount: Int
    let candidateSpineCount: Int
    let changedCanonicalChapters: Set<Int>
    let changedSpineSourceChapters: Set<Int>
    let changedSpinePositions: Set<Int>
    let changedTOCRelationships: Bool
    let changedMetadata: Bool
    let changedCover: Bool
    let baseToCandidateSpineIndex: [Int: Int]

    var hasAnyChange: Bool {
        baseDigest != candidateDigest
    }

    var hasCoordinateSpaceChange: Bool {
        !changedCanonicalChapters.isEmpty || !changedSpinePositions.isEmpty || changedTOCRelationships
    }

    var affectedChapters: Set<Int> {
        changedCanonicalChapters.union(changedSpinePositions)
    }

    var isPresentationOnly: Bool {
        !hasCoordinateSpaceChange && !changedTOCRelationships
    }
}

nonisolated enum BookChangeAnalysisError: LocalizedError, Sendable {
    case unreadableChapterEncoding(String)
    case canonicalExtractionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableChapterEncoding(let path):
            return "无法解码章节文本：\(path)"
        case .canonicalExtractionFailed(let detail):
            return "正文坐标分析失败：\(detail)"
        }
    }
}

nonisolated enum BookChangeAnalysis {
    private static let canonicalBatchSize = 8

    private struct FlattenedTOCEntry: Equatable {
        let id: String
        let title: String
        let path: String
        let fragment: String?
        let spineIndex: Int?
    }

    fileprivate struct ChapterDiffJob: Sendable {
        let chapterIndex: Int
        let mediaType: String
        let baseSource: String
        let candidateSource: String
        let anchors: [String]
    }

    fileprivate struct ChapterDiffOutput: Decodable, Sendable {
        let canonicalChanged: Bool
        let anchorsChanged: Bool
    }

    @concurrent
    static func analyze(
        snapshot: WorkspaceSnapshot,
        candidateDigest: String,
        candidateEpub: EpubBook,
        baseEpub: EpubBook? = nil
    ) async throws -> BookChangeReport {
        try Task.checkCancellation()
        let baseDigest = snapshot.baseDigest
        if baseDigest == candidateDigest || !snapshot.hasModifications {
            let spineCount = candidateEpub.model.spine.count
            let identityMap = Dictionary(uniqueKeysWithValues: (0..<spineCount).map { ($0, $0) })
            return BookChangeReport(
                baseDigest: baseDigest,
                candidateDigest: candidateDigest,
                baseSpineCount: spineCount,
                candidateSpineCount: spineCount,
                changedCanonicalChapters: [],
                changedSpineSourceChapters: [],
                changedSpinePositions: [],
                changedTOCRelationships: false,
                changedMetadata: false,
                changedCover: false,
                baseToCandidateSpineIndex: identityMap
            )
        }

        let resolvedBaseEpub = try baseEpub ?? parseEpub(snapshot.baseArchive.data)
        return try await compare(
            baseDigest: baseDigest,
            candidateDigest: candidateDigest,
            baseEpub: resolvedBaseEpub,
            candidateEpub: candidateEpub,
            changedPaths: snapshot.changedPaths,
            opfPath: snapshot.package.opfPath,
            readBaseBytes: { path in try snapshot.baseArchive.data(at: path) },
            readCandidateBytes: { path in try snapshot.data(at: path) }
        )
    }

    @concurrent
    static func analyze(baseData: Data, candidateData: Data) async throws -> BookChangeReport {
        try Task.checkCancellation()
        let baseDigest = EpubContentDigest.sha256(baseData)
        let candidateDigest = EpubContentDigest.sha256(candidateData)
        let baseEpub = try parseEpub(baseData)
        if baseDigest == candidateDigest {
            let identityMap = Dictionary(uniqueKeysWithValues: baseEpub.model.spine.indices.map { ($0, $0) })
            return BookChangeReport(
                baseDigest: baseDigest,
                candidateDigest: candidateDigest,
                baseSpineCount: baseEpub.model.spine.count,
                candidateSpineCount: baseEpub.model.spine.count,
                changedCanonicalChapters: [],
                changedSpineSourceChapters: [],
                changedSpinePositions: [],
                changedTOCRelationships: false,
                changedMetadata: false,
                changedCover: false,
                baseToCandidateSpineIndex: identityMap
            )
        }
        let candidateEpub = try parseEpub(candidateData)
        return try await compare(
            baseDigest: baseDigest,
            candidateDigest: candidateDigest,
            baseEpub: baseEpub,
            candidateEpub: candidateEpub,
            changedPaths: nil,
            opfPath: nil,
            readBaseBytes: { path in try baseEpub.fetcher.data(at: path) },
            readCandidateBytes: { path in try candidateEpub.fetcher.data(at: path) }
        )
    }

    private static func compare(
        baseDigest: String,
        candidateDigest: String,
        baseEpub: EpubBook,
        candidateEpub: EpubBook,
        changedPaths: Set<String>?,
        opfPath: String?,
        readBaseBytes: (String) throws -> Data,
        readCandidateBytes: (String) throws -> Data
    ) async throws -> BookChangeReport {
        let baseSpine = baseEpub.model.spine
        let candidateSpine = candidateEpub.model.spine

        var changedSpinePositions: Set<Int> = []
        let maxSpine = max(baseSpine.count, candidateSpine.count)
        for index in 0..<maxSpine {
            if index >= baseSpine.count
                || index >= candidateSpine.count
                || baseSpine[index].path != candidateSpine[index].path
                || baseSpine[index].mediaType != candidateSpine[index].mediaType {
                changedSpinePositions.insert(index)
            }
        }

        let candidateIndicesByPath = Dictionary(grouping: candidateSpine.indices, by: { candidateSpine[$0].path })
        var baseToCandidateSpineIndex: [Int: Int] = [:]
        for (index, item) in baseSpine.enumerated() {
            if index < candidateSpine.count, candidateSpine[index].path == item.path {
                baseToCandidateSpineIndex[index] = index
            } else if let matches = candidateIndicesByPath[item.path], matches.count == 1 {
                baseToCandidateSpineIndex[index] = matches[0]
            }
        }

        let baseTOC = flattenTOC(baseEpub.model.toc, spine: baseSpine)
        let candidateTOC = flattenTOC(candidateEpub.model.toc, spine: candidateSpine)
        var changedTOCRelationships = baseTOC.count != candidateTOC.count
        if !changedTOCRelationships {
            for (lhs, rhs) in zip(baseTOC, candidateTOC) {
                if lhs.id != rhs.id
                    || lhs.path != rhs.path
                    || lhs.fragment != rhs.fragment
                    || lhs.spineIndex != rhs.spineIndex {
                    changedTOCRelationships = true
                    break
                }
            }
        }

        let tocAnchorsByChapter = collectAnchorsByChapter(baseTOC: baseTOC, candidateTOC: candidateTOC)

        var changedCanonicalChapters: Set<Int> = []
        var changedSpineSourceChapters: Set<Int> = []
        var batch: [ChapterDiffJob] = []
        batch.reserveCapacity(canonicalBatchSize)
        var comparator: CanonicalStreamComparator?

        func flushBatch() async throws {
            guard !batch.isEmpty else { return }
            try Task.checkCancellation()
            let currentComparator: CanonicalStreamComparator
            if let existing = comparator {
                currentComparator = existing
            } else {
                currentComparator = try await CanonicalStreamComparator.shared()
                comparator = currentComparator
            }
            let slice = batch
            batch.removeAll(keepingCapacity: true)
            let results = try await currentComparator.compare(slice)
            guard results.count == slice.count else {
                throw BookChangeAnalysisError.canonicalExtractionFailed("章节数量不匹配")
            }
            for (job, output) in zip(slice, results) {
                if output.canonicalChanged {
                    changedCanonicalChapters.insert(job.chapterIndex)
                }
                if output.anchorsChanged {
                    changedTOCRelationships = true
                }
            }
        }

        let sharedCount = min(baseSpine.count, candidateSpine.count)
        for index in 0..<sharedCount {
            try Task.checkCancellation()
            let baseItem = baseSpine[index]
            let candidateItem = candidateSpine[index]
            guard baseItem.path == candidateItem.path,
                  baseItem.mediaType == candidateItem.mediaType else {
                changedSpineSourceChapters.insert(index)
                continue
            }

            if let changedPaths,
               !changedPaths.contains(baseItem.path),
               baseItem.path != opfPath {
                continue
            }

            let baseBytes = try readBaseBytes(baseItem.path)
            let candidateBytes = try readCandidateBytes(candidateItem.path)
            if baseBytes == candidateBytes {
                continue
            }

            changedSpineSourceChapters.insert(index)

            if !baseItem.isTextDocument {
                changedCanonicalChapters.insert(index)
                continue
            }

            guard let baseSource = String(data: baseBytes, encoding: epubTextEncoding(baseBytes)),
                  let candidateSource = String(data: candidateBytes, encoding: epubTextEncoding(candidateBytes)) else {
                throw BookChangeAnalysisError.unreadableChapterEncoding(baseItem.path)
            }

            batch.append(ChapterDiffJob(
                chapterIndex: index,
                mediaType: baseItem.mediaType,
                baseSource: baseSource,
                candidateSource: candidateSource,
                anchors: Array(tocAnchorsByChapter[index] ?? [])
            ))
            if batch.count >= canonicalBatchSize {
                try await flushBatch()
            }
        }
        try await flushBatch()

        let changedMetadata = metadataChanged(baseEpub.model.metadata, candidateEpub.model.metadata)
        let changedCover = coverChanged(
            baseEpub,
            candidateEpub,
            changedPaths: changedPaths,
            readBaseBytes: readBaseBytes,
            readCandidateBytes: readCandidateBytes
        )

        return BookChangeReport(
            baseDigest: baseDigest,
            candidateDigest: candidateDigest,
            baseSpineCount: baseSpine.count,
            candidateSpineCount: candidateSpine.count,
            changedCanonicalChapters: changedCanonicalChapters,
            changedSpineSourceChapters: changedSpineSourceChapters,
            changedSpinePositions: changedSpinePositions,
            changedTOCRelationships: changedTOCRelationships,
            changedMetadata: changedMetadata,
            changedCover: changedCover,
            baseToCandidateSpineIndex: baseToCandidateSpineIndex
        )
    }

    private static func flattenTOC(_ entries: [EpubTocEntry], spine: [EpubManifestItem]) -> [FlattenedTOCEntry] {
        let spineByPath = Dictionary(spine.enumerated().map { ($0.element.path, $0.offset) },
                                     uniquingKeysWith: { first, _ in first })
        var result: [FlattenedTOCEntry] = []
        func walk(_ list: [EpubTocEntry]) {
            for entry in list {
                result.append(FlattenedTOCEntry(
                    id: entry.id,
                    title: entry.title,
                    path: entry.path,
                    fragment: entry.fragment,
                    spineIndex: spineByPath[entry.path]
                ))
                walk(entry.children)
            }
        }
        walk(entries)
        return result
    }

    private static func collectAnchorsByChapter(
        baseTOC: [FlattenedTOCEntry],
        candidateTOC: [FlattenedTOCEntry]
    ) -> [Int: Set<String>] {
        var result: [Int: Set<String>] = [:]
        for entry in baseTOC {
            if let index = entry.spineIndex, let fragment = entry.fragment, !fragment.isEmpty {
                result[index, default: []].insert(fragment)
            }
        }
        for entry in candidateTOC {
            if let index = entry.spineIndex, let fragment = entry.fragment, !fragment.isEmpty {
                result[index, default: []].insert(fragment)
            }
        }
        return result
    }

    private static func metadataChanged(_ lhs: EpubMetadata, _ rhs: EpubMetadata) -> Bool {
        lhs.version != rhs.version
            || lhs.title != rhs.title
            || lhs.author != rhs.author
            || lhs.language != rhs.language
            || lhs.publisher != rhs.publisher
            || lhs.date != rhs.date
            || lhs.isbn != rhs.isbn
    }

    private static func coverChanged(
        _ lhs: EpubBook,
        _ rhs: EpubBook,
        changedPaths: Set<String>?,
        readBaseBytes: (String) throws -> Data,
        readCandidateBytes: (String) throws -> Data
    ) -> Bool {
        guard lhs.model.cover?.path == rhs.model.cover?.path else { return true }
        guard let coverPath = lhs.model.cover?.path else { return false }
        if let changedPaths, !changedPaths.contains(coverPath) {
            return false
        }
        let lhsData = try? readBaseBytes(coverPath)
        let rhsData = try? readCandidateBytes(coverPath)
        return lhsData != rhsData
    }
}

@MainActor
private final class CanonicalStreamComparator {
    private static var instance: CanonicalStreamComparator?
    private let webView = WKWebView()
    private let script: String

    static func shared() throws -> CanonicalStreamComparator {
        if let instance {
            return instance
        }
        let created = try CanonicalStreamComparator()
        instance = created
        return created
    }

    private init() throws {
        let offsets = try AppResourceSchemeHandler.data(named: "offsets.js")
        script = String(decoding: offsets, as: UTF8.self) + "\n" + """
        const parser = new DOMParser();
        function extractStream(doc) {
          const list = units(doc);
          const stream = [];
          let pendingText = "";
          for (const unit of list) {
            if (unit.text) {
              pendingText += unit.node.data;
            } else {
              if (pendingText.length > 0) {
                stream.push("t:" + pendingText);
                pendingText = "";
              }
              stream.push("m:" + unit.node.localName);
            }
          }
          if (pendingText.length > 0) {
            stream.push("t:" + pendingText);
          }
          return stream;
        }
        function arraysEqual(a, b) {
          if (a.length !== b.length) return false;
          for (let i = 0; i < a.length; i++) {
            if (a[i] !== b[i]) return false;
          }
          return true;
        }
        function objectsEqual(a, b) {
          const ka = Object.keys(a);
          const kb = Object.keys(b);
          if (ka.length !== kb.length) return false;
          for (const k of ka) {
            if (a[k] !== b[k]) return false;
          }
          return true;
        }
        return JSON.stringify(batch.map(({type, baseSource, candidateSource, anchors}) => {
          const candDoc = parser.parseFromString(candidateSource, type);
          if (!candDoc.body || candDoc.getElementsByTagName("parsererror").length > 0) {
            throw new Error("Candidate EPUB chapter parse error");
          }
          const baseDoc = parser.parseFromString(baseSource, type);
          if (!baseDoc.body || baseDoc.getElementsByTagName("parsererror").length > 0) {
            return { canonicalChanged: true, anchorsChanged: !!(anchors && anchors.length > 0) };
          }
          const baseStream = extractStream(baseDoc);
          const candStream = extractStream(candDoc);
          const canonicalChanged = !arraysEqual(baseStream, candStream);
          let anchorsChanged = false;
          if (anchors && anchors.length > 0) {
            const baseAnchors = anchorOffsets(baseDoc, anchors);
            const candAnchors = anchorOffsets(candDoc, anchors);
            anchorsChanged = !objectsEqual(baseAnchors, candAnchors);
          }
          return { canonicalChanged, anchorsChanged };
        }));
        """
    }

    func compare(_ batch: [BookChangeAnalysis.ChapterDiffJob]) async throws -> [BookChangeAnalysis.ChapterDiffOutput] {
        let payload: [[String: Any]] = batch.map {
            [
                "type": $0.mediaType,
                "baseSource": $0.baseSource,
                "candidateSource": $0.candidateSource,
                "anchors": $0.anchors,
            ]
        }
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                script,
                arguments: ["batch": payload],
                contentWorld: .defaultClient
            )
        } catch {
            throw BookChangeAnalysisError.canonicalExtractionFailed(error.localizedDescription)
        }
        guard let json = result as? String else {
            throw BookChangeAnalysisError.canonicalExtractionFailed("返回结果格式无效")
        }
        return try JSONDecoder().decode([BookChangeAnalysis.ChapterDiffOutput].self, from: Data(json.utf8))
    }
}
