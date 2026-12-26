import Foundation
import ImageIO
import Kanna
import UniformTypeIdentifiers

nonisolated struct PdfBuiltBook {
    let title: String
    let author: String
    let cover: Data?
    let images: [PdfImageAsset]
    let chapters: [PdfChapter]
    let toc: [PdfTocNode]
}

nonisolated struct PdfChapter {
    let title: String
    let body: String
}

nonisolated struct PdfTocNode {
    let title: String
    let chapterIndex: Int
    let fragment: String?
    let children: [PdfTocNode]

    var href: String {
        "chapter_\(chapterIndex).xhtml" + (fragment.map { "#\($0)" } ?? "")
    }
}

nonisolated extension PdfDocumentInfo {
    fileprivate struct Section {
        let title: String
        let page: Int
        let depth: Int

        var key: String { title.filter { !$0.isWhitespace }.lowercased() }
        var isCover: Bool { ["封面", "cover"].contains(key) }
        var isBack: Bool { ["封底", "backcover"].contains(key) }
        var isContents: Bool { Self.contentsTitle(key) }
        var isMetadata: Bool { Self.metadataTitle(key) }
        var isTrivial: Bool { key.allSatisfy { $0.isPunctuation || $0.isSymbol } }

        static func contentsTitle(_ key: String) -> Bool {
            key.wholeMatch(of: /(?:总|全书|分卷|简明|详细)?目录|(?:tableof)?contents/) != nil
        }

        static func metadataTitle(_ key: String) -> Bool {
            ["扉页", "书名页", "版权", "版权页", "版权信息"].contains(key)
        }
    }

    fileprivate var sections: [Section] {
        func flatten(_ nodes: [PdfOutlineNode], depth: Int, minimum: Int) -> [Section] {
            var result: [Section] = []
            var floor = minimum
            for node in nodes {
                let start = node.pageIndex ?? floor
                guard start >= floor, start < pageCount else { continue }
                let section = Section(title: node.title, page: start, depth: depth)
                let children = flatten(node.children, depth: section.isTrivial ? depth : depth + 1, minimum: start)
                let destination = section.isTrivial ? nil : node.pageIndex
                guard let page = destination ?? children.first?.page else { continue }
                while let last = result.last, last.page > page { result.removeLast() }
                if section.isTrivial {
                    result += children
                    floor = children.last(where: { $0.depth == depth })?.page ?? page
                    continue
                }
                floor = page
                result.append(Section(title: node.title, page: page, depth: depth))
                if !section.isMetadata { result += children }
            }
            return result
        }
        return flatten(outlines, depth: 0, minimum: 0)
    }

    var sectionStarts: Set<Int> { Set(sections.map(\.page)) }
}

