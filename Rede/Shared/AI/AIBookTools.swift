import Foundation

nonisolated enum AIJSONValue: Sendable, Hashable {
    case string(String)
    case int(Int)
    case bool(Bool)
    case array([AIJSONValue])
    case object([String: AIJSONValue])

    var rawValue: Any {
        switch self {
        case .string(let value): value
        case .int(let value): value
        case .bool(let value): value
        case .array(let list): list.map(\.rawValue)
        case .object(let dict): dict.mapValues(\.rawValue)
        }
    }
}

nonisolated struct AIToolDefinition: Sendable, Hashable {
    let name: String
    let description: String
    let parameters: AIJSONValue
}

struct AIBookSnapshot: Sendable {
    struct TOCEntry: Sendable {
        let title: String
        let depth: Int
        let chapterIndex: Int?
        let fragment: String?
    }

    struct AnnotationItem: Sendable {
        let kind: String
        let chapter: Int
        let start: Int
        let end: Int
        let text: String
        let note: String
    }

    let bookID: String
    let title: String
    let author: String
    let chapterLengths: [Int]
    let toc: [TOCEntry]
    let currentBreadcrumb: String?
    let currentChapter: Int?
    let currentOffset: Int?
    let progressText: String?
    let epubData: Data
    let spine: [EpubManifestItem]
    let tocAnchors: [[String]]
    let conversion: ChineseConversion?
    let annotations: [AnnotationItem]
}

