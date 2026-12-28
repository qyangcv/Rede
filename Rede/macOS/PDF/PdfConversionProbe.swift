#if REDE_TESTING
import AppKit
import ImageIO
import PDFKit
import SwiftUI
import Synchronization
import ZIPFoundation

struct PdfConversionProbe: View {
    let scenario: String
    @State private var result = ""

    var body: some View {
        Text(result)
            .accessibilityLabel(Text(result))
            .accessibilityValue(Text(result))
            .accessibilityIdentifier(result.isEmpty ? "pdf.running" : "pdf.result")
            .task { result = await run() }
    }

    private func run() async -> String {
        do {
            switch scenario {
            case "split": return try split()
            case "client": return try await client()
            case "cache": return try await cache()
            case "pipeline": return try pipeline()
            case "tokenStore":
                guard KeychainStore.mineruToken.string() == nil,
                      KeychainStore.mineruToken.save("  example\n"), KeychainStore.mineruToken.string() == "example",
                      KeychainStore.mineruToken.delete(), KeychainStore.mineruToken.string() == nil else { return "token lifecycle" }
                return "passed"
            default: return "unknown PDF scenario"
            }
        } catch {
            return String(describing: error)
        }
    }

    private func split() throws -> String {
        let document = PDFDocument()
        for i in 0..<5 {
            let size = CGSize(width: 300 + i, height: 400)
            let page: PDFPage
            if i == 0 {
                let image = NSImage(size: size, flipped: false) { rect in
                    NSColor.systemBlue.setFill()
                    rect.fill()
                    return true
                }
                page = PDFPage(image: image) ?? PDFPage()
            } else {
                page = PDFPage()
            }
            page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
            document.insert(page, at: i)
        }
        let root = PDFOutline()
        let part = PDFOutline()
        part.label = "上卷"
        part.destination = PDFDestination(page: document.page(at: 0)!, at: .zero)
        let chapter = PDFOutline()
        chapter.label = "第二章"
        chapter.destination = PDFDestination(page: document.page(at: 3)!, at: .zero)
        part.insertChild(chapter, at: 0)
        root.insertChild(part, at: 0)
        document.outlineRoot = root
        guard let data = document.dataRepresentation() else { return "PDF fixture" }
        let (info, chunks) = try PdfSplitter.split(data, maxPagesPerChunk: 2)
        guard info.pageCount == 5, info.outlines.count == 1, let first = info.outlines.first,
              first.title == "上卷", first.pageIndex == 0, first.children.count == 1,
              first.children.first?.title == "第二章", first.children.first?.pageIndex == 3 else { return "outline" }
        guard let cover = info.coverImageData, cover.starts(with: [0xff, 0xd8]),
              let source = CGImageSourceCreateWithData(cover as CFData, nil),
              CGImageSourceCreateImageAtIndex(source, 0, nil)?.height == 1200 else { return "cover JPEG" }
        guard chunks.map(\.startPage) == [0, 2, 4], chunks.map(\.endPage) == [1, 3, 4] else { return "page limit" }
        let limit = data.count * 3 / 4
        let limited = try PdfSplitter.split(data, maxBytesPerChunk: limit).chunks
        guard limited.count > 1, limited.allSatisfy({ $0.data.count <= limit }) else { return "byte limit" }
        for parts in [chunks, limited] {
            var next = 0
            for (index, chunk) in parts.enumerated() {
                guard chunk.index == index, chunk.startPage == next, let pdf = PDFDocument(data: chunk.data),
                      pdf.pageCount == chunk.endPage - chunk.startPage + 1 else { return "chunk range" }
                for i in 0..<pdf.pageCount {
                    guard pdf.page(at: i)?.bounds(for: .mediaBox).width == CGFloat(300 + next) else { return "page order" }
                    next += 1
                }
            }
            guard next == 5 else { return "lost pages" }
        }
        return "passed"
    }