nonisolated enum PdfBookBuilder {
    fileprivate struct Located {
        let page: Int
        let margins: PdfBodyMargins
        var block: PdfBlock
    }

    fileprivate struct Division {
        let title: String
        let level: Int
        var page: Int
        var heading: [PdfInlineRun] = []
        var body: [Located] = []
        var isMetadata = false

        var hasPublicationData: Bool {
            let text = titleKey(([title] + body.map { item in
                if case .list(let rows) = item.block.kind { return rows.flatMap { $0 }.map(\.text).joined() }
                return item.block.text
            }).joined())
            return text.contains("图书在版编目") || text.contains("cip数据")
                || text.contains("版权所有") || text.contains("版权声明")
                || ((text.contains("©") || text.contains("copyright")) && text.contains(/(?:©|copyright)\d{4}/))
                || (text.contains("isbn") && text.contains("出版社"))
        }

        var isTitlePage: Bool {
            body.count <= 4 && body.allSatisfy { item in
                let block = item.block
                switch block.kind {
                case .title, .paragraph, .image:
                    let text = block.text
                    return text.count < 55 && !isAnnotationHeader(block)
                        && !text.contains(/[。！？!?①-⑳㉑-㉟㊱-㊿]|\[\d+\]|〔\d+〕/)
                        && !block.runs.contains {
                            if case .noteMarker = $0 { return true }
                            return false
                        }
                default: return false
                }
            }
        }

        mutating func consumeTitle(_ block: PdfBlock, page: Int) -> Bool {
            guard body.allSatisfy({ $0.block.text.isEmpty }) else { return false }
            let normalized = headingKey(block)
            guard !normalized.isEmpty,
                  normalized == headingKey(title) || normalized == headingKey(heading) else { return false }
            if heading.isEmpty {
                heading = headingRuns(block)
                self.page = page
            }
            return true
        }
    }

    static func build(info: PdfDocumentInfo, merged: PdfMergedDocument, fallbackTitle: String) throws -> PdfBuiltBook {
        let sections = info.sections
        let first = merged.pages.first { $0.index == 0 }
        let fullImage = first?.blocks.compactMap { block -> String? in
            guard case .image(let path, _) = block.kind, block.bbox?.fullBleed == true else { return nil }
            return path
        }.first
        let (title, author) = metadata(info, pages: merged.pages, fallback: fallbackTitle)
        let byPage = Dictionary(grouping: sections, by: \.page)
        let firstLabels = byPage[0] ?? []
        let cover: Data?
        if let first, hasProse(first), !firstLabels.contains(where: \.isCover), fullImage == nil {
            cover = nil
        } else {
            cover = info.coverImageData ?? fullImage.flatMap { path in
                merged.images.first { $0.path == path }.flatMap(jpeg)
            }
        }
        let coverPage = info.pageCount > 1 && !firstLabels.contains(where: \.isMetadata)
            && (firstLabels.contains(where: \.isCover) || fullImage != nil
                || (info.coverImageData != nil && first.map { !hasProse($0) } == true)
                || first.map { looksLikeCover($0, title: title) } == true)
        var knownTitles = Set<String>()
        func collectTitles(_ nodes: [PdfOutlineNode]) {
            for node in nodes {
                knownTitles.insert(titleKey(node.title))
                collectTitles(node.children)
            }
        }
        collectTitles(info.outlines)
        var pages: [PdfParsedPage] = []
        var inContents = false
        for page in merged.pages {
            let labels = byPage[page.index] ?? []
            if page.index == 0 && coverPage { continue }
            if labels.contains(where: \.isBack) && !hasProse(page) { continue }
            let contents = page.printedContents(knownTitles: knownTitles)
            if labels.contains(where: \.isContents) || contents.starts || (inContents && labels.isEmpty && contents.continues) {
                inContents = true
                continue
            }
            if page.blocks.isEmpty { continue }
            inContents = false
            pages.append(page)
        }

        var outlines = sections.filter { !$0.isCover && !$0.isBack && !$0.isContents }
        if coverPage, outlines.first?.page == 0, outlines.first?.depth == 0, outlines.count > 1,
           outlines.dropFirst().allSatisfy({ $0.depth > 0 }) {
            outlines.removeFirst()
            outlines = outlines.map { .init(title: $0.title, page: $0.page, depth: $0.depth - 1) }
        }
        let divisions = divide(pages, outlines: outlines, title: title)
        guard !divisions.isEmpty else { throw LibraryError.emptyContent }
        var indices: [Int] = []
        var chapters: [Division] = []
        for (i, section) in divisions.enumerated() {
            indices.append(chapters.count)
            if !section.body.isEmpty || i == divisions.count - 1 { chapters.append(section) }
        }

        var cursor = 0
        func tree(below level: Int) -> [PdfTocNode] {
            var nodes: [PdfTocNode] = []
            while cursor < divisions.count && divisions[cursor].level > level {
                let section = divisions[cursor]
                let index = indices[cursor]
                cursor += 1
                nodes.append(PdfTocNode(title: section.title, chapterIndex: index, fragment: nil,
                                        children: tree(below: section.level)))
            }
            return nodes
        }
        let toc = tree(below: -1)
        var renderer = Renderer()
        let rendered = try renderer.render(chapters)
        return PdfBuiltBook(title: title, author: author, cover: cover, images: merged.images,
                            chapters: rendered, toc: toc)
    }

    private static func jpeg(_ image: PdfImageAsset) -> Data? {
        if image.mediaType == "image/jpeg" { return image.data }
        let bytes = NSMutableData()
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImageFromSource(writer, source, 0, nil)
        return CGImageDestinationFinalize(writer) ? bytes as Data : nil
    }

    private static func key(_ title: String) -> String {
        title.filter { !$0.isWhitespace }.lowercased()
    }

    private static func titleKey(_ title: String) -> String {
        title.filter { !$0.isWhitespace && !$0.isPunctuation }.lowercased()
    }

    private static func primaryCredit(_ line: String) -> String {
        line.replacing(/著.{1,45}(?:校订|审校|整理|修订|译|注)$/, with: "著")
    }

    private static func isCredit(_ line: String) -> Bool {
        primaryCredit(line).contains(/(?i)^(?:作者|著者|译者|出版者|出版单位|by\s+)|(?:著|译|编|编写|出版社|出版集团|出品)$/)
    }

    private static func hasProse(_ page: PdfParsedPage) -> Bool {
        page.blocks.contains { block in
            if case .paragraph = block.kind { return block.text.count >= 55 }
            return false
        }
    }

    private static func looksLikeCover(_ page: PdfParsedPage, title: String) -> Bool {
        guard !hasProse(page) else { return false }
        let lines = page.blocks.flatMap { $0.text.split(whereSeparator: \.isNewline).map(String.init) }
        guard lines.allSatisfy({ $0.count <= 54 }) else { return false }
        if page.blocks.count <= 4, page.blocks.contains(where: { block in
            if case .image = block.kind { return true }
            return false
        }) { return true }
        func simplified(_ value: String) -> String {
            let compact = titleKey(value)
            return compact.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? compact
        }
        let expected = simplified(title)
        let hasTitle = !expected.isEmpty && lines.contains { simplified($0) == expected }
        let credits = lines.filter(isCredit)
        let centered = page.blocks.contains { $0.alignment(in: page.margins) == .center }
        return (hasTitle && (!credits.isEmpty || lines.count == 1 || centered))
            || (credits.count >= 2 && lines.count > credits.count)
    }

    private static func metadata(_ info: PdfDocumentInfo, pages: [PdfParsedPage], fallback: String) -> (String, String) {
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let text = value.replacing(/(?i)\.pdf$/, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !["", "untitled", "unknown", "无标题", "匿名", "administrator", "user"].contains(key(text)),
                  !text.contains(/(?i)^(?:Microsoft Word|扫描全能王|CamScanner)/) else { return nil }
            return text
        }
        func promotional(_ text: String) -> Bool {
            text.count > 45 && (text.contains(/[！!]/) || text.matches(of: /[（(][^（）()]+[）)]/).count >= 2)
        }
        let front = pages.prefix(3)
        var writer: String?
        var translator: String?
        for page in front {
            var previous: String?
            for line in page.blocks.flatMap({ $0.text.components(separatedBy: .newlines) }) {
                guard let line = clean(line) else { continue }
                defer { previous = line }
                let credit = line.replacing(/(?i)^(?:作者|著者|译者|by\s+)\s*[:：]?\s*/, with: "")
                let primary = primaryCredit(credit)
                let name: String?
                if let match = primary.wholeMatch(of: /(.{0,45}?)\s*(?:编著|编写|著|译)/) {
                    name = match.1.isEmpty ? previous : String(match.1)
                } else {
                    name = credit != line ? credit : nil
                }
                guard let name, let author = clean(name.replacing(/^[（(][^()（）]{1,8}[）)]\s*/, with: "")),
                      author.count <= 45 else { continue }
                if primary.hasSuffix("译") || line.hasPrefix("译者") {
                    translator = translator ?? author
                } else {
                    writer = writer ?? author
                }
            }
        }
        let author = clean(info.author) ?? writer ?? translator
        let coverTitle = front.lazy.filter { !hasProse($0) }.compactMap { page in
            page.blocks.lazy.compactMap { block -> String? in
                guard let text = clean(block.text) else { return nil }
                let label = key(text)
                guard !PdfBlock.isHeading(text), text.count <= 50, !promotional(text),
                      !PdfDocumentInfo.Section.contentsTitle(label), !PdfDocumentInfo.Section.metadataTitle(label),
                      !["封面", "cover"].contains(label), !isCredit(text), label != author.map(key) else { return nil }
                if case .title = block.kind { return text }
                guard block.alignment(in: page.margins) == .center, (block.bbox?.height ?? 0) >= 40 else { return nil }
                return text
            }.first
        }.first
        let supplied = clean(info.title)
        let alternative = coverTitle ?? clean(fallback)
        let title = [supplied, alternative].compactMap { $0 }.first { !promotional($0) }
            ?? supplied ?? alternative ?? "未命名"
        return (title, author ?? "")
    }

    private static func headingKey(_ text: String) -> String {
        let compact = key(text).replacing(/[•・]/, with: "·")
            .replacing(/^(chapter|part)0+(?=\d)/) { $0.1 }
        let stem = compact.replacing(/(?:[①-⑳㉑-㉟㊱-㊿]|\[\d+\]|〔\d+〕|[（(][^（）()]*[）)])+$/, with: "")
        return stem.isEmpty ? compact : stem
    }

    private static func headingKey(_ block: PdfBlock) -> String {
        headingKey(block.runs)
    }

    private static func headingKey(_ runs: [PdfInlineRun]) -> String {
        headingKey(runs.compactMap { run in
            if case .noteMarker = run { return nil }
            return run.text
        }.joined())
    }

    private static func headingRuns(_ block: PdfBlock) -> [PdfInlineRun] {
        if block.runs.count == 1, case .text = block.runs.first { return [.text(block.text)] }
        return block.runs
    }

    private static func matches(_ heading: String, outline: String) -> Bool {
        guard !heading.isEmpty, !outline.isEmpty else { return false }
        if heading == outline { return true }
        func extends(_ text: String, _ prefix: String) -> Bool {
            guard text.hasPrefix(prefix) else { return false }
            return prefix.last?.isNumber != true || text.dropFirst(prefix.count).first?.isNumber != true
        }
        if extends(heading, outline) { return true }
        guard heading.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        let chapter = /^(?:(?:chapter|part)\d+|第[零〇一二三四五六七八九十百千万0-9]+[卷部篇章回])/
        if let label = heading.prefixMatch(of: chapter), outline.prefixMatch(of: chapter)?.0 == label.0 { return true }
        return extends(outline, heading) || (heading.count >= 2 && outline.hasSuffix(heading))
    }

    private static func headingMatches(_ page: PdfParsedPage, outlines: [PdfDocumentInfo.Section]) -> [Int: Int] {
        guard !outlines.isEmpty else { return [:] }
        let keys = outlines.map { headingKey($0.title) }
        let candidates = page.blocks.indices.compactMap { index -> (index: Int, key: String, title: Bool)? in
            let block = page.blocks[index]
            switch block.kind {
            case .title: return (index, headingKey(block), true)
            case .paragraph where block.text.count <= 120: return (index, headingKey(block), false)
            default: return nil
            }
        }
        var result: [Int: Int] = [:]
        var position = 0
        var i = 0
        while i < outlines.count {
            let available = candidates[position...]
            guard let match = available.firstIndex(where: { $0.title && $0.key == keys[i] })
                    ?? available.firstIndex(where: { $0.title && matches($0.key, outline: keys[i]) }) else {
                if let paragraph = available.firstIndex(where: { !$0.title && $0.key == keys[i] }),
                   i > 0 || candidates[paragraph].index == 0 {
                    result[i] = candidates[paragraph].index
                    position = paragraph + 1
                }
                i += 1
                continue
            }
            let candidate = candidates[match]
            var combined = keys[i]
            var last = i
            while last + 1 < keys.count, outlines[last + 1].page == outlines[i].page,
                  combined != candidate.key, candidate.key.hasPrefix(combined) {
                last += 1
                combined += keys[last]
            }
            if combined != candidate.key { last = i }
            for index in i...last { result[index] = candidate.index }
            position = match + 1
            i = last + 1
        }
        return result
    }

    private static func isAnnotationHeader(_ block: PdfBlock) -> Bool {
        switch block.kind {
        case .title, .paragraph:
            let text = block.text
            return text.count <= 16 && key(text).wholeMatch(of: /[\[【〔]?(?:注释|译注|校注|注解|注)[\]】〕]?/) != nil
        default: return false
        }
    }

    private static func reconciled(_ outlines: [PdfDocumentInfo.Section], pages: [PdfParsedPage]) -> [PdfDocumentInfo.Section] {
        guard !outlines.isEmpty else { return [] }
        let indexed = Dictionary(uniqueKeysWithValues: pages.map { ($0.index, $0) })
        let claimed = Dictionary(grouping: outlines, by: \.page)
        return outlines.map { outline in
            let p = outline.page
            guard let previous = indexed[p - 1], let page = indexed[p], let next = indexed[p + 1],
                  page.blocks.first?.isBody == true,
                  previous.blocks.last(where: {
                      if case .footnote = $0.kind { return false }
                      return true
                  })?.isBody == true,
                  hasProse(page) || hasProse(previous) else { return outline }
            let target = headingKey(outline.title)
            func hasTitle(_ page: PdfParsedPage) -> Bool {
                page.blocks.contains { block in
                    guard case .title = block.kind else { return false }
                    return headingKey(block) == target
                }
            }
            guard !hasTitle(page), hasTitle(next),
                  claimed[p + 1]?.contains(where: { headingKey($0.title) == target }) != true else { return outline }
            return PdfDocumentInfo.Section(title: outline.title, page: p + 1, depth: outline.depth)
        }.sorted { $0.page < $1.page }
    }

    private static func divide(_ pages: [PdfParsedPage], outlines: [PdfDocumentInfo.Section], title: String) -> [Division] {
        let outlines = reconciled(outlines, pages: pages)
        var divisions: [Division] = []
        var pending = outlines[...]
        var currentOutline: PdfDocumentInfo.Section?
        let byPage = Dictionary(grouping: outlines, by: \.page)
        let heights = pages.flatMap(\.blocks).compactMap { block -> Double? in
            if case .title = block.kind { return block.bbox?.height }
            return nil
        }.sorted()
        let typical = heights.isEmpty ? 0 : heights[heights.count / 2]
        func rank(_ text: String, _ level: Int, _ height: Double) -> Int {
            if text.contains(/(?i)^(?:Part\s+|第[零〇一二三四五六七八九十百千万0-9]+[部篇卷])/) { return 1 }
            if text.contains(/(?i)^(?:Chapter\s+|第[零〇一二三四五六七八九十百千万0-9]+[章回]|献给|献辞|题献)/) { return 2 }
            if text.contains(/^第[零〇一二三四五六七八九十百千万0-9]+节/) { return 3 }
            if level > 0 { return min(8, level) }
            if typical > 0 && height > typical * 1.25 { return 1 }
            if typical > 0 && height > 0 && height < typical * 0.75 { return 3 }
            return 2
        }
        for page in pages {
            let labels = Array(pending.prefix { $0.page <= page.index })
            pending.removeFirst(labels.count)
            let matched = headingMatches(page, outlines: labels)
            let consumed = Set(matched.values)
            var starts: [Int: [Int]] = [:]
            var position = 0
            for i in labels.indices {
                if i > 0, let match = matched[i], match != matched[i - 1] { position = match }
                starts[position, default: []].append(i)
            }
            for (offset, original) in page.blocks.enumerated() {
                var block = original
                for i in starts[offset] ?? [] {
                    let outline = labels[i]
                    currentOutline = outline
                    let runs = matched[i].map { headingRuns(page.blocks[$0]) } ?? []
                    divisions.append(Division(title: outline.title, level: outline.depth * 10, page: page.index, heading: runs))
                }
                if consumed.contains(offset) { continue }
                if case .title(let level) = block.kind {
                    if let last = divisions.indices.last, divisions[last].consumeTitle(block, page: page.index) { continue }
                    if currentOutline?.isMetadata == true {
                        block.kind = .paragraph
                    } else {
                        let heading = block.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        let normalized = headingKey(block)
                        let height = block.bbox?.height ?? 0
                        let rubric = normalized.contains(/^(?:【[^】]{1,16}】|\[[^\]]{1,16}\])$/)
                            || (!divisions.isEmpty && isAnnotationHeader(block))
                        let small = height > 0 && height < typical * 0.85
                        let priority = rubric ? 3 : rank(heading, level, height)
                        let missing = PdfBlock.isMajorHeading(heading) && !(page.index - 1...page.index + 1).contains { index in
                            byPage[index]?.contains { matches(normalized, outline: headingKey($0.title)) } == true
                        }
                        if outlines.isEmpty ? priority <= 2 : missing {
                            let depth = (currentOutline?.depth ?? 0) * 10 + priority
                            divisions.append(Division(title: heading, level: depth, page: page.index, heading: headingRuns(block)))
                            continue
                        }
                        block.kind = .title(level: rubric || small ? 3 : 2)
                    }
                }
                if divisions.isEmpty {
                    divisions.append(Division(title: title, level: 0, page: page.index))
                }
                let index = divisions.count - 1
                if case .paragraph = block.kind, divisions[index].consumeTitle(block, page: page.index) { continue }
                divisions[index].body.append(Located(page: page.index, margins: page.margins, block: block))
            }
        }
        var frontMatter = true
        for i in divisions.indices {
            let section = divisions[i]
            divisions[i].isMetadata = PdfDocumentInfo.Section.metadataTitle(key(section.title))
                || section.hasPublicationData || (frontMatter && section.isTitlePage)
            if !divisions[i].isMetadata && section.body.contains(where: { $0.block.isBody }) {
                frontMatter = false
            }
        }
        return divisions
    }
}