actor AIBookToolbox {
    private var snapshot: AIBookSnapshot
    private var index: BookSearch?

    init(snapshot: AIBookSnapshot) {
        self.snapshot = snapshot
    }

    func update(_ snapshot: AIBookSnapshot) {
        if self.snapshot.bookID != snapshot.bookID || self.snapshot.conversion != snapshot.conversion {
            index = nil
        }
        self.snapshot = snapshot
    }

    func ensureIndex() async throws -> BookSearch {
        if let index { return index }
        let prepared = try await BookSearch.prepare(
            id: snapshot.bookID,
            data: snapshot.epubData,
            spine: snapshot.spine,
            tocAnchors: snapshot.tocAnchors
        )
        let converted = try await prepared.applying(snapshot.conversion)
        index = converted
        return converted
    }

    func instructions() -> String {
        var lines: [String] = [
            "你是 Rede 阅读器内置的中文阅读助手。回答应简洁、准确、贴合原书内容。",
            "严禁剧透用户当前阅读进度之后的情节，除非用户明确要求查看后续内容。",
            "你可以调用工具查阅目录（get_toc）、按物理章节和偏移读取原文（read_chapter）、全文检索（search_book）以及查看用户的划线与笔记（get_annotations）。",
            "当上下文不足时请主动调用工具，不要编造书中不存在的情节或引文。",
            "",
            "<book>",
            "书名：\(snapshot.title)",
        ]
        if !snapshot.author.isEmpty {
            lines.append("作者：\(snapshot.author)")
        }
        lines.append("物理章节数：\(snapshot.spine.count)")
        if !snapshot.toc.isEmpty, snapshot.toc.count <= 200 {
            lines.append("目录：")
            for entry in snapshot.toc {
                let indent = String(repeating: "  ", count: entry.depth)
                if let idx = entry.chapterIndex {
                    lines.append("\(indent)- \(entry.title) (chapter: \(idx))")
                } else {
                    lines.append("\(indent)- \(entry.title)")
                }
            }
        }
        lines.append("</book>")
        return lines.joined(separator: "\n")
    }

    func composeUserInput(text: String, quote: AIQuoteAnchor?) async -> String {
        var blocks: [String] = []
        if let chapter = snapshot.currentChapter {
            var parts: [String] = []
            if let breadcrumb = snapshot.currentBreadcrumb, !breadcrumb.isEmpty {
                parts.append(breadcrumb)
            }
            var coord = "chapter: \(chapter)"
            if let offset = snapshot.currentOffset {
                coord += ", offset: \(offset)"
            }
            if let progress = snapshot.progressText {
                coord += ", 进度 \(progress)"
            }
            parts.append("(\(coord))")
            blocks.append("[当前位置: \(parts.joined(separator: " "))]")
        }

        if let quote {
            var quoteLines: [String] = []
            var attrs = "chapter=\"\(quote.chapter)\" start=\"\(quote.start)\" end=\"\(quote.end)\""
            if let title = quote.chapterTitle, !title.isEmpty {
                attrs += " title=\"\(title)\""
            }
            quoteLines.append("<selection \(attrs)>")
            if let index = try? await ensureIndex() {
                let windowStart = max(0, quote.start - 1000)
                let windowLength = (quote.end - windowStart) + 600
                if let slice = index.readChapter(quote.chapter, offset: windowStart, length: windowLength),
                   !slice.text.isEmpty {
                    quoteLines.append("<surrounding_text start=\"\(slice.start)\" end=\"\(slice.end)\" chapter_length=\"\(slice.totalLength)\">")
                    quoteLines.append(slice.text)
                    quoteLines.append("</surrounding_text>")
                }
            }
            quoteLines.append("<selected_text>")
            quoteLines.append(quote.text)
            quoteLines.append("</selected_text>")
            quoteLines.append("</selection>")
            blocks.append(quoteLines.joined(separator: "\n"))
        }

        blocks.append(text)
        return blocks.joined(separator: "\n\n")
    }

    static let toolDefinitions: [AIToolDefinition] = [
        AIToolDefinition(
            name: "get_toc",
            description: "获取书籍目录（含层次深度 depth、物理章节索引 chapterIndex、起始字符偏移 offset、章节字数 length 及总物理章节数 totalSpineChapters）。无目录时按物理章节返回。",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "offset": .object([
                        "type": .string("integer"),
                        "description": .string("起始目录项索引，默认 0"),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "description": .string("返回条目数上限，默认 200，最大 1000"),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
        AIToolDefinition(
            name: "read_chapter",
            description: "按物理章节索引与字符偏移读取原书正文。配合 get_toc 或 search_book 返回的 chapterIndex 和 offset 使用。",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "chapterIndex": .object([
                        "type": .string("integer"),
                        "description": .string("物理章节索引（从 0 开始）"),
                    ]),
                    "offset": .object([
                        "type": .string("integer"),
                        "description": .string("章节内起始字符偏移，默认 0"),
                    ]),
                    "length": .object([
                        "type": .string("integer"),
                        "description": .string("读取字符数，默认 8000，最大 50000"),
                    ]),
                ]),
                "required": .array([.string("chapterIndex")]),
                "additionalProperties": .bool(false),
            ])
        ),
        AIToolDefinition(
            name: "search_book",
            description: "在全书正文中检索关键词，返回命中总数及各命中位置的 chapterIndex、offset 和上下文片段。",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object([
                        "type": .string("string"),
                        "description": .string("要检索的关键词"),
                    ]),
                    "offset": .object([
                        "type": .string("integer"),
                        "description": .string("分页起始位置，默认 0"),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "description": .string("返回命中条数上限，默认 30，最大 200"),
                    ]),
                ]),
                "required": .array([.string("query")]),
                "additionalProperties": .bool(false),
            ])
        ),
        AIToolDefinition(
            name: "get_annotations",
            description: "获取用户在本书中的高亮、笔记和书签。",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "chapterIndex": .object([
                        "type": .string("integer"),
                        "description": .string("可选，仅返回指定物理章节的标注"),
                    ]),
                    "kind": .object([
                        "type": .string("string"),
                        "enum": .array([.string("highlight"), .string("bookmark")]),
                        "description": .string("可选，按类型过滤"),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
    ]

    static func statusLabel(for name: String, arguments: String) -> String {
        let args = parseJSON(arguments)
        switch name {
        case "get_toc":
            return "正在查看目录…"
        case "read_chapter":
            if let index = args["chapterIndex"] as? Int {
                return "正在翻阅第 \(index + 1) 章…"
            }
            return "正在翻阅正文…"
        case "search_book":
            if let query = args["query"] as? String, !query.isEmpty {
                return "正在全文检索「\(query)」…"
            }
            return "正在全文检索…"
        case "get_annotations":
            return "正在查看笔记与标注…"
        default:
            return "正在查阅书籍…"
        }
    }

    func execute(name: String, arguments: String) async -> String {
        let args = Self.parseJSON(arguments)
        do {
            switch name {
            case "get_toc":
                return try await runGetTOC(args)
            case "read_chapter":
                return try await runReadChapter(args)
            case "search_book":
                return try await runSearchBook(args)
            case "get_annotations":
                return runGetAnnotations(args)
            default:
                return Self.encodeJSON(["error": "未知工具：\(name)"])
            }
        } catch {
            return Self.encodeJSON(["error": error.localizedDescription])
        }
    }

    private func runGetTOC(_ args: [String: Any]) async throws -> String {
        let index = try await ensureIndex()
        let offset = max(0, args["offset"] as? Int ?? 0)
        let limit = min(max(1, args["limit"] as? Int ?? 200), 1000)

        if snapshot.toc.isEmpty {
            let total = index.chapterCount
            let end = min(offset + limit, total)
            let items: [[String: Any]] = (offset..<end).map { idx in
                [
                    "title": "第 \(idx + 1) 章",
                    "depth": 0,
                    "chapterIndex": idx,
                    "offset": 0,
                    "length": index.chapterLength(idx),
                ]
            }
            return Self.encodeJSON([
                "totalEntries": total,
                "totalSpineChapters": total,
                "items": items,
            ])
        }

        let total = snapshot.toc.count
        let end = min(offset + limit, total)
        let items: [[String: Any]] = (offset..<end).map { i in
            let entry = snapshot.toc[i]
            var dict: [String: Any] = [
                "title": entry.title,
                "depth": entry.depth,
            ]
            if let chapterIndex = entry.chapterIndex {
                dict["chapterIndex"] = chapterIndex
                let anchorOffset = entry.fragment.flatMap { index.anchorOffset(chapter: chapterIndex, fragment: $0) } ?? 0
                dict["offset"] = anchorOffset
                dict["length"] = index.chapterLength(chapterIndex)
            }
            return dict
        }
        return Self.encodeJSON([
            "totalEntries": total,
            "totalSpineChapters": index.chapterCount,
            "items": items,
        ])
    }

    private func runReadChapter(_ args: [String: Any]) async throws -> String {
        guard let chapterIndex = args["chapterIndex"] as? Int else {
            return Self.encodeJSON(["error": "缺少 chapterIndex 参数"])
        }
        let offset = max(0, args["offset"] as? Int ?? 0)
        let length = min(max(1, args["length"] as? Int ?? 8000), 50000)
        let index = try await ensureIndex()
        guard let slice = index.readChapter(chapterIndex, offset: offset, length: length) else {
            return Self.encodeJSON(["error": "章节索引超出范围（共 \(index.chapterCount) 章）"])
        }
        return Self.encodeJSON([
            "chapterIndex": chapterIndex,
            "start": slice.start,
            "end": slice.end,
            "totalLength": slice.totalLength,
            "text": slice.text,
        ])
    }

    private func runSearchBook(_ args: [String: Any]) async throws -> String {
        guard let query = args["query"] as? String, !query.isEmpty else {
            return Self.encodeJSON(["error": "缺少 query 参数"])
        }
        let offset = max(0, args["offset"] as? Int ?? 0)
        let limit = min(max(1, args["limit"] as? Int ?? 30), 200)
        let index = try await ensureIndex()
        let hits = try await index.search(query)
        let end = min(offset + limit, hits.count)
        let items: [[String: Any]] = (offset..<end).map { i in
            let hit = hits[i]
            let range = index.range(of: hit, length: query.utf16.count)
            let snippet = index.snippet(hit, length: query.utf16.count)
            return [
                "chapterIndex": hit.chapter,
                "offset": range.lowerBound,
                "snippet": "\(snippet.before)\(snippet.match)\(snippet.after)",
            ]
        }
        return Self.encodeJSON([
            "query": query,
            "totalHits": hits.count,
            "items": items,
        ])
    }

    private func runGetAnnotations(_ args: [String: Any]) -> String {
        let chapterFilter = args["chapterIndex"] as? Int
        let kindFilter = args["kind"] as? String
        let filtered = snapshot.annotations.filter { item in
            if let chapterFilter, item.chapter != chapterFilter { return false }
            if let kindFilter, item.kind != kindFilter { return false }
            return true
        }
        let items: [[String: Any]] = filtered.map { item in
            [
                "kind": item.kind,
                "chapter": item.chapter,
                "start": item.start,
                "end": item.end,
                "text": item.text,
                "note": item.note,
            ]
        }
        return Self.encodeJSON([
            "total": items.count,
            "items": items,
        ])
    }

    private static func parseJSON(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    private static func encodeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }
}