    private func client() async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MinerUProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = MinerUClient(session: session, baseURL: URL(string: "https://api.invalid")!)
        try await client.validateToken("valid")
        do {
            try await client.validateToken("expired")
            return "accepted expired token"
        } catch MinerUError.invalidToken {}
        let chunks = [1, 0].map { PdfChunk(index: $0, startPage: $0, endPage: $0, data: Data([UInt8($0)])) }
        let archives = try await client.parseChunks(chunks, token: "valid", maxBatchSize: 2)
        guard MinerUProtocol.uploads.withLock({ $0.sorted() }) == ["/0", "/1"] else { return "missing PUT" }
        guard archives.map(\.chunk.index) == [0, 1],
              archives.map(\.zipData) == [Data([80, 75, 3, 4, 0]), Data([80, 75, 3, 4, 1])] else { return "archive mapping" }
        do {
            _ = try await client.parseChunks([chunks[0]], token: "corrupt")
            return "accepted invalid ZIP"
        } catch MinerUError.invalidArchive {}
        return "passed"
    }

    private func cache() async throws -> String {
        guard PdfSplitter.defaultMaxPagesPerChunk == 30, PdfSplitter.defaultMaxBytesPerChunk == 10 * 1024 * 1024,
              MinerUClient.defaultMaxBatchSize == 1 else { return "Debug limits" }
        let document = PDFDocument()
        for i in 0..<31 { document.insert(PDFPage(), at: i) }
        guard let data = document.dataRepresentation() else { return "cache PDF fixture" }
        let chunks = try PdfSplitter.split(data).chunks
        guard chunks.map(\.dataID) == ["chunk_0_0_29", "chunk_1_30_30"] else { return "cache chunk ranges" }
        let root = AppPaths.caches.appending(component: "ResumeProbe", directoryHint: .isDirectory)
        let session = PdfConversionCache.Session(pdfData: data, modelVersion: "vlm", chunks: chunks, root: root)
        func paragraph(_ text: String) -> [Block] {
            [["type": "paragraph", "content": ["paragraph_content": text]]]
        }
        let first = try archive(0, start: 0, pages: [paragraph("已缓存的开篇。")] + Array(repeating: [], count: 29), images: [:])
        let last = try archive(1, start: 30, pages: [paragraph("恢复后的结尾。")], images: [:])
        MinerUProtocol.zips.withLock { $0 = ["/0": first.zipData, "/1": last.zipData] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MinerUProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }
        let client = MinerUClient(session: network, baseURL: URL(string: "https://resume.invalid")!)
        let token = UUID().uuidString
        let interrupted = Task {
            try await client.parseChunks(chunks, token: token, maxBatchSize: 2, cache: session) { update in
                if update.completedChunks == 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await interrupted.value
            return "did not cancel"
        } catch MinerUError.cancelled {}

        let saved = PdfConversionCache.Session(pdfData: data, modelVersion: "vlm", chunks: chunks, root: root)
        let records = saved.activeBatches()
        guard records.count == 1, records.first?.batchID == "resume", records.first?.dataIDs == chunks.map(\.dataID),
              saved.loadArchive(for: chunks[0])?.zipData == first.zipData,
              saved.loadArchive(for: chunks[1]) == nil else { return "incomplete checkpoint" }
        let updates = Mutex<[PdfConversionProgress]>([])
        let epub = try await PdfToEpub.convert(data, title: "断点续传", token: token, client: client, cacheRoot: root) { update in
            updates.withLock { $0.append(update) }
        }
        let initial = updates.withLock { $0.first { $0.totalPages > 0 } }
        guard initial?.completedPages == 30, initial?.completedChunks == 1 else { return "cached progress" }
        guard MinerUProtocol.uploads.withLock({ $0.sorted() }) == ["/0", "/1"],
              MinerUProtocol.requests.withLock({ $0 }) == [
                "/file-urls/batch", "/extract-results/batch/resume", "/0", "/extract-results/batch/resume", "/1"
              ] else { return "duplicate submission or download" }
        let parsed = try parseEpub(epub)
        let text = try parsed.model.spine.map { String(decoding: try parsed.fetcher.data(at: $0.path), as: UTF8.self) }.joined()
        guard text.contains("已缓存的开篇。"), text.contains("恢复后的结尾。") else { return "missing resumed content" }
        guard !FileManager.default.fileExists(atPath: saved.directory.path) else { return "cache after packaging" }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let other = PdfConversionCache.Session(pdfData: data, modelVersion: "vlm", chunks: [chunks[0]], root: root)
        saved.recordBatch(batchID: "old", dataIDs: [chunks[0].dataID], now: now.addingTimeInterval(-86400))
        other.recordBatch(batchID: "recent", dataIDs: [chunks[0].dataID], now: now.addingTimeInterval(-86399))
        guard saved.activeBatches(now: now).isEmpty else { return "expired batch" }
        PdfConversionCache.pruneExpired(in: root, now: now)
        guard !FileManager.default.fileExists(atPath: saved.directory.path),
              other.activeBatches(now: now).map(\.batchID) == ["recent"] else { return "24-hour pruning" }
        return "passed"
    }
}

