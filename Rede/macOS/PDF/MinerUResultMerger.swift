import Foundation
import UniformTypeIdentifiers
import ZIPFoundation

nonisolated struct PdfMergedDocument {
    let pages: [PdfParsedPage]
    let images: [PdfImageAsset]
}

nonisolated struct PdfBodyMargins {
    let left: Double
    let right: Double
    var width: Double { right - left }

    init(_ boxes: [PdfBBox]) {
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        left = boxes.isEmpty ? 100 : median(boxes.map(\.x0))
        right = boxes.isEmpty ? 900 : median(boxes.map(\.x1))
    }
}

nonisolated struct PdfParsedPage {
    let index: Int
    var blocks: [PdfBlock]
    var margins = PdfBodyMargins([])

    var printedContents: (starts: Bool, continues: Bool) {
        printedContents(knownTitles: [])
    }

    func printedContents(knownTitles: Set<String>) -> (starts: Bool, continues: Bool) {
        func titleKey(_ title: String) -> String {
            title.filter { !$0.isWhitespace && !$0.isPunctuation }.lowercased()
        }

        let entries = blocks.flatMap { block -> [String] in
            if case .list(let rows) = block.kind { return rows.map { $0.map(\.text).joined() } }
            return block.text.components(separatedBy: .newlines)
        }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !entries.isEmpty else { return (false, false) }

        let headings = ["目录", "总目录", "全书目录", "分卷目录", "简明目录", "详细目录", "contents", "tableofcontents"]
        let marked = entries.prefix(3).contains {
            headings.contains(titleKey($0)) || $0.contains(/(?i)^(?:(?:总|全\s*书|分\s*卷|简\s*明|详\s*细)?\s*目\s*录|(?:table\s*of\s*)?contents)\s/)
        }
        let listings = entries.filter { $0.contains(/(?:^|\s|[\/.·•…])\s*\d+$/) }.count
        let numbered = listings >= 2 && listings * 2 >= entries.count
        let lengths = entries.map(\.count)
        let noProse = lengths.allSatisfy { $0 <= 65 } && lengths.reduce(0, +) <= 28 * entries.count
        guard noProse, entries.count >= 3 else {
            return (marked && (listings > 0 || entries.count == 1), numbered)
        }

        let titles = Set(knownTitles.map(titleKey)).subtracting([""])
        var matchedKnownCount = 0
        var shortLines = 0
        for entry in entries {
            let known = !titles.isEmpty && titles.contains(titleKey(entry))
            if known { matchedKnownCount += 1 }
            if known || entry.count <= 28 || PdfBlock.isHeading(entry) { shortLines += 1 }
        }
        if entries.count >= 8, !entries.contains(where: { $0.contains(/[。！？]$|“.*”|‘.*’|「.*」|『.*』|".*"|'.*'/) }) {
            if matchedKnownCount >= 3 { return (true, true) }
            let structural = entries.filter {
                $0.contains(/^(?:第[零〇一二三四五六七八九十百千万0-9]+[卷部篇回章节]|[一二三四五六七八九十]+[、.．]|Chapter\s+\d+|Part\s+[0-9IVX]+)/)
            }.count
            if structural >= 3, lengths.filter({ $0 <= 28 }).count * 10 >= entries.count * 8 {
                return (true, true)
            }
        }
        let inferred = entries.count >= 6 && matchedKnownCount >= 4 && matchedKnownCount * 2 >= entries.count
        let shortLineRatio = Double(shortLines) / Double(entries.count)
        let unnumbered = matchedKnownCount >= 2 || (entries.count >= 5 && shortLineRatio >= 0.85)
        return (marked || inferred, numbered || unnumbered)
    }
}

nonisolated struct PdfImageAsset {
    let path: String
    let mediaType: String
    let data: Data
}

