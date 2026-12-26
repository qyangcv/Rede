import Foundation
import ZIPFoundation

nonisolated enum PdfEpubPackager {
    static func package(_ book: PdfBuiltBook) throws -> Data {
        guard !book.chapters.isEmpty else { throw LibraryError.emptyContent }
        let writer = try EpubArchiveWriter()
        let uid = "urn:uuid:\(UUID().uuidString)"
        func xml(_ file: String, _ source: String) throws {
            let text = source.replacing(/[\u{0}-\u{8}\u{B}\u{C}\u{E}-\u{1F}\u{FFFE}\u{FFFF}]/, with: "")
            let data = Data(text.utf8)
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            guard parser.parse(), parser.parserError == nil else { throw MinerUError.invalidResponse }
            try writer.add("OEBPS/" + file, data: data)
        }
        var imageSources = Set<String>()
        for chapter in book.chapters {
            try Task.checkCancellation()
            for match in chapter.body.matches(of: /<img\b[^>]*?\ssrc="([^"]+)"/) {
                imageSources.insert(String(match.1))
            }
        }
        let images = book.images.filter { imageSources.contains($0.path) || imageSources.contains(escapeXML($0.path)) }
        try xml("content.opf", opf(book, uid: uid, images: images))
        try xml("nav.xhtml", xhtml(title: "目录", body: #"<nav epub:type="toc" id="toc"><h1>目录</h1>\#(nav(book.toc))</nav>"#))
        try xml("toc.ncx", ncx(book, uid: uid))
        try writer.add("OEBPS/styles/pdf.css", data: Data(css.utf8))
        for (index, chapter) in book.chapters.enumerated() {
            try Task.checkCancellation()
            try xml("chapter_\(index).xhtml", xhtml(title: chapter.title, body: chapter.body))
        }
        if let cover = book.cover { try writer.add("OEBPS/cover.jpg", data: cover, compression: .none) }
        for image in images {
            try Task.checkCancellation()
            try writer.add("OEBPS/" + image.path, data: image.data, compression: .none)
        }
        guard let data = writer.data else { throw LibraryError.emptyContent }
        return data
    }

    private static func opf(_ book: PdfBuiltBook, uid: String, images: [PdfImageAsset]) -> String {
        let modified = Date.now.ISO8601Format()
        let author = book.author.isEmpty ? "" : "<dc:creator>\(escapeXML(book.author))</dc:creator>"
        let cover = book.cover == nil ? "" : #"<meta name="cover" content="cover-image"/>"#
        var items = [
            #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            #"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#,
            #"<item id="css" href="styles/pdf.css" media-type="text/css"/>"#
        ]
        if book.cover != nil {
            items.append(#"<item id="cover-image" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>"#)
        }
        for (i, image) in images.enumerated() {
            items.append(#"<item id="image-\#(i)" href="\#(escapeXML(image.path))" media-type="\#(escapeXML(image.mediaType))"/>"#)
        }
        var spine: [String] = []
        for i in book.chapters.indices {
            items.append(#"<item id="c\#(i)" href="chapter_\#(i).xhtml" media-type="application/xhtml+xml"/>"#)
            spine.append(#"<itemref idref="c\#(i)"/>"#)
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">\(uid)</dc:identifier>
            <dc:title>\(escapeXML(book.title))</dc:title>
            <dc:language>zh</dc:language>
            \(author)
            \(cover)
            <meta property="dcterms:modified">\(modified)</meta>
          </metadata>
          <manifest>\(items.joined(separator: "\n"))</manifest>
          <spine toc="ncx">\(spine.joined())</spine>
        </package>
        """
    }

    private static func xhtml(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh" lang="zh">
          <head>
            <title>\(escapeXML(title))</title>
            <link rel="stylesheet" type="text/css" href="styles/pdf.css"/>
          </head>
          <body>\(body)</body>
        </html>
        """
    }

    private static func nav(_ nodes: [PdfTocNode]) -> String {
        guard !nodes.isEmpty else { return "" }
        let list = nodes.map { node in
            #"<li><a href="\#(escapeXML(node.href))">\#(escapeXML(node.title))</a>\#(nav(node.children))</li>"#
        }
        return "<ol>" + list.joined() + "</ol>"
    }

    private static func ncx(_ book: PdfBuiltBook, uid: String) -> String {
        var depth = 0
        var serial = 0
        var order = 0
        var previous: String?
        func points(_ nodes: [PdfTocNode], level: Int) -> String {
            nodes.map { node in
                depth = max(depth, level)
                serial += 1
                if previous != node.href { order += 1 }
                previous = node.href
                return """
                <navPoint id="point-\(serial)" playOrder="\(order)">
                  <navLabel><text>\(escapeXML(node.title))</text></navLabel>
                  <content src="\(escapeXML(node.href))"/>
                  \(points(node.children, level: level + 1))
                </navPoint>
                """
            }.joined()
        }
        let map = points(book.toc, level: 1)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head>
            <meta name="dtb:uid" content="\(uid)"/>
            <meta name="dtb:depth" content="\(depth)"/>
            <meta name="dtb:totalPageCount" content="0"/>
            <meta name="dtb:maxPageNumber" content="0"/>
          </head>
          <docTitle><text>\(escapeXML(book.title))</text></docTitle>
          <navMap>\(map)</navMap>
        </ncx>
        """
    }

    private static let css = """
    body { margin: 0; }
    p { margin: .45em 0; text-indent: 2em; }
    h1, h2, h3 { text-indent: 0; line-height: 1.45; break-after: avoid; }
    h1 { margin: 1.8em 0 1.3em; text-align: center; font-size: 1.45em; }
    h2 { margin: 1.45em 0 .85em; text-align: start; font-size: 1.2em; }
    h3 { margin: 1.15em 0 .6em; text-align: start; font-size: 1.06em; }
    blockquote { margin: 1.2em .5em 1.2em 1.5em; padding-inline-start: 1em; border-inline-start: .14em solid; --pdf-border-color: color-mix(in srgb, currentColor 28%, transparent); }
    blockquote p, aside p, figure p, .pdf-align-right, .pdf-align-center, .pdf-meta p, .pdf-verse { text-indent: 0; }
    .pdf-meta p { margin: .35em 0; line-height: 1.6; }
    .pdf-verse { margin: 1em 0 1em 2em; line-height: 1.75; }
    .pdf-align-right { text-align: right; }
    .pdf-align-center { text-align: center; }
    .pdf-figure, .pdf-table { margin: 1.5em auto; text-align: center; max-width: 100%; }
    .pdf-figure { break-inside: avoid; }
    img { max-width: 100%; max-height: 82vh; height: auto; object-fit: contain; }
    figcaption { margin-top: .55em; font-size: .88em; line-height: 1.5; opacity: .78; }
    .pdf-table table { border-collapse: collapse; margin: auto; max-width: 100%; font-size: .9em; line-height: 1.45; overflow-wrap: anywhere; }
    .pdf-table td, .pdf-table th { padding: .35em .55em; border: thin solid; --pdf-border-color: color-mix(in srgb, currentColor 25%, transparent); }
    .pdf-equation { font-family: math, serif; white-space: pre-wrap; overflow-wrap: anywhere; }
    div.pdf-equation { margin: 1em 0; text-align: center; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    .pdf-noteref { text-decoration: none; line-height: 0; }
    .pdf-noteref sup, sup { font-size: .74em; line-height: 0; vertical-align: super; }
    .pdf-notes { margin-top: 2em; padding-top: .75em; border-top: thin solid; font-size: .88em; --pdf-border-color: color-mix(in srgb, currentColor 22%, transparent); }
    .pdf-notes ol { list-style: none; padding: 0; margin: 0; }
    .pdf-notes li { margin: .65em 0; line-height: 1.6; text-indent: 0; }
    .pdf-return::after { content: ' ↩'; }
    :root body :is(blockquote, .pdf-table td, .pdf-table th, .pdf-notes) { border-color: var(--pdf-border-color) !important; }
    """
}