private nonisolated final class MinerUProtocol: URLProtocol, @unchecked Sendable {
    static let uploads = Mutex<[String]>([])
    static let requests = Mutex<[String]>([])
    static let zips = Mutex<[String: Data]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = request.url!
            let (status, data) = try response(for: url)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func response(for url: URL) throws -> (Int, Data) {
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let corrupt = auth == "Bearer corrupt"
        switch (request.httpMethod, url.host, url.path) {
        case ("GET", "api.invalid", "/extract-results/batch/00000000-0000-0000-0000-000000000000"):
            if auth == "Bearer expired" { return (401, Data(#"{"msgCode":"A0211"}"#.utf8)) }
            guard auth == "Bearer valid" else { throw URLError(.badServerResponse) }
            return (200, Data(#"{"code":-60012}"#.utf8))
        case ("POST", "api.invalid", "/file-urls/batch"), ("POST", "resume.invalid", "/file-urls/batch"):
            let body: Any
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                body = try JSONSerialization.jsonObject(with: stream)
            } else {
                body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data())
            }
            let resume = url.host == "resume.invalid"
            let indices = resume ? [0, 1] : (corrupt ? [1] : [1, 0])
            let ids = resume ? ["chunk_0_0_29", "chunk_1_30_30"] : indices.map { "chunk_\($0)_\($0)_\($0)" }
            guard let json = body as? [String: Any], json["model_version"] as? String == "vlm",
                  let files = json["files"] as? [[String: Any]],
                  files.allSatisfy({ $0["is_ocr"] as? Bool == true }),
                  files.compactMap({ $0["data_id"] as? String }) == ids
            else { throw URLError(.badServerResponse) }
            Self.requests.withLock { $0.append(url.path) }
            let urls = indices.map { "https://put.invalid/\($0)?signature=test" }
            let batch = resume ? "resume" : "test"
            return (200, try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["batch_id": batch, "file_urls": urls]]))
        case ("PUT", "put.invalid", _):
            guard url.query == "signature=test", request.value(forHTTPHeaderField: "Content-Type") == nil,
                  auth == nil else { throw URLError(.badServerResponse) }
            Self.uploads.withLock { $0.append(url.path) }
            return (200, Data())
        case ("GET", "resume.invalid", "/extract-results/batch/resume"):
            let resumed = Self.requests.withLock { paths in
                defer { paths.append(url.path) }
                return paths.contains(url.path)
            }
            let rows = [
                ["data_id": "chunk_0_0_29", "state": "done", "full_zip_url": "https://resume.invalid/0"],
                ["data_id": "chunk_1_30_30", "state": resumed ? "done" : "running", "full_zip_url": "https://resume.invalid/1"]
            ]
            return (200, try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["extract_result": rows]]))
        case ("GET", "resume.invalid", _):
            Self.requests.withLock { $0.append(url.path) }
            guard let data = Self.zips.withLock({ $0[url.path] }) else { throw URLError(.unsupportedURL) }
            return (200, data)
        case ("GET", "api.invalid", "/extract-results/batch/test"):
            let rows = (corrupt ? [1] : [0, 1]).map { i in
                ["data_id": "chunk_\(i)_\(i)_\(i)", "state": "done", "full_zip_url": "https://zip.invalid/\(corrupt ? "bad" : String(i))"]
            }
            return (200, try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["extract_result": rows]]))
        case ("GET", "zip.invalid", "/bad"): return (200, Data("PKxx".utf8))
        case ("GET", "zip.invalid", "/0"): return (200, Data([80, 75, 3, 4, 0]))
        case ("GET", "zip.invalid", "/1"): return (200, Data([80, 75, 3, 4, 1]))
        default: throw URLError(.unsupportedURL)
        }
    }
}