private nonisolated extension PdfBookBuilder {
    struct Note {
        let id: String
        let number: String
        let endnote: Bool
        var chapter: Int
        var runs: [PdfInlineRun]
        var backlinks: [String] = []
    }

    struct Renderer {
        private struct Body {
            var blocks: [Located] = []
            var endnotes: [Int: [Int]] = [:]
            var localGroups: [(header: Int, notes: [String: Int])] = []

            mutating func appendEndnote(_ index: Int) {
                endnotes[blocks.count, default: []].append(index)
            }
        }

        var notes: [Note] = []
        var footnotes: [Int: [String: Int]] = [:]
        var endnotes: [String: Int] = [:]
        var chapter = 0
        private var isMetadata = false
        private var localNotes: [String: Int] = [:]

        mutating func render(_ chapters: [Division]) throws -> [PdfChapter] {
            var bodies: [Body] = []
            for (i, section) in chapters.enumerated() {
                chapter = i
                bodies.append(collectNotes(section))
            }
            var html: [[String]] = []
            for (i, section) in chapters.enumerated() {
                try Task.checkCancellation()
                chapter = i
                isMetadata = section.isMetadata
                var groups = bodies[i].localGroups[...]
                localNotes = groups.first?.notes ?? [:]
                let title = section.heading.isEmpty ? escapeXML(section.title) : inline(section.heading, page: section.page)
                let heading = "<h1>\(title)</h1>" + (isMetadata ? #"<div class="pdf-meta">"# : "")
                html.append([heading] + bodies[i].blocks.enumerated().map { offset, item in
                    if groups.first?.header == offset {
                        groups.removeFirst()
                        localNotes = groups.first?.notes ?? [:]
                    }
                    return renderBlock(item)
                })
            }
            let grouped = Dictionary(grouping: notes.filter { !$0.endnote }, by: \.chapter)
            return chapters.enumerated().map { i, section in
                for (offset, indices) in bodies[i].endnotes {
                    html[i][offset] += noteSection(indices.map { notes[$0] }, type: "endnote")
                }
                let foot = noteSection(grouped[i] ?? [], type: "footnote")
                let body = html[i].joined(separator: "\n") + (section.isMetadata ? "</div>" : "")
                return PdfChapter(title: section.title, body: body + foot)
            }
        }

        private static func number(_ label: String) -> String {
            let digits = label.precomposedStringWithCompatibilityMapping.filter(\.isNumber)
            return Int(digits).map(String.init) ?? digits
        }

        private static func numbered(_ runs: [PdfInlineRun], footnote: Bool) -> (String, [PdfInlineRun])? {
            let content = runs.drop { $0.text.allSatisfy(\.isWhitespace) }
            guard let first = content.first else { return nil }
            var body = Array(content.dropFirst())
            if case .noteMarker(let label) = first { return (number(label), body) }
            guard case .text(let text) = first else { return nil }
            let label = text.prefixMatch(of: /^\s*(?:[\[〔【(（]\s*\d+\s*[\]〕】)）]|[①-⑳㉑-㉟㊱-㊿]|\d+[.．、)）:：])\s*/)
            let prefix = label?.0 ?? (footnote ? text.prefixMatch(of: /^\s*\d+\s*/)?.0 : nil)
            guard let prefix else { return nil }
            body.insert(.text(String(text.dropFirst(prefix.count))), at: 0)
            return (number(String(prefix)), body)
        }

        private static func noteGroups(_ runs: [PdfInlineRun], footnote: Bool) -> [[PdfInlineRun]] {
            var lines: [[PdfInlineRun]] = [[]]
            for run in runs {
                if case .text(let text) = run {
                    for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                        if i > 0 { lines.append([]) }
                        if !line.isEmpty { lines[lines.count - 1].append(.text(String(line))) }
                    }
                } else {
                    lines[lines.count - 1].append(run)
                }
            }
            var groups: [[PdfInlineRun]] = []
            for line in lines where !line.isEmpty {
                if groups.isEmpty || numbered(line, footnote: footnote) != nil {
                    groups.append(line)
                } else {
                    groups[groups.count - 1] += [.text("\n")] + line
                }
            }
            return groups
        }

        private mutating func collectNotes(_ section: Division) -> Body {
            if section.isMetadata {
                return Body(blocks: section.body.map { item in
                    var item = item
                    if case .footnote = item.block.kind { item.block.kind = .paragraph }
                    return item
                })
            }
            let notesTitle = /(?:注释|尾注|附注|译注|校注|endnotes|notes)(?:说明)?$/
            let notesChapter = PdfBookBuilder.headingKey(section.title).contains(notesTitle)
            var isNotes = notesChapter
            var isLocal = false
            var kept = Body()
            func collectEndnote(_ runs: [PdfInlineRun]) -> Int? {
                guard isNotes || isLocal, let (num, body) = Self.numbered(runs, footnote: false) else {
                    isLocal = false
                    return nil
                }
                let id: String
                if isLocal {
                    let header = kept.blocks.count - 1
                    if kept.localGroups.last?.header != header {
                        kept.localGroups.append((header, [:]))
                    }
                    let group = kept.localGroups.count - 1
                    guard kept.localGroups[group].notes[num] == nil else {
                        isLocal = false
                        return nil
                    }
                    kept.localGroups[group].notes[num] = notes.count
                    id = "sn-\(chapter)-\(group)-\(num)"
                } else {
                    guard endnotes[num] == nil else { return nil }
                    endnotes[num] = notes.count
                    id = "en-\(num)"
                }
                notes.append(Note(id: id, number: num, endnote: true, chapter: chapter, runs: body))
                return notes.count - 1
            }
            for item in section.body {
                let block = item.block
                let page = item.page
                if isAnnotationHeader(block) {
                    isNotes = false
                    isLocal = true
                    kept.blocks.append(item)
                    continue
                }
                switch block.kind {
                case .title:
                    isLocal = false
                    isNotes = notesChapter || PdfBookBuilder.headingKey(block).wholeMatch(of: notesTitle) != nil
                    kept.blocks.append(item)
                case .footnote:
                    isLocal = false
                    for group in Self.noteGroups(block.runs, footnote: true) {
                        let index = footnotes[page]?.count ?? 0
                        let (num, body) = Self.numbered(group, footnote: true) ?? (String(index + 1), group)
                        if let previous = footnotes[page]?[num] {
                            notes[previous].runs += [.text("\n")] + body
                        } else {
                            footnotes[page, default: [:]][num] = notes.count
                            notes.append(Note(id: "fn-\(page)-\(num)", number: num, endnote: false, chapter: chapter, runs: body))
                        }
                    }
                case .paragraph where isNotes || isLocal:
                    if isLocal && Self.numbered(block.runs, footnote: false) == nil {
                        isLocal = false
                        kept.blocks.append(item)
                        continue
                    }
                    for group in Self.noteGroups(block.runs, footnote: false) {
                        if let index = collectEndnote(group) {
                            kept.appendEndnote(index)
                        } else {
                            var paragraph = item
                            paragraph.block.runs = group
                            kept.blocks.append(paragraph)
                        }
                    }
                case .list(let rows) where isNotes || isLocal:
                    var remaining: [[PdfInlineRun]] = []
                    func flushList() {
                        guard !remaining.isEmpty else { return }
                        var list = item
                        list.block.kind = .list(remaining)
                        kept.blocks.append(list)
                        remaining.removeAll()
                    }
                    for row in rows {
                        if let index = collectEndnote(row) {
                            flushList()
                            kept.appendEndnote(index)
                        } else {
                            remaining.append(row)
                        }
                    }
                    flushList()
                default:
                    isLocal = false
                    kept.blocks.append(item)
                }
            }
            return kept
        }

        private func noteSection(_ items: [Note], type: String) -> String {
            guard !items.isEmpty else { return "" }
            let rows = items.map { note in
                var label = escapeXML(note.number)
                if let href = note.backlinks.first {
                    label = #"<a epub:type="backlink" role="doc-backlink" href="\#(href)">\#(label)</a>"#
                }
                let links = note.backlinks.dropFirst().map {
                    #"<a class="pdf-return" epub:type="backlink" role="doc-backlink" href="\#($0)" aria-label="返回引用"></a>"#
                }.joined()
                let text = note.runs.map { Self.format($0, breaks: true) }.joined()
                return #"<li id="\#(note.id)" epub:type="\#(type)" role="doc-\#(type)">\#(label). \#(text)\#(links)</li>"#
            }.joined()
            return #"<section epub:type="\#(type)s" role="doc-\#(type)s" class="pdf-notes"><ol>\#(rows)</ol></section>"#
        }

        private static let symbols = [
            "times": "×", "div": "÷", "pm": "±", "mp": "∓", "cdot": "·", "circ": "°", "%": "%",
            "sim": "~", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
            "approx": "≈", "infty": "∞", "ldots": "…", "cdots": "…",
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "zeta": "ζ",
            "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ",
            "nu": "ν", "xi": "ξ", "omicron": "ο", "pi": "π", "rho": "ρ", "sigma": "σ",
            "tau": "τ", "upsilon": "υ", "phi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
            "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
            "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω"
        ]

        private static func equation(_ source: String) -> String {
            var text = source.replacing(/\\([a-zA-Z]+|%)/) { match in
                symbols[String(match.1)] ?? String(match.0)
            }
            let wrapper = /\\(?:mathrm|text|mathbf|mathit)\s*\{((?:[^{}]|\{[^{}]*\})*)\}/
            while text.contains(wrapper) {
                text = text.replacing(wrapper) { $0.1 }
            }
            text = text.replacing(/\s*([×÷±∓°])\s*/) { $0.1 }
            var result = ""
            var start = text.startIndex
            for match in text.matches(of: /([\^_])\s*(?:\{([^{}]*)\}|([^\s{}]))/) {
                result += escapeXML(String(text[start..<match.range.lowerBound]))
                let tag = match.1 == "^" ? "sup" : "sub"
                let value = escapeXML(String(match.2 ?? match.3 ?? ""))
                result += "<\(tag)>\(value)</\(tag)>"
                start = match.range.upperBound
            }
            return result + escapeXML(String(text[start...]))
        }

        private static func format(_ run: PdfInlineRun, breaks: Bool) -> String {
            switch run {
            case .text(let value):
                let text = escapeXML(value)
                return breaks ? text.replacing(/\r\n?|\n/, with: "<br/>") : text
            case .equation(let value): return #"<span class="pdf-equation">\#(equation(value))</span>"#
            case .code(let value): return "<code>\(escapeXML(value))</code>"
            case .noteMarker(let value): return "<sup>\(escapeXML(value))</sup>"
            case .pageBoundary: return ""
            }
        }

        private func noteIndex(_ label: String, page: Int) -> Int? {
            let number = Self.number(label)
            if let local = localNotes[number] { return local }
            guard let index = footnotes[page]?[number] else { return endnotes[number] }
            if !notes[index].backlinks.isEmpty, let next = footnotes[page + 1]?[number],
               notes[next].backlinks.isEmpty {
                return next
            }
            return index
        }

        private mutating func reference(_ label: String, index: Int?) -> String {
            let text = Self.format(.noteMarker(number: label), breaks: false)
            guard let index else { return text }
            var note = notes[index]
            if !note.endnote && note.backlinks.isEmpty { note.chapter = chapter }
            let suffix = note.backlinks.isEmpty ? "" : "-\(note.backlinks.count + 1)"
            let id = "ref-\(note.id)\(suffix)"
            let href = (note.chapter == chapter ? "" : "chapter_\(note.chapter).xhtml") + "#\(note.id)"
            note.backlinks.append((note.chapter == chapter ? "" : "chapter_\(chapter).xhtml") + "#\(id)")
            notes[index] = note
            return #"<a id="\#(id)" class="pdf-noteref" epub:type="noteref" role="doc-noteref" href="\#(href)">\#(text)</a>"#
        }

        private static func catalogLines(_ runs: [PdfInlineRun]) -> Set<Int> {
            let lines = runs.map(\.text).joined().split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            return Set(lines.indices.filter { i in
                lines[i].contains(/(?i)(?:^|[^a-z])cip(?![a-z])|^\s*(?:[Ⅰ-Ⅻ]|[ivx]+)\s*[.．、]/)
            })
        }

        private mutating func inline(_ runs: [PdfInlineRun], page: Int, breaks: Bool = false) -> String {
            if isMetadata { return runs.map { Self.format($0, breaks: breaks) }.joined() }
            var source = page
            lazy var catalog = Self.catalogLines(runs)
            var line = 0
            var result = ""
            var plain = ""
            var afterMarker = false
            func flush(beforeMarker: Bool) {
                if afterMarker {
                    plain = plain.replacing(/^ +(?=[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\u{3000}-\u{303F}！-～“”‘’…—])/, with: "")
                }
                if beforeMarker {
                    plain = plain.replacing(/([\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\u{3000}-\u{303F}！-～“”‘’…—]) +$/) { $0.1 }
                }
                result += Self.format(.text(plain), breaks: breaks)
                plain = ""
                afterMarker = beforeMarker
            }
            for run in runs {
                switch run {
                case .pageBoundary(let next): source = next
                case .text(let value):
                    var start = value.startIndex
                    if !localNotes.isEmpty || footnotes[source]?.isEmpty == false || !endnotes.isEmpty {
                        for match in value.matches(of: /[①-⑳㉑-㉟㊱-㊿]|\[\d+\]|〔\d+〕/) {
                            let label = String(match.0)
                            if label.count == 1, !catalog.isEmpty,
                               catalog.contains(line + value[..<match.range.lowerBound].count(where: \.isNewline)) { continue }
                            guard let index = noteIndex(label, page: source) else { continue }
                            plain += value[start..<match.range.lowerBound]
                            flush(beforeMarker: true)
                            result += reference(label, index: index)
                            start = match.range.upperBound
                        }
                    }
                    plain += value[start...]
                case .noteMarker(let label):
                    flush(beforeMarker: true)
                    result += reference(label, index: noteIndex(label, page: source))
                case .equation, .code:
                    flush(beforeMarker: false)
                    result += Self.format(run, breaks: breaks)
                }
                line += run.text.count(where: \.isNewline)
            }
            flush(beforeMarker: false)
            return result
        }

        private mutating func renderBlock(_ item: Located) -> String {
            let page = item.page
            let block = item.block
            switch block.kind {
            case .paragraph, .aside:
                let alignment = block.alignment(in: item.margins)
                let verse = block.isVerse
                let text = inline(block.runs, page: page, breaks: verse || isMetadata || alignment != .body)
                switch alignment {
                case .right: return #"<p class="pdf-align-right">\#(text)</p>"#
                case .center: return #"<p class="pdf-align-center">\#(text)</p>"#
                case .body: break
                }
                if case .aside = block.kind { return "<aside><p>\(text)</p></aside>" }
                if !isMetadata, verse { return #"<p class="pdf-verse">\#(text)</p>"# }
                if !isMetadata, block.text.count >= 25, let box = block.bbox, block.isMultiline, box.x0 - item.margins.left >= 60,
                   item.margins.right - box.x1 >= 45 || box.width <= item.margins.width - 100,
                   !block.text.contains(/^\s*[\p{L}\d、· ]{1,16}[:：]/) {
                    return "<blockquote><p>\(text)</p></blockquote>"
                }
                return "<p>\(text)</p>"
            case .image(let path, let footnote):
                let caption = inline(block.runs, page: page, breaks: true)
                let image = #"<img src="\#(escapeXML(path))" alt="\#(escapeXML(block.text))"/>"#
                return figure(image, caption: caption, footnote: inline(footnote, page: page), style: "pdf-figure")
            case .table(let html, let footnote, let paths):
                let caption = inline(block.runs, page: page)
                return figure(Self.table(html, paths: paths), caption: caption,
                              footnote: inline(footnote, page: page), style: "pdf-table")
            case .list(let rows):
                let items = rows.map { "<li>\(inline($0, page: page, breaks: true))</li>" }.joined()
                return "<ul>\(items)</ul>"
            case .code: return "<pre><code>\(escapeXML(block.runs.map(\.text).joined()))</code></pre>"
            case .equation: return #"<div class="pdf-equation">\#(Self.equation(block.text))</div>"#
            case .title(let level): return "<h\(level)>\(inline(block.runs, page: page))</h\(level)>"
            case .header, .footnote: return ""
            }
        }

        private func figure(_ content: String, caption: String, footnote: String, style: String) -> String {
            let label = [caption, footnote].filter { !$0.isEmpty }.joined(separator: "<br/>")
            let description = label.isEmpty ? "" : "<figcaption>\(label)</figcaption>"
            return #"<figure class="\#(style)">\#(content)\#(description)</figure>"#
        }

        private static func table(_ html: String, paths: [String: String]) -> String {
            guard let document = try? HTML(html: html, encoding: .utf8),
                  let table = document.at_xpath("/descendant::table") else { return escapeXML(html) }
            let allowed: Set<String> = ["table", "thead", "tbody", "tfoot", "tr", "td", "th", "col", "colgroup",
                                        "caption", "br", "b", "i", "strong", "em", "sup", "sub", "span", "p", "img"]
            func serialize(_ node: Kanna.XMLElement) -> String {
                guard let tag = node.tagName else { return "" }
                if tag == "text" { return escapeXML(node.text ?? "") }
                if tag == "br" { return "<br/>" }
                if tag == "img" {
                    guard let src = node["src"], let path = paths[src.hasPrefix("./") ? String(src.dropFirst(2)) : src]
                    else { return "" }
                    return #"<img src="\#(escapeXML(path))" alt=""/>"#
                }
                guard allowed.contains(tag) else {
                    return ["script", "style", "iframe", "object"].contains(tag) ? "" : escapeXML(node.text ?? "")
                }
                var attributes = ""
                for name in ["rowspan", "colspan", "span"] {
                    if let value = node[name], let count = Int(value), count > 0 {
                        attributes += " \(name)=\"\(count)\""
                    }
                }
                if tag == "col" { return "<col\(attributes)/>" }
                let children = node.xpath("child::*|child::text()").map(serialize).joined()
                return "<\(tag)\(attributes)>\(children)</\(tag)>"
            }
            return serialize(table)
        }
    }
}
