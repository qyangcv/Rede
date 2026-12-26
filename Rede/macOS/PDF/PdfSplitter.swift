import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

nonisolated struct PdfOutlineNode: Sendable {
    let title: String
    let pageIndex: Int?
    let children: [PdfOutlineNode]
}

nonisolated struct PdfDocumentInfo: Sendable {
    let pageCount: Int
    let title: String?
    let author: String?
    let outlines: [PdfOutlineNode]
    let coverImageData: Data?
}

nonisolated struct PdfChunk: Sendable {
    let index: Int
    let startPage: Int
    let endPage: Int
    let data: Data

    var pageCount: Int { endPage - startPage + 1 }
    var fileName: String { "chunk_\(index).pdf" }
    var dataID: String { "chunk_\(index)_\(startPage)_\(endPage)" }
}

nonisolated enum PdfSplitter {
    static var defaultMaxPagesPerChunk: Int { PdfConversionSpeed.current.maxPagesPerChunk }
    static var defaultMaxBytesPerChunk: Int { PdfConversionSpeed.current.maxBytesPerChunk }

    private enum SplitError: LocalizedError {
        case invalidDocument
        case locked
        case invalidLimits
        case serialization
        case oversizedPage(Int)

        var errorDescription: String? {
            switch self {
            case .invalidDocument: "PDF 损坏或没有可读取的页面"
            case .locked: "请先解锁 PDF 再导入"
            case .invalidLimits: "每个分片的页数和大小上限必须大于零"
            case .serialization: "无法生成 PDF 分片"
            case .oversizedPage(let page): "PDF 第 \(page) 页单独拆分后仍超过大小上限"
            }
        }
    }

    static func inspect(_ data: Data) throws -> PdfDocumentInfo {
        try inspect(open(data))
    }

    static func split(
        _ data: Data,
        maxPagesPerChunk: Int = defaultMaxPagesPerChunk,
        maxBytesPerChunk: Int = defaultMaxBytesPerChunk
    ) throws -> (info: PdfDocumentInfo, chunks: [PdfChunk]) {
        guard maxPagesPerChunk > 0, maxBytesPerChunk > 0 else { throw SplitError.invalidLimits }
        let document = try open(data)
        let info = inspect(document)
        let chunks = try split(document, data: data, maxPagesPerChunk: maxPagesPerChunk, maxBytesPerChunk: maxBytesPerChunk)
        return (info, chunks)
    }

    static func split(
        _ document: PDFDocument, data: Data, maxPagesPerChunk: Int, maxBytesPerChunk: Int
    ) throws -> [PdfChunk] {
        guard maxPagesPerChunk > 0, maxBytesPerChunk > 0 else { throw SplitError.invalidLimits }
        let pageCount = document.pageCount
        if pageCount <= maxPagesPerChunk, data.count <= maxBytesPerChunk {
            return [PdfChunk(index: 0, startPage: 0, endPage: pageCount - 1, data: data)]
        }

        var chunks: [PdfChunk] = []
        var start = 0
        while start < pageCount {
            var count = min(maxPagesPerChunk, pageCount - start)
            while true {
                let bytes = try autoreleasepool {
                    try serialize(document, pages: start..<(start + count))
                }
                if bytes.count <= maxBytesPerChunk {
                    chunks.append(PdfChunk(index: chunks.count, startPage: start, endPage: start + count - 1, data: bytes))
                    start += count
                    break
                }
                guard count > 1 else { throw SplitError.oversizedPage(start + 1) }
                count /= 2
            }
        }
        return chunks
    }

    static func open(_ data: Data) throws -> PDFDocument {
        try Task.checkCancellation()
        guard let document = PDFDocument(data: data) else { throw SplitError.invalidDocument }
        guard !document.isLocked else { throw SplitError.locked }
        guard document.pageCount > 0 else { throw SplitError.invalidDocument }
        return document
    }

    private static func serialize(_ document: PDFDocument, pages: Range<Int>) throws -> Data {
        let part = PDFDocument()
        for index in pages {
            try Task.checkCancellation()
            guard let page = document.page(at: index)?.copy() as? PDFPage else { throw SplitError.serialization }
            part.insert(page, at: part.pageCount)
        }
        guard let data = part.dataRepresentation(), !data.isEmpty else { throw SplitError.serialization }
        return data
    }

    static func inspect(_ document: PDFDocument) -> PdfDocumentInfo {
        let attributes = document.documentAttributes
        func attribute(_ key: PDFDocumentAttribute) -> String? {
            guard let value = attributes?[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return PdfDocumentInfo(
            pageCount: document.pageCount,
            title: attribute(.titleAttribute),
            author: attribute(.authorAttribute),
            outlines: outlines(of: document.outlineRoot, in: document),
            coverImageData: document.page(at: 0).flatMap(cover)
        )
    }

    private static func outlines(of parent: PDFOutline?, in document: PDFDocument) -> [PdfOutlineNode] {
        guard let parent else { return [] }
        return (0..<parent.numberOfChildren).compactMap { index in
            guard let child = parent.child(at: index) else { return nil }
            let pageIndex = child.destination?.page.flatMap { page -> Int? in
                let index = document.index(for: page)
                return (0..<document.pageCount).contains(index) ? index : nil
            }
            return PdfOutlineNode(
                title: child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                pageIndex: pageIndex,
                children: outlines(of: child, in: document)
            )
        }
    }

    private static func cover(_ page: PDFPage) -> Data? {
        guard let ref = page.pageRef else { return nil }
        let bounds = ref.getBoxRect(.cropBox)
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
        let rotated = ref.rotationAngle % 180 != 0
        let pageWidth = rotated ? bounds.height : bounds.width
        let pageHeight = rotated ? bounds.width : bounds.height
        let scale = 1200 / max(pageWidth, pageHeight)
        let width = max(1, Int((pageWidth * scale).rounded()))
        let height = max(1, Int((pageHeight * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(canvas)
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.concatenate(ref.getDrawingTransform(
            .cropBox,
            rect: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight),
            rotate: 0,
            preserveAspectRatio: true
        ))
        context.drawPDFPage(ref)

        guard let rendered = context.makeImage(),
              let raw = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let analysis = analyzeCover(raw, width: width, height: height)
        guard analysis.isGraphicCover else { return nil }
        let finalImage: CGImage
        if let trimRect = analysis.trimRect, let cropped = rendered.cropping(to: trimRect) {
            finalImage = cropped
        } else {
            finalImage = rendered
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, finalImage, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func analyzeCover(_ data: UnsafePointer<UInt8>, width: Int, height: Int) -> (isGraphicCover: Bool, trimRect: CGRect?) {
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        var nonWhite = 0
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width {
                let offset = row + x * 4
                if data[offset] < 242 || data[offset + 1] < 242 || data[offset + 2] < 242 {
                    nonWhite += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard nonWhite > 0, maxX >= minX, maxY >= minY else { return (false, nil) }
        let total = Double(width * height)
        let boxWidth = maxX - minX + 1
        let boxHeight = maxY - minY + 1
        let areaRatio = Double(boxWidth * boxHeight) / total
        let inkRatio = Double(nonWhite) / total
        guard areaRatio >= 0.25 || inkRatio >= 0.05 else { return (false, nil) }
        let hasMargin = minX >= 4 || minY >= 4 || maxX <= width - 5 || maxY <= height - 5
        let validTrim = hasMargin && boxWidth >= width / 2 && boxHeight >= height / 2
        let trimRect = validTrim ? CGRect(x: minX, y: minY, width: boxWidth, height: boxHeight) : nil
        return (true, trimRect)
    }
}