nonisolated struct PdfBBox {
    let x0: Double
    let y0: Double
    let x1: Double
    let y1: Double

    init?(_ values: [Double]?) {
        guard let values, values.count == 4 else { return nil }
        x0 = values[0]
        y0 = values[1]
        x1 = values[2]
        y1 = values[3]
    }

    var height: Double { y1 - y0 }
    var width: Double { x1 - x0 }
    var fullBleed: Bool { width >= 850 && height >= 850 }
}

nonisolated enum PdfInlineRun {
    case text(String)
    case equation(String)
    case code(String)
    case noteMarker(number: String)
    case pageBoundary(Int)

    var text: String {
        switch self {
        case .text(let text), .equation(let text), .code(let text), .noteMarker(let text): text
        case .pageBoundary: ""
        }
    }
}

nonisolated struct PdfBlock {
    enum Kind {
        case title(level: Int)
        case paragraph
        case header
        case image(path: String, footnote: [PdfInlineRun])
        case table(html: String, footnote: [PdfInlineRun], paths: [String: String])
        case equation
        case list([[PdfInlineRun]])
        case footnote
        case aside
        case code
    }

    enum Alignment { case body, center, right }

    var kind: Kind
    var runs: [PdfInlineRun]
    let bbox: PdfBBox?

    var text: String {
        runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func alignment(in margins: PdfBodyMargins) -> Alignment {
        let text = self.text
        guard let bbox, text.count <= 80 else { return .body }
        let left = bbox.x0 - margins.left
        let right = margins.right - bbox.x1
        let multiline = text.contains(where: \.isNewline)
        if text.count <= 60, left >= 240, abs(right) <= 65,
           !(bbox.height > bbox.width * 1.15 && multiline), !(bbox.width < 150 && bbox.height > 200) {
            return .right
        }
        guard left >= 100, abs(left - right) <= 45,
              !(bbox.height > bbox.width * 1.2 && bbox.width < 220) else { return .body }
        if !multiline, let first = text.first, "“‘「『\"'".contains(first) { return .body }
        return .center
    }

    var isVerse: Bool {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard (2...24).contains(lines.count) else { return false }

        var totalLength = 0
        var quotedOrLabeled = 0
        var hasPunctuation = false
        for line in lines {
            let length = line.count
            guard (3...32).contains(length),
                  !line.contains(/(?i)(?:ISBN|CIP|出版社|印刷|版次|印次|定价|版权|目录|译注|译著|^[IVXⅠⅡⅢⅣ]+\.|^[①-⑳]|^(?:第[零〇一二三四五六七八九十百千万0-9]+[卷部篇回章节]|[一二三四五六七八九十]+、))/)
            else { return false }
            totalLength += length
            if line.contains(/^[“「『]|[:：]/) { quotedOrLabeled += 1 }
            if line.contains(/[，。！？；、,.;!?]/) { hasPunctuation = true }
        }
        return quotedOrLabeled * 2 <= lines.count && totalLength <= 24 * lines.count
            && (lines.count < 6 || hasPunctuation)
    }

    var isMultiline: Bool {
        (bbox?.height ?? 0) >= 55 || text.contains("\n") || text.count >= 55
    }

    var isBody: Bool {
        guard case .paragraph = kind else { return false }
        return !isVerse
    }

    static func isHeading(_ text: String) -> Bool {
        isMajorHeading(text) || text.contains(/^(?:第[零〇一二三四五六七八九十百千万0-9]+节|序)/)
    }

    static func isMajorHeading(_ text: String) -> Bool {
        text.contains(/(?i)^(?:(?:Chapter|Part)\s+(?:\d+|[IVXLCDM]+(?![a-z]))|第[零〇一二三四五六七八九十百千万0-9]+[卷部篇章回]|序言|自序|前言|引言|导读|凡例|后记|跋|附录|尾声|楔子|结语|献辞|献给|(?:(?:版本|出版|校勘|注释|译注|校注)(?:与|和)?){1,2}说明)/)
    }
}

nonisolated enum MinerUResultMerger {
    private typealias Object = [String: Any]

    static func merge(_ archives: [MinerUChunkArchive], sectionStarts: Set<Int> = []) throws -> PdfMergedDocument {
        var pages: [PdfParsedPage] = []
        var images: [PdfImageAsset] = []
        var imagePaths: [Data: String] = [:]
        var indices: Set<Int> = []
        for result in archives.sorted(by: { $0.chunk.startPage < $1.chunk.startPage }) {
            try Task.checkCancellation()
            let chunk = result.chunk
            guard indices.insert(chunk.index).inserted, chunk.startPage >= 0, chunk.pageCount > 0,
                  chunk.startPage > (pages.last?.index ?? -1) else { throw MinerUError.invalidChunks }
            let archive = try Archive(data: result.zipData, accessMode: .read)
            let files = archive.filter { $0.type == .file }
            let v2 = files.first { $0.path.hasSuffix("_content_list_v2.json") }
            guard let entry = v2 ?? files.first(where: { $0.path.hasSuffix("_content_list.json") }) else {
                throw MinerUError.invalidArchive
            }
            func extract(_ file: Entry) throws -> Data {
                var data = Data()
                let checksum = try archive.extract(file) { data.append($0) }
                guard checksum == file.checksum else { throw MinerUError.invalidArchive }
                return data
            }

            var paths: [String: String] = [:]
            for file in files {
                guard let range = file.path.range(of: #"(?:^|/)images/"#, options: .regularExpression) else { continue }
                let original = "images/" + file.path[range.upperBound...]
                let ext = (original as NSString).pathExtension.lowercased()
                guard paths[original] == nil, ext.allSatisfy({ $0.isLetter || $0.isNumber }),
                      let type = UTType(filenameExtension: ext, conformingTo: .image),
                      let mime = type.preferredMIMEType else { continue }
                let bytes = try extract(file)
                guard !bytes.isEmpty else { continue }
                if let existing = imagePaths[bytes] {
                    paths[original] = existing
                    continue
                }
                let path = "images/img_c\(chunk.index)_\(paths.count).\(ext)"
                imagePaths[bytes] = path
                paths[original] = path
                images.append(PdfImageAsset(path: path, mediaType: mime, data: bytes))
            }

            let json = try JSONSerialization.jsonObject(with: extract(entry))
            let local: [[Object]]
            if v2 != nil {
                guard let nested = json as? [[Object]], nested.count == chunk.pageCount else {
                    throw MinerUError.invalidArchive
                }
                local = nested
            } else {
                guard let flat = json as? [Object] else { throw MinerUError.invalidArchive }
                var grouped = Array(repeating: [Object](), count: chunk.pageCount)
                for block in flat {
                    guard let page = block["page_idx"] as? Int, grouped.indices.contains(page) else {
                        throw MinerUError.invalidArchive
                    }
                    grouped[page].append(block)
                }
                local = grouped
            }
            for (index, items) in local.enumerated() {
                pages.append(PdfParsedPage(index: chunk.startPage + index,
                                           blocks: items.compactMap { decode($0, paths: paths) }))
            }
        }

        return finalize(pages, images: images, sectionStarts: sectionStarts)
    }

    static func finalize(_ pages: [PdfParsedPage], images: [PdfImageAsset], sectionStarts: Set<Int> = []) -> PdfMergedDocument {
        var pages = pages
        filterHeaders(&pages)
        var samples = [[PdfBBox](), [PdfBBox]()]
        for page in pages {
            for block in page.blocks where block.isBody && block.isMultiline {
                if let box = block.bbox { samples[page.index % 2].append(box) }
            }
        }
        let overall = PdfBodyMargins(samples[0] + samples[1])
        let margins = samples.map { $0.count >= 3 ? PdfBodyMargins($0) : overall }
        for i in pages.indices { pages[i].margins = margins[pages[i].index % 2] }
        stitch(&pages, sectionStarts: sectionStarts)
        return PdfMergedDocument(pages: pages, images: images)
    }

    private static func runs(_ value: Any?) -> [PdfInlineRun] {
        if let text = value as? String { return [.text(text)] }
        if let lines = value as? [String] { return lines.isEmpty ? [] : [.text(lines.joined(separator: "\n"))] }
        guard let items = value as? [Object] else { return [] }
        return items.compactMap { item in
            guard let text = item["content"] as? String else { return nil }
            switch item["type"] as? String {
            case "equation_inline":
                let formula = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard formula.hasPrefix("^") else { return .equation(text) }
                var marker = formula.dropFirst()
                if let braced = marker.wholeMatch(of: /\{\s*(.+?)\s*\}/) {
                    marker = braced.1
                    if let wrapped = marker.wholeMatch(of: /\\(?:mathrm|text)\s*\{\s*(.+?)\s*\}/) {
                        marker = wrapped.1
                    }
                }
                if marker.wholeMatch(of: /\[\d+\]|\d+|[①-⑳㉑-㉟㊱-㊿]/) != nil {
                    return .noteMarker(number: String(marker))
                }
                return .equation(text)
            case "code_inline": return .code(text)
            default: return .text(text)
            }
        }
    }

    private static func decode(_ raw: Object, paths: [String: String]) -> PdfBlock? {
        guard let type = raw["type"] as? String else { return nil }
        let content = raw["content"] as? Object ?? raw
        let bbox = PdfBBox(raw["bbox"] as? [Double])
        let level = content["level"] as? Int ?? raw["text_level"] as? Int ?? 0
        let kind: PdfBlock.Kind
        var inline = runs(content["\(type)_content"] ?? content["text"])
        switch type {
        case "title": kind = .title(level: level)
        case "text", "paragraph": kind = level > 0 ? .title(level: level) : .paragraph
        case "page_header", "header": kind = .header
        case "page_footnote", "footnote": kind = .footnote
        case "aside_text": kind = .aside
        case "code":
            kind = .code
            inline = runs(content["code_body"] ?? content["code_content"] ?? content["text"])
        case "equation_interline", "equation":
            kind = .equation
            inline = runs(content["math_content"] ?? content["text"])
        case "image":
            let source = content["image_source"] as? Object
            guard let src = (source?["path"] ?? raw["img_path"]) as? String,
                  let path = paths[src.hasPrefix("./") ? String(src.dropFirst(2)) : src],
                  bbox.map({ $0.width > 0 && $0.height > 0 }) ?? true else { return nil }
            return PdfBlock(kind: .image(path: path, footnote: runs(content["image_footnote"])),
                            runs: runs(content["image_caption"]), bbox: bbox)
        case "table":
            guard let html = (content["html"] ?? content["table_body"]) as? String else { return nil }
            return PdfBlock(kind: .table(html: html, footnote: runs(content["table_footnote"]), paths: paths),
                            runs: runs(content["table_caption"]), bbox: bbox)
        case "list":
            guard let items = content["list_items"] as? [Any] else { return nil }
            let rows = items.map { runs(($0 as? Object)?["item_content"] ?? $0) }
                .filter { !$0.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !rows.isEmpty else { return nil }
            return PdfBlock(kind: .list(rows), runs: [], bbox: bbox)
        default: return nil
        }
        let block = PdfBlock(kind: kind, runs: inline, bbox: bbox)
        return block.text.isEmpty ? nil : block
    }

    private static func filterHeaders(_ pages: inout [PdfParsedPage]) {
        var counts: [String: Int] = [:]
        for page in pages {
            let headers = page.blocks.compactMap { block -> String? in
                if case .header = block.kind { return block.text }
                return nil
            }
            for title in Set(headers) { counts[title, default: 0] += 1 }
        }
        for i in pages.indices {
            let isCover = pages[i].index == 0
            var promoted: [(Double, PdfBlock)] = []
            var blocks = pages[i].blocks.compactMap { block -> PdfBlock? in
                guard case .header = block.kind else { return block }
                let title = block.text
                let compact = title.filter { !$0.isWhitespace }
                guard !isCover, counts[title] == 1,
                      !compact.contains(/(?i)(?:著|译|编|校订|作者|出版社|出版集团|出品|印务|版权|©|copyright|isbn|www\.|http|本书荣获)/),
                      !title.contains(/(?im)^\s*(?:by|(?:written|edited|translated|published)\s+by|author|publisher)\b/)
                else { return nil }
                let concise = (block.bbox?.y0 ?? 0) >= 150 && title.count <= 40
                    && !title.contains(where: \.isNewline) && !compact.allSatisfy(\.isNumber)
                guard concise || PdfBlock.isHeading(title) else { return nil }
                let heading = PdfBlock(kind: .title(level: 0), runs: block.runs, bbox: block.bbox)
                guard let top = block.bbox?.y0 else { return heading }
                promoted.append((top, heading))
                return nil
            }
            for (top, heading) in promoted.reversed() {
                let index = blocks.firstIndex { ($0.bbox?.y0 ?? -.infinity) >= top } ?? blocks.endIndex
                blocks.insert(heading, at: index)
            }
            pages[i].blocks = blocks
        }
    }

    private static func stitch(_ pages: inout [PdfParsedPage], sectionStarts: Set<Int>) {
        typealias Tail = (page: Int, block: Int, fragment: PdfBlock)
        var tail: Tail?
        for i in pages.indices {
            let index = pages[i].index
            var carried: Tail?
            if let tail, pages[i - 1].index + 1 == index, !sectionStarts.contains(index),
               let first = pages[i].blocks.first, first.isBody {
                let last = tail.fragment
                if canJoin(last, first, from: pages[i - 1].margins, to: pages[i].margins),
                   !pages[i - 1].printedContents.starts, !pages[i].printedContents.starts {
                    var extra: [PdfInlineRun] = [.pageBoundary(index)]
                    if last.text.last?.isASCII == true, last.text.last?.isLetter == true,
                       first.text.first?.isASCII == true, first.text.first?.isLetter == true {
                        extra.append(.text(" "))
                    }
                    extra.append(contentsOf: first.runs)
                    pages[tail.page].blocks[tail.block].runs += extra
                    pages[i].blocks.removeFirst()
                    carried = (tail.page, tail.block, first)
                }
            }
            if let j = pages[i].blocks.lastIndex(where: { block in
                if case .footnote = block.kind { return false }
                return true
            }) {
                let block = pages[i].blocks[j]
                tail = block.isBody ? (i, j, block) : nil
            } else {
                tail = carried
            }
        }
    }

    private static func canJoin(_ last: PdfBlock, _ first: PdfBlock, from: PdfBodyMargins, to: PdfBodyMargins) -> Bool {
        if case .noteMarker = first.runs.first { return false }
        let end = last.runs.reversed().lazy.compactMap { run -> Character? in
            if case .noteMarker = run { return nil }
            return run.text.last { !$0.isWhitespace }
        }.first
        let start = first.text
        guard let end, !"。！？…：”』」.!?:）)".contains(end),
              !start.contains(/^(?:\[\d+\]|\d+[.、]|[①-⑳㉑-㉟㊱-㊿])/),
              !PdfBlock.isHeading(start)
        else { return false }
        if let box = last.bbox {
            let indent = box.x0 - from.left
            if box.height < 45 && !last.text.contains(where: \.isNewline) {
                let gap = from.right - box.x1
                if gap > 140 || indent > 110 || (indent >= 55 && gap > 90) { return false }
            } else if indent >= 55 {
                return false
            }
        }
        if let box = first.bbox, box.x0 >= to.left + 35 { return false }
        return true
    }
}
