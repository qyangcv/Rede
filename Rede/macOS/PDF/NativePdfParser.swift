import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

nonisolated enum NativePdfParser {
    private struct Histogram {
        var weights: [CGFloat: Int] = [:]

        mutating func add(_ value: CGFloat, weight: Int = 1) {
            if value.isFinite, value > 0, weight > 0 {
                weights[value, default: 0] += weight
            }
        }

        var median: CGFloat? {
            var remaining = (weights.values.reduce(0, +) + 1) / 2
            for (value, weight) in weights.sorted(by: { $0.key < $1.key }) {
                remaining -= weight
                if remaining <= 0 { return value }
            }
            return nil
        }
    }

    struct Geometry {
        let crop: CGRect
        let transform: CGAffineTransform
        static let canvas = CGRect(x: 0, y: 0, width: 1000, height: 1000)

        init?(_ page: PDFPage) {
            let rect = page.bounds(for: .cropBox)
            guard !rect.isEmpty, !rect.isInfinite, rect.width.isFinite, rect.height.isFinite else { return nil }
            crop = rect
            let x = 1000 / rect.width
            let y = 1000 / rect.height
            switch (page.rotation % 360 + 360) % 360 {
            case 90:
                transform = CGAffineTransform(a: 0, b: x, c: y, d: 0, tx: -rect.minY * y, ty: -rect.minX * x)
            case 180:
                transform = CGAffineTransform(a: -x, b: 0, c: 0, d: y, tx: rect.maxX * x, ty: -rect.minY * y)
            case 270:
                transform = CGAffineTransform(a: 0, b: -x, c: -y, d: 0, tx: rect.maxY * y, ty: rect.maxX * x)
            default:
                transform = CGAffineTransform(a: x, b: 0, c: 0, d: -y, tx: -rect.minX * x, ty: rect.maxY * y)
            }
        }

        func normalize(_ rect: CGRect) -> CGRect? {
            let mapped = rect.applying(transform)
            guard mapped.minX.isFinite, mapped.minY.isFinite, mapped.maxX.isFinite, mapped.maxY.isFinite else { return nil }
            let clipped = mapped.intersection(Self.canvas)
            return clipped.isEmpty ? nil : clipped
        }
    }

    private static func box(_ rect: CGRect) -> PdfBBox? {
        PdfBBox([rect.minX, rect.minY, rect.maxX, rect.maxY])
    }

    private struct Quality {
        var total = 0
        var corrupted = 0
        var objects = 0
        var readable = 0
        var columns = 0
        var sizes = Histogram()
        var suspectSizes: [CGFloat] = []

        mutating func sample(_ page: PDFPage) {
            let before = total
            for scalar in (page.string ?? "").unicodeScalars where !scalar.properties.isWhitespace {
                total += 1
                switch scalar.value {
                case 0xFFFD, 0xE000...0xF8FF: corrupted += 1
                case 0xFFFC: objects += 1
                default: break
                }
            }
            if total - before >= 20 { readable += 1 }
            if let attributed = page.attributedString {
                let source = attributed.string as NSString
                attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
                    guard let font = value as? NSFont, font.pointSize > 0 else { return }
                    sizes.add(font.pointSize, weight: range.length)
                    let raw = source.substring(with: range)
                    let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard (1...2).contains(label.utf8.count), label.utf8.allSatisfy(isLetter),
                          let start = raw.utf16.firstIndex(where: { $0 == label.utf16.first }) else { return }
                    let offset = range.location + raw.utf16.distance(from: raw.utf16.startIndex, to: start)
                    func isCJK(_ index: Int) -> Bool {
                        guard index >= 0, index < source.length else { return false }
                        return switch source.character(at: index) {
                        case 0x4E00...0x9FFF, 0x3001...0x303F, 0xFF01...0xFF0F, 0xFF1A...0xFF20,
                             0xFF3B...0xFF40, 0xFF5B...0xFF65, 0x2018...0x201D, 0x2026: true
                        default: false
                        }
                    }
                    let end = offset + label.utf8.count
                    func adjacentLetter(_ index: Int) -> Bool {
                        guard index >= 0, index < source.length, let byte = UInt8(exactly: source.character(at: index)) else { return false }
                        return isLetter(byte)
                    }
                    if (isCJK(offset - 1) || isCJK(end)), !adjacentLetter(offset - 1), !adjacentLetter(end) {
                        suspectSizes.append(font.pointSize)
                    }
                }
            }
            if let geometry = Geometry(page), hasColumns(page, geometry) { columns += 1 }
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func hasColumns(_ page: PDFPage, _ geometry: Geometry) -> Bool {
        let selections = page.selection(for: geometry.crop)?.selectionsByLine() ?? []
        let rects = selections.compactMap { selection -> CGRect? in
            guard let text = selection.string, text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4 else { return nil }
            return geometry.normalize(selection.bounds(for: page))
        }.sorted { $0.minY < $1.minY }
        var used = Set<Int>()
        for i in rects.indices where !used.contains(i) {
            let a = rects[i]
            for j in (i + 1)..<rects.count where !used.contains(j) {
                let b = rects[j]
                if b.minY >= a.maxY { break }
                if min(a.maxY, b.maxY) - b.minY >= 0.5 * min(a.height, b.height),
                   max(a.minX - b.maxX, b.minX - a.maxX) >= 60 {
                    used.insert(i)
                    used.insert(j)
                    if used.count >= 12 { return true }
                    break
                }
            }
        }
        return false
    }

    static func canParseNatively(_ document: PDFDocument) -> Bool {
        let count = document.pageCount
        guard count > 0 else { return false }
        let first = count > 2 ? 1 : 0
        let samples = min(24, count - first)
        var quality = Quality()
        for i in 0..<samples {
            let index = first + i * (count - first - 1) / max(1, samples - 1)
            autoreleasepool {
                if let page = document.page(at: index) { quality.sample(page) }
            }
        }
        let tiny = (quality.sizes.median ?? 0) * 0.68
        return quality.readable * 100 >= samples * 55 && quality.total >= 180
            && quality.corrupted <= max(2, quality.total / 200)
            && (quality.objects < 3 || Double(quality.objects) / Double(max(1, quality.total)) < 0.0025)
            && quality.suspectSizes.filter { $0 <= tiny }.count < 2
            && (quality.columns < 3 || quality.columns * 10 < max(1, quality.readable) * 3)
    }

    struct Span: Sendable {
        var text: String
        let size: CGFloat
        let bold: Bool
        let italic: Bool
    }

    struct Line: Sendable {
        let rect: CGRect
        let text: String
        let count: Int
        let size: CGFloat
        let bold: Bool
        let styled: [Span]

        init(_ rect: CGRect, _ spans: [Span]) {
            self.rect = rect
            if spans.count == 1, let span = spans.first {
                text = span.text
                count = text.count
                size = span.size
                bold = span.bold
            } else {
                text = spans.map(\.text).joined()
                count = text.count
                var sizes = Histogram()
                var heavy = 0
                for span in spans {
                    let weight = span.text.count
                    sizes.add(span.size, weight: weight)
                    if span.bold { heavy += weight }
                }
                size = sizes.weights.max { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }?.key ?? 0
                bold = heavy * 2 > count
            }
            styled = spans.count > 1 ? spans : []
        }

        var isPageNumber: Bool {
            count <= 45 && (rect.minY < 95 || rect.maxY > 905)
                && text.wholeMatch(of: /(?i)[-—–－·•・‧]?\s*(?:第\s*\d+\s*页|\d+(?:\s*\/\s*\d+)?|[ivxlcdm]+|[Ⅰ-ⅿ]+)\s*[-—–－·•・‧]?/) != nil
        }

        var headerKey: String? {
            guard rect.minY < 95, count <= 45, !isPageNumber else { return nil }
            let key = text.replacing(/[\s\d]+/, with: "")
            return key.isEmpty ? nil : key
        }

        var spans: [Span] {
            styled.isEmpty ? [Span(text: text, size: size, bold: bold, italic: false)] : styled
        }
    }

    private static func fragments(_ page: PDFPage, _ geometry: Geometry) -> [Line] {
        let attributed = page.attributedString
        let source = attributed?.string as NSString?
        let selections = page.selection(for: geometry.crop)?.selectionsByLine() ?? []
        var lastFont: NSFont?
        var traits: NSFontDescriptor.SymbolicTraits = []
        return selections.compactMap { selection in
            guard let rect = geometry.normalize(selection.bounds(for: page)) else { return nil }
            var spans: [Span] = []
            if let attributed, let source {
                for i in 0..<selection.numberOfTextRanges(on: page) {
                    let range = selection.range(at: i, on: page)
                    guard range.location >= 0, range.location <= attributed.length, range.length > 0,
                          range.length <= attributed.length - range.location else { continue }
                    attributed.enumerateAttribute(.font, in: range) { value, subrange, _ in
                        let font = value as? NSFont
                        if font !== lastFont {
                            lastFont = font
                            traits = font?.fontDescriptor.symbolicTraits ?? []
                        }
                        let text = source.substring(with: subrange)
                        spans.append(Span(text: text, size: font?.pointSize ?? 0,
                                          bold: traits.contains(.bold), italic: traits.contains(.italic)))
                    }
                }
            }
            if spans.isEmpty, let text = selection.string {
                spans.append(Span(text: text, size: 0, bold: false, italic: false))
            }
            if spans.contains(where: { $0.text.unicodeScalars.contains("\u{FFFC}") }) {
                var afterSpace = false
                for i in spans.indices {
                    spans[i].text.unicodeScalars.removeAll { scalar in
                        if scalar == "\u{FFFC}" { return true }
                        defer { afterSpace = scalar == " " }
                        return afterSpace && scalar == " "
                    }
                }
                spans.removeAll { $0.text.isEmpty }
            }
            while let first = spans.first, first.text.allSatisfy(\.isWhitespace) { spans.removeFirst() }
            while let last = spans.last, last.text.allSatisfy(\.isWhitespace) { spans.removeLast() }
            guard !spans.isEmpty else { return nil }
            if spans[0].text.first?.isWhitespace == true {
                spans[0].text = String(spans[0].text.drop(while: \.isWhitespace))
            }
            let last = spans.count - 1
            if spans[last].text.last?.isWhitespace == true {
                spans[last].text = String(spans[last].text.reversed().drop(while: \.isWhitespace).reversed())
            }
            return Line(rect, spans)
        }
    }

    private static func needsSpace(_ left: String, _ right: String) -> Bool {
        func word(_ byte: UInt8) -> Bool { isLetter(byte) || (48...57).contains(byte) }
        guard let a = left.utf8.last, let b = right.utf8.first else { return false }
        return word(a) && word(b)
    }

    static func mergeLines(_ fragments: [Line]) -> [Line] {
        var result: [Line] = []
        var row: [Line] = []
        func flush() {
            guard row.count > 1 else {
                result.append(contentsOf: row)
                return
            }
            row.sort { $0.rect.minX < $1.rect.minX }
            var rect = row[0].rect
            var spans = row[0].spans
            var length = row[0].count
            for next in row.dropFirst() {
                if next.rect.minX - rect.maxX >= 60, length >= 4, next.count >= 4 {
                    result.append(Line(rect, spans))
                    rect = next.rect
                    spans = next.spans
                    length = next.count
                } else {
                    if let last = spans.last, needsSpace(last.text, next.text) {
                        spans[spans.count - 1].text.append(" ")
                    }
                    rect = rect.union(next.rect)
                    spans.append(contentsOf: next.spans)
                    length += next.count
                }
            }
            result.append(Line(rect, spans))
        }
        let sorted = fragments.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
        for line in sorted {
            if let a = row.first?.rect {
                let b = line.rect
                let height = min(a.height, b.height)
                if min(a.maxY, b.maxY) - b.minY < height * 0.55, abs(a.midY - b.midY) > height * 0.45 {
                    flush()
                    row.removeAll(keepingCapacity: true)
                }
            }
            row.append(line)
        }
        flush()
        return result
    }

    struct Page: Sendable {
        var lines: [Line] = []
        var images: [PdfBlock] = []
    }

    struct Layout {
        let body: CGFloat
        let height: CGFloat
        let bodyGap: CGFloat
        let margins: [PdfBodyMargins]
        let headers: Set<String>
        let footers: Set<String>

        let titleThreshold: CGFloat
        let footnoteScale: CGFloat

        init(_ pages: [Page], titleThreshold: CGFloat = 1.15, footnoteScale: CGFloat = 0.90) {
            self.titleThreshold = titleThreshold
            self.footnoteScale = footnoteScale
            var sizes = Histogram()
            var heights = Histogram()
            var edges = [[PdfBBox](), [PdfBBox]()]
            var headerCounts: [String: Int] = [:]
            var footerCounts: [String: Int] = [:]
            for (index, page) in pages.enumerated() {
                var top = Set<String>()
                var bottom = Set<String>()
                for line in page.lines {
                    if let key = line.headerKey { top.insert(key) }
                    if line.rect.maxY > 905, line.count <= 45, !line.isPageNumber { bottom.insert(line.text) }
                    guard (100...880).contains(line.rect.minY) else { continue }
                    sizes.add(line.size, weight: line.count)
                    heights.add(line.rect.height, weight: line.count)
                    if page.lines.count > 1, line.rect.width >= 550, line.count >= 16, let bbox = box(line.rect) {
                        edges[index % 2].append(bbox)
                    }
                }
                for key in top { headerCounts[key, default: 0] += 1 }
                for text in bottom { footerCounts[text, default: 0] += 1 }
            }
            body = sizes.median ?? 0
            height = heights.median ?? 22
            let overall = PdfBodyMargins(edges[0] + edges[1])
            margins = edges.map { $0.count >= 3 ? PdfBodyMargins($0) : overall }
            headers = Set(headerCounts.compactMap { $0.value > 1 ? $0.key : nil })
            footers = Set(footerCounts.compactMap { $0.value > 1 ? $0.key : nil })
            var gaps = Histogram()
            for page in pages {
                for (previous, current) in zip(page.lines, page.lines.dropFirst()) {
                    let gap = current.rect.minY - previous.rect.maxY
                    if previous.size == body, current.size == body, gap > 0, gap < height * 2.5 {
                        gaps.add(gap)
                    }
                }
            }
            bodyGap = gaps.median ?? 0
        }

        func breaksParagraph(_ previous: Line, _ current: Line, _ margin: PdfBodyMargins) -> Bool {
            let a = previous.rect
            let b = current.rect
            if b.minY - a.maxY > max(bodyGap * 1.45, bodyGap + 5, height * 0.65) || b.minY < a.midY { return true }
            let width = previous.count > 0 ? a.width / CGFloat(previous.count) : 22
            let short = margin.right - a.maxX
            if b.minX - margin.left >= max(width * 1.15, 22) { return true }
            if let end = previous.text.last, "。！？…”」』.!?：:）)".contains(end) {
                if short >= max(width * 1.5, 36) || current.text.first.map({ "“「『".contains($0) }) == true { return true }
            } else if short >= max(width * 5, 140) {
                let token = current.text.prefixMatch(of: /（[^）]*）|\([^)]*\)|[!-~]+/)
                let tokenWidth = CGFloat(token?.output.count ?? 0) * width * 0.65
                if short > tokenWidth + width * 1.5 { return true }
            }
            func alignment(_ line: Line) -> PdfBlock.Alignment {
                PdfBlock(kind: .paragraph, runs: [.text(line.text)], bbox: box(line.rect)).alignment(in: margin)
            }
            return max(a.minX, b.minX) - margin.left >= 100 && alignment(previous) != alignment(current)
        }

        func titleLevel(_ lines: [Line], _ index: Int, margin: PdfBodyMargins) -> Int? {
            let line = lines[index]
            guard line.count <= 80, line.count <= 25 || !line.text.hasSuffix("。") else { return nil }
            if let end = line.text.last, "，、,；;".contains(end) { return nil }
            let topGap = index > 0 ? line.rect.minY - lines[index - 1].rect.maxY : .infinity
            let bottomGap = index + 1 < lines.count ? lines[index + 1].rect.minY - line.rect.maxY : .infinity
            let largerGap = max(topGap, bottomGap)
            if titleThreshold > 1.25, line.count >= 20, line.rect.width >= margin.width * 0.72,
               largerGap <= max(bodyGap * 1.35, height * 0.9) { return nil }
            if line.count <= 36, line.rect.width <= margin.width * 0.70,
               largerGap > max(bodyGap * 1.15, height * 0.5), PdfBlock.isMajorHeading(line.text) { return 2 }
            if body > 0, line.size >= body * titleThreshold {
                return line.size >= body * 1.45 ? 1 : line.size >= body * 1.25 ? 2 : 3
            }
            guard line.bold, line.count <= 40,
                  topGap > height * 0.6, bottomGap > height * 0.6 else { return nil }
            return 3
        }

        func reconstruct(
            _ extracted: inout [Page], images: [PdfImageAsset], sectionStarts: Set<Int>
        ) throws -> PdfMergedDocument {
            var pages: [PdfParsedPage] = []
            pages.reserveCapacity(extracted.count)
            for index in extracted.indices {
                try Task.checkCancellation()
                let blocks = autoreleasepool { self.blocks(extracted[index], index: index) }
                pages.append(PdfParsedPage(index: index, blocks: blocks))
                extracted[index] = Page()
            }
            return MinerUResultMerger.finalize(pages, images: images, sectionStarts: sectionStarts)
        }

        func blocks(_ page: Page, index: Int) -> [PdfBlock] {
            let lines = page.lines
            let margin = margins[index % 2]
            let separation = max(bodyGap * 1.6, height * 0.9)
            var blocks = page.images
            var group = Group()
            func flush() {
                if let block = group.block { blocks.append(block) }
                group = Group()
            }
            for i in lines.indices {
                let line = lines[i]
                let rect = line.rect
                let edge = line.count <= 45 && (rect.minY < 95 || rect.maxY > 905)
                let separatedAboveBody = rect.minY < 95 && i + 1 < lines.count && lines[i + 1].rect.minY - rect.maxY > separation
                let smaller = line.size > 0 && line.size <= body * footnoteScale
                if line.isPageNumber {
                    let separatedBelowBody = rect.maxY > 905 && i > 0 && rect.minY - lines[i - 1].rect.maxY > separation
                    if rect.minY < 75 || rect.maxY > 925 || smaller || separatedAboveBody || separatedBelowBody {
                        flush()
                        continue
                    }
                } else if edge, rect.minY < 95, line.size <= body * 1.12,
                          line.headerKey.map(headers.contains) == true || (smaller && rect.minY < 80 && separatedAboveBody) {
                    flush()
                    blocks.append(PdfBlock(kind: .header, runs: [.text(line.text)], bbox: box(rect)))
                    continue
                }
                let small = rect.minY >= 620 && smaller
                let numbered = small && line.text.contains(/^(?:[①-⑳㉑-㉟㊱-㊿]|\[\d+\]|〔\d+〕|\d+(?:[.．]\s+|、))/)
                if edge, rect.maxY > 905, line.size <= body, !numbered, footers.contains(line.text) {
                    flush()
                    continue
                }
                if numbered {
                    flush()
                    group.kind = .footnote
                } else if small, case .footnote = group.kind, rect.minY - lines[i - 1].rect.maxY <= height {
                    group.append(line, body: body)
                    continue
                } else if let level = titleLevel(lines, i, margin: margin) {
                    if case .title = group.kind, abs(lines[i - 1].size - line.size) <= 1,
                       rect.minY - lines[i - 1].rect.maxY < height * 0.8 {
                        group.append(line, body: body, titleBreak: true)
                        continue
                    }
                    flush()
                    group.kind = .title(level: level)
                } else {
                    if case .paragraph = group.kind {
                        if !group.rect.isNull, breaksParagraph(lines[i - 1], line, margin) { flush() }
                    } else {
                        flush()
                    }
                }
                group.append(line, body: body)
            }
            flush()
            return blocks.sorted { ($0.bbox?.y0 ?? 0) < ($1.bbox?.y0 ?? 0) }
        }
    }

    private struct Group {
        var kind: PdfBlock.Kind = .paragraph
        var rect = CGRect.null
        var runs: [PdfInlineRun] = []
        var text = ""

        var block: PdfBlock? {
            guard !rect.isNull else { return nil }
            return PdfBlock(kind: kind, runs: text.isEmpty ? runs : runs + [.text(text)], bbox: box(rect))
        }

        mutating func append(_ line: Line, body: CGFloat, titleBreak: Bool = false) {
            rect = rect.union(line.rect)
            if titleBreak {
                text.append(" ")
            } else if let first = line.text.utf8.first, (97...122).contains(first),
                      text.last == "-" || text.last == "\u{AD}", let before = text.dropLast().utf8.last, isLetter(before) {
                text.removeLast()
            } else if needsSpace(text, line.text) {
                text.append(" ")
            }
            if case .footnote = kind {
                text += line.text
                return
            }
            guard !line.styled.isEmpty else {
                text += line.text
                return
            }
            for span in line.styled {
                if span.size > 0, span.size <= body * 0.78 {
                    let marker = span.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if marker.wholeMatch(of: /\d+|\[\d+\]|[①-⑳㉑-㉟㊱-㊿]/) != nil {
                        if !text.isEmpty { runs.append(.text(text)) }
                        text = ""
                        runs.append(.noteMarker(number: marker))
                        continue
                    }
                }
                text += span.text
            }
        }
    }

    static func parse(
        _ document: PDFDocument,
        sectionStarts: Set<Int> = [],
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> PdfMergedDocument {
        let count = document.pageCount
        let interval = max(1, count / 80)
        let assets = Assets()
        var extracted: [Page] = []
        extracted.reserveCapacity(count)
        for index in 0..<count {
            try Task.checkCancellation()
            let value: Page = autoreleasepool {
                guard let page = document.page(at: index), let geometry = Geometry(page) else { return Page() }
                let lines = mergeLines(fragments(page, geometry))
                guard let ref = page.pageRef else { return Page(lines: lines) }
                let scanner = ImageExtractor(page: ref, index: index, geometry: geometry, assets: assets)
                return Page(lines: lines, images: scanner.images())
            }
            extracted.append(value)
            let completed = index + 1
            if completed == 1 || completed % interval == 0 || completed == count { onProgress?(completed, count) }
        }
        try Task.checkCancellation()
        let layout = Layout(extracted)
        return try layout.reconstruct(&extracted, images: assets.images, sectionStarts: sectionStarts)
    }

    final class Assets {
        private(set) var images: [PdfImageAsset] = []
        private var paths: [Data: String] = [:]
        let table = CGPDFOperatorTableCreate()

        private let prefix: String

        init(prefix: String = "n") {
            self.prefix = prefix
            guard let table else { return }
            CGPDFOperatorTableSetCallback(table, "q") { _, info in
                guard let state = ImageExtractor.state(info) else { return }
                state.stack.append(state.ctm)
            }
            CGPDFOperatorTableSetCallback(table, "Q") { _, info in
                guard let state = ImageExtractor.state(info), let saved = state.stack.popLast() else { return }
                state.ctm = saved
            }
            CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
                guard let state = ImageExtractor.state(info) else { return }
                var matrix = CGAffineTransform.identity
                guard CGPDFScannerPopNumber(scanner, &matrix.ty), CGPDFScannerPopNumber(scanner, &matrix.tx),
                      CGPDFScannerPopNumber(scanner, &matrix.d), CGPDFScannerPopNumber(scanner, &matrix.c),
                      CGPDFScannerPopNumber(scanner, &matrix.b), CGPDFScannerPopNumber(scanner, &matrix.a) else { return }
                state.ctm = matrix.concatenating(state.ctm)
            }
            CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
                ImageExtractor.state(info)?.draw(scanner)
            }
        }

        deinit {
            if let table { CGPDFOperatorTableRelease(table) }
        }

        func block(_ data: Data, rect: CGRect, page: Int, ordinal: Int) -> PdfBlock {
            let path = store(data, page: page, ordinal: ordinal)
            return PdfBlock(kind: .image(path: path, footnote: []), runs: [], bbox: box(rect))
        }

        private func store(_ data: Data, page: Int, ordinal: Int) -> String {
            if let path = paths[data] { return path }
            let path = "images/img_\(prefix)\(page)_\(ordinal).jpg"
            images.append(PdfImageAsset(path: path, mediaType: "image/jpeg", data: data))
            paths[data] = path
            return path
        }
    }

    final class ImageExtractor {
        let page: CGPDFPage
        let index: Int
        let geometry: Geometry
        let assets: Assets
        let accepts: (CGRect) -> Bool
        var ctm = CGAffineTransform.identity
        var stack: [CGAffineTransform] = []
        var depth = 0
        var blocks: [PdfBlock] = []

        init(page: CGPDFPage, index: Int, geometry: Geometry, assets: Assets,
             accepts: @escaping (CGRect) -> Bool = { _ in true }) {
            self.accepts = accepts
            self.page = page
            self.index = index
            self.geometry = geometry
            self.assets = assets
        }

        static func state(_ info: UnsafeMutableRawPointer?) -> ImageExtractor? {
            guard let info else { return nil }
            return Unmanaged<ImageExtractor>.fromOpaque(info).takeUnretainedValue()
        }

        func images() -> [PdfBlock] {
            guard assets.table != nil else { return [] }
            var resources: CGPDFDictionaryRef?
            if let dictionary = page.dictionary, CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
               !CGPDFDictionaryGetObject(resources, "XObject", nil) { return [] }
            let content = CGPDFContentStreamCreateWithPage(page)
            scan(content)
            return blocks
        }

        func scan(_ content: CGPDFContentStreamRef) {
            let scanner = CGPDFScannerCreate(content, assets.table, Unmanaged.passUnretained(self).toOpaque())
            defer {
                CGPDFScannerRelease(scanner)
                CGPDFContentStreamRelease(content)
            }
            CGPDFScannerScan(scanner)
        }

        func draw(_ scanner: CGPDFScannerRef) {
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            var subtype: UnsafePointer<CChar>?
            let content = CGPDFScannerGetContentStream(scanner)
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(content, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
            switch String(cString: subtype) {
            case "Form" where depth < 4:
                var resources: CGPDFDictionaryRef?
                CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
                let parent = ctm
                let saved = stack
                var array: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dictionary, "Matrix", &array), let array {
                    var m = CGAffineTransform.identity
                    guard CGPDFArrayGetCount(array) == 6,
                          CGPDFArrayGetNumber(array, 0, &m.a), CGPDFArrayGetNumber(array, 1, &m.b),
                          CGPDFArrayGetNumber(array, 2, &m.c), CGPDFArrayGetNumber(array, 3, &m.d),
                          CGPDFArrayGetNumber(array, 4, &m.tx), CGPDFArrayGetNumber(array, 5, &m.ty) else { return }
                    ctm = m.concatenating(parent)
                }
                stack = []
                depth += 1
                scan(CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, content))
                depth -= 1
                stack = saved
                ctm = parent
            case "Image":
                autoreleasepool { extract(stream, dictionary) }
            default: break
            }
        }

        func extract(_ stream: CGPDFStreamRef, _ dictionary: CGPDFDictionaryRef) {
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            let determinant = ctm.a * ctm.d - ctm.b * ctm.c
            guard determinant.isFinite, determinant != 0,
                  let rect = geometry.normalize(unit.applying(ctm)), rect.width >= 45, rect.height >= 45,
                  max(rect.width, rect.height) <= 20 * min(rect.width, rect.height),
                  accepts(rect), let raster = Raster(dictionary) else { return }
            let transform = ctm.concatenating(geometry.transform)
            let upright = transform.a > 0 && transform.d < 0 && abs(transform.b) < 0.001 && abs(transform.c) < 0.001
            let data: Data?
            if upright, raster.simple, Geometry.canvas.contains(unit.applying(transform)) {
                data = raster.encoded(stream)
            } else {
                let limit = min(1600, max(raster.width, raster.height))
                let rotated = abs(geometry.transform.b) > 0
                let width = rect.width * (rotated ? geometry.crop.height : geometry.crop.width) / 1000
                let height = rect.height * (rotated ? geometry.crop.width : geometry.crop.height) / 1000
                guard width.isFinite, height.isFinite, width > 0, height > 0 else { return }
                let scale = CGFloat(limit) / max(width, height)
                guard scale.isFinite else { return }
                data = Raster.render(width: max(1, Int((width * scale).rounded())),
                                     height: max(1, Int((height * scale).rounded()))) { context, canvas in
                    context.translateBy(x: 0, y: canvas.height)
                    context.scaleBy(x: canvas.width / rect.width, y: -canvas.height / rect.height)
                    context.translateBy(x: -rect.minX, y: -rect.minY)
                    context.concatenate(geometry.transform)
                    context.drawPDFPage(page)
                }
            }
            guard let data else { return }
            blocks.append(assets.block(data, rect: rect, page: index, ordinal: blocks.count))
        }
    }

    struct Raster {
        let width: Int
        let height: Int
        let bits: Int
        let space: CGColorSpace?
        let simple: Bool

        init?(_ dictionary: CGPDFDictionaryRef) {
            var w = 0
            var h = 0
            var bpc = 0
            guard CGPDFDictionaryGetInteger(dictionary, "Width", &w),
                  CGPDFDictionaryGetInteger(dictionary, "Height", &h),
                  (40...65536).contains(w), (40...65536).contains(h),
                  max(w, h) <= 20 * min(w, h), w * h <= 64_000_000 else { return nil }
            width = w
            height = h
            if CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bpc), ![1, 2, 4, 8, 16].contains(bpc) { return nil }
            bits = bpc
            var name: UnsafePointer<CChar>?
            CGPDFDictionaryGetName(dictionary, "ColorSpace", &name)
            switch name.map({ String(cString: $0) }) {
            case "DeviceRGB": space = CGColorSpaceCreateDeviceRGB()
            case "DeviceGray": space = CGColorSpaceCreateDeviceGray()
            case "DeviceCMYK": space = CGColorSpaceCreateDeviceCMYK()
            default: space = nil
            }
            simple = space != nil && bits > 0
                && !CGPDFDictionaryGetObject(dictionary, "Decode", nil)
                && !CGPDFDictionaryGetObject(dictionary, "Mask", nil)
                && !CGPDFDictionaryGetObject(dictionary, "SMask", nil)
                && !CGPDFDictionaryGetObject(dictionary, "ImageMask", nil)
        }

        func encoded(_ stream: CGPDFStreamRef) -> Data? {
            var format = CGPDFDataFormat.raw
            guard let space, let data = CGPDFStreamCopyData(stream, &format), CFDataGetLength(data) > 0 else { return nil }
            let image: CGImage
            if format == .raw {
                let pixel = space.numberOfComponents * bits
                let stride = (pixel * width + 7) / 8
                guard CFDataGetLength(data) >= stride * height, let provider = CGDataProvider(data: data),
                      let raw = CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: pixel,
                                        bytesPerRow: stride, space: space, bitmapInfo: bits == 16 ? .byteOrder16Big : [],
                                        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                else { return nil }
                image = raw
            } else {
                guard let source = CGImageSourceCreateWithData(data, nil),
                      CGImageSourceGetCount(source) == 1,
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      properties[kCGImagePropertyPixelWidth] as? Int == width,
                      properties[kCGImagePropertyPixelHeight] as? Int == height else { return nil }
                if format == .jpegEncoded, CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
                   max(width, height) <= 1600, space.model != .cmyk,
                   CGImageSourceGetStatus(source) == .statusComplete {
                    return data as Data
                }
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                               kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
                guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
                image = thumbnail
            }
            return Self.jpeg(image)
        }

        static func jpeg(_ image: CGImage, quality: Double = 0.9) -> Data? {
            let scale = min(1, 1600 / CGFloat(max(image.width, image.height)))
            return Self.render(width: Int((CGFloat(image.width) * scale).rounded()),
                               height: Int((CGFloat(image.height) * scale).rounded()), quality: quality) { context, canvas in
                context.draw(image, in: canvas)
            }
        }

        static func bitmap(width: Int, height: Int, draw: (CGContext, CGRect) -> Void) -> CGImage? {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let canvas = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(canvas)
            context.interpolationQuality = .high
            draw(context, canvas)
            return context.makeImage()
        }

        static func render(width: Int, height: Int, quality: Double = 0.9,
                           draw: (CGContext, CGRect) -> Void) -> Data? {
            let output = NSMutableData()
            guard (1...1600).contains(width), (1...1600).contains(height),
                  let image = bitmap(width: width, height: height, draw: draw),
                  let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            return CGImageDestinationFinalize(destination) ? output as Data : nil
        }
    }
}