private extension PdfConversionProbe {
    typealias Block = [String: Any]

    func archive(_ index: Int, start: Int, pages: [[Block]], images: [String: Data]) throws -> MinerUChunkArchive {
        let zip = try Archive(accessMode: .create)
        func add(_ name: String, _ data: Data) throws {
            try zip.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { offset, size in
                data.subdata(in: Int(offset)..<(Int(offset) + size))
            }
        }
        try add("book_content_list_v2.json", JSONSerialization.data(withJSONObject: pages))
        for (name, data) in images.sorted(by: { $0.key < $1.key }) { try add("images/" + name, data) }
        let chunk = PdfChunk(index: index, startPage: start, endPage: start + pages.count - 1, data: Data())
        guard let data = zip.data else { throw MinerUError.invalidArchive }
        return MinerUChunkArchive(chunk: chunk, zipData: data)
    }

    func pipeline() throws -> String {
        func block(_ text: String, _ box: [Int] = [], type: String = "paragraph") -> Block {
            ["type": type, "bbox": box, "content": ["\(type)_content": text]]
        }
        func picture(_ color: String) -> Data {
            Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"><rect width="2" height="2" fill="\#(color)"/></svg>"#.utf8)
        }
        func image(_ name: String) -> Block {
            ["type": "image", "bbox": [150, 459, 800, 620], "content": ["image_source": ["path": "images/" + name]]]
        }
        let marker: Block = ["type": "paragraph", "content": ["paragraph_content": [
            ["type": "text", "content": "亚利桑那  "], ["type": "equation_inline", "content": "^{1}"],
            ["type": "text", "content": " 。"]
        ]]]
        let a = try archive(0, start: 0, pages: [
            [],
            [block("小王子", type: "title"), block("作者著")],
            [block(" 导读 "), block("开篇。", [115, 150, 825, 230]), block("背景。", [115, 260, 825, 340])],
            [block("小王子")],
            [block("开头的一段。", [136, 355, 847, 443]), image("page.svg"), block("一句话跨越", [115, 650, 825, 780]),
             block("Chapter 01", [665, 257, 844, 283], type: "page_header")]
        ], images: ["page.svg": picture("red")])
        let b = try archive(1, start: 5, pages: [
            [block("两个分片。", [145, 50, 855, 130]), block("后文。", [145, 150, 855, 210]),
             block("再一段。", [145, 230, 855, 290]), block("错位的整行。", [205, 320, 905, 380]),
             block("引文。", [200, 400, 800, 470]), block("“你拍拍手吧，”虚荣的人指点他说。", [220, 500, 780, 530]),
             block("「是吗？」", [255, 550, 745, 580]), marker],
            [block("Chapter 02", type: "title"), block("题辞", [215, 200, 725, 230]),
             image("page.svg"), image("page.svg"), image("shared.svg")],
            [block("版本和注释说明", type: "title"), block("1. 地名释义。"),
             ["type": "list", "content": ["list_items": ["2. 译名。", "参考资料"]]]],
            [block("作者简介。"), block("译者", [390, 200, 800, 230])]
        ], images: ["page.svg": picture("blue"), "shared.svg": picture("red")])
        let outlines = ["封面", "扉页", "导读", "小王子"].enumerated().map {
            PdfOutlineNode(title: $0.element, pageIndex: $0.offset, children: [])
        } + [PdfOutlineNode(title: "版本和注释说明", pageIndex: 7, children: [])]
        let info = PdfDocumentInfo(pageCount: 9, title: "小王子", author: nil, outlines: outlines, coverImageData: nil)
        let merged = try MinerUResultMerger.merge([b, a], sectionStarts: info.sectionStarts)
        let book = try PdfBookBuilder.build(info: info, merged: merged, fallbackTitle: "样书")
        let epub = try parseEpub(PdfEpubPackager.package(book))
        let toc = epub.model.toc
        let spine = epub.model.spine
        let bodies = try spine.map { String(decoding: try epub.fetcher.data(at: $0.path), as: UTF8.self) }
        func chapter(_ title: String) -> String {
            bodies.first { $0.contains("<h1>\(title)</h1>") } ?? ""
        }
        var failures: [String] = []
        func check(_ condition: Bool, _ label: String) {
            if !condition { failures.append(label) }
        }
        let opening = chapter("Chapter 01")
        let second = chapter("Chapter 02")
        let notes = chapter("版本和注释说明")
        check(merged.pages.first { $0.index == 4 }?.blocks.map(\.text) == ["Chapter 01", "开头的一段。", "", "一句话跨越两个分片。"],
              "header position")
        check(opening.contains("开头的一段。"), "opening")
        check(opening.contains("一句话跨越两个分片。"), "stitch")
        check(toc.map(\.title) == ["扉页", "导读", "小王子", "版本和注释说明"], "TOC")
        check(toc.first?.children.isEmpty == true && chapter("扉页").contains("小王子"), "title page")
        check(chapter("导读").contains(#/<h1>导读</h1>\s*<p>开篇。</p>/#), "duplicate title")
        let part = toc.first { $0.title == "小王子" }
        check(part?.children.map(\.title) == ["Chapter 01", "Chapter 02"] && part?.path == part?.children.first?.path &&
              chapter("小王子").isEmpty && spine.count == 5, "divider")
        check(opening.contains("<blockquote><p>引文。</p></blockquote>") && opening.contains("<p>错位的整行。</p>") &&
              !opening.contains("<blockquote><p>错位的整行。</p></blockquote>"), "blockquote")
        check(opening.contains("<p>“你拍拍手吧，”虚荣的人指点他说。</p>") && opening.contains("<p>「是吗？」</p>"), "dialogue")
        check(second.contains(#"<p class="pdf-align-center">题辞</p>"#), "center")
        check(notes.contains(#"<p class="pdf-align-right">译者</p>"#), "signature")
        let assets = epub.model.manifest.values.filter { $0.mediaType.hasPrefix("image/") }
        check(assets.count == 2, "image count")
        for asset in assets {
            let data = try epub.fetcher.data(at: asset.path)
            let name = (asset.path as NSString).lastPathComponent
            let references = [opening, second].map { $0.components(separatedBy: name).count - 1 }
            check((data == picture("red") && references == [1, 1]) ||
                  (data == picture("blue") && references == [0, 2]), "chunk images")
        }
        let afterNotes = notes.components(separatedBy: "</section>").last ?? ""
        check(notes.contains(#"<section epub:type="endnotes" role="doc-endnotes" class="pdf-notes"><ol>"#) &&
              notes.contains("译名。</li></ol></section>") && afterNotes.contains("<li>参考资料</li>") &&
              afterNotes.contains("作者简介。"), "note order")
        check(opening.contains("亚利桑那<a ") && opening.contains("<sup>1</sup></a>。"), "marker spacing")
        if let chapterPath = part?.children.first?.path, let notePath = toc.last?.path {
            let reference = (notePath as NSString).lastPathComponent + "#en-1"
            let backlink = (chapterPath as NSString).lastPathComponent + "#ref-en-1"
            check(opening.contains(#"id="ref-en-1""#) && opening.contains(#"epub:type="noteref""#) &&
                  opening.contains(#"href="\#(reference)""#) && notes.contains(#"id="en-1" epub:type="endnote""#) &&
                  notes.contains(#"epub:type="backlink""#) && notes.contains(#"href="\#(backlink)""#), "note links")
        } else {
            failures.append("missing note chapters")
        }
        return failures.isEmpty ? "passed" : failures.joined(separator: ", ")
    }
}
#endif
