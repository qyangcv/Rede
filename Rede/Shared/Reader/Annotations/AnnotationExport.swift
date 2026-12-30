import Foundation
import SwiftData
import UniformTypeIdentifiers

enum AnnotationExportError: LocalizedError {
    case empty(multiple: Bool)

    var errorDescription: String? {
        switch self {
        case .empty(false): "这本书还没有高亮与笔记"
        case .empty(true): "选中的书籍还没有高亮与笔记"
        }
    }
}

enum AnnotationExport {
    static let fileExtension = "md"
    static let contentType = UTType(filenameExtension: fileExtension, conformingTo: .plainText) ?? .plainText

    struct Document {
        private struct Heading: Equatable {
            let id: String
            let title: String
        }

        private static let maxHeadingDepth = 3

        let title: String
        let author: String
        let toc: [TOCItem]
        let annotations: [Annotation]
        let colorFilter: HighlightColor?
        let currentCoordinateVersion: String?
        let displayText: (String) -> String

        var count: Int {
            annotations.count
        }

        var isEmpty: Bool {
            annotations.isEmpty
        }

        var filename: String {
            let sanitized = title
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .components(separatedBy: .newlines)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let base = sanitized.isEmpty ? "笔记" : sanitized
            let suffix = colorFilter.map { " - 笔记（\($0.name)）" } ?? " - 笔记"
            return "\(base)\(suffix).\(AnnotationExport.fileExtension)"
        }

        init(
            title: String,
            author: String,
            toc: [TOCItem],
            annotations: [Annotation],
            colorFilter: HighlightColor?,
            currentCoordinateVersion: String? = nil,
            displayText: @escaping (String) -> String
        ) {
            self.title = title
            self.author = author
            self.toc = toc
            self.annotations = annotations
            self.colorFilter = colorFilter
            self.currentCoordinateVersion = currentCoordinateVersion
            self.displayText = displayText
        }

        init(
            book: Book,
            toc: [TOCItem],
            annotations: [Annotation],
            colorFilter: HighlightColor?,
            displayText: @escaping (String) -> String
        ) {
            self.init(
                title: displayText(book.name),
                author: displayText(book.displayAuthor),
                toc: toc,
                annotations: annotations,
                colorFilter: colorFilter,
                currentCoordinateVersion: book.file?.coordinateVersion,
                displayText: displayText
            )
        }

        init?(book: Book, in context: ModelContext) {
            let highlights = AnnotationStore(bookID: book.id, context: context)
                .annotations()
                .filter { $0.kind == .highlight }
            guard !highlights.isEmpty else { return nil }
            let conversion = book.chineseConversion
            let toc = (try? book.epub()).map {
                TOCIndex(model: $0.model).items(using: conversion)
            } ?? []
            self.init(
                book: book,
                toc: toc,
                annotations: highlights,
                colorFilter: nil,
                displayText: { conversion?.convert($0) ?? $0 }
            )
        }

        func markdown() -> String {
            var blocks: [String] = []
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                blocks.append("# \(trimmedTitle)")
            }
            let subtitle = headerMetadata().joined(separator: " · ")
            if !subtitle.isEmpty {
                blocks.append(subtitle)
            }

            let pathsByID = Dictionary(uniqueKeysWithValues: toc.map { item in
                let headings = item.path.compactMap { entry -> Heading? in
                    let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return nil }
                    return Heading(id: entry.id, title: title)
                }
                return (item.id, Array(headings.prefix(Self.maxHeadingDepth)))
            })

            let matched = currentCoordinateVersion == nil
                ? annotations
                : annotations.filter { $0.coordinateVersion == currentCoordinateVersion }
            let mismatched = currentCoordinateVersion == nil
                ? []
                : annotations.filter { $0.coordinateVersion != currentCoordinateVersion }

            var currentPath: [Heading] = []
            for annotation in matched {
                let targetPath = annotation.tocID.flatMap { pathsByID[$0] } ?? []
                if !targetPath.isEmpty {
                    var common = 0
                    while common < currentPath.count,
                          common < targetPath.count,
                          currentPath[common].id == targetPath[common].id {
                        common += 1
                    }
                    for index in common..<targetPath.count {
                        let prefix = String(repeating: "#", count: index + 2)
                        blocks.append("\(prefix) \(targetPath[index].title)")
                    }
                    currentPath = targetPath
                }

                let quote = AnnotationExport.quoteText(of: annotation, displayText: displayText)
                let renderedQuote = quote.isEmpty ? "（插图）" : quote
                blocks.append(AnnotationExport.blockquote(renderedQuote))

                let note = AnnotationExport.noteText(of: annotation)
                if !note.isEmpty {
                    blocks.append(note)
                }
            }

            if !mismatched.isEmpty {
                blocks.append("## 待重新定位")
                for annotation in mismatched {
                    let quote = AnnotationExport.quoteText(of: annotation, displayText: displayText)
                    let renderedQuote = quote.isEmpty ? "（插图）" : quote
                    blocks.append(AnnotationExport.blockquote(renderedQuote))

                    let note = AnnotationExport.noteText(of: annotation)
                    if !note.isEmpty {
                        blocks.append(note)
                    }
                }
            }
            return blocks.joined(separator: "\n\n")
        }

        func data() -> Data {
            let text = markdown()
            return Data((text.isEmpty ? text : text + "\n").utf8)
        }

        private func headerMetadata() -> [String] {
            var parts: [String] = []
            let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAuthor.isEmpty {
                parts.append("作者：\(trimmedAuthor)")
            }
            if let colorFilter {
                parts.append("筛选：\(colorFilter.name)")
            }
            return parts
        }
    }

    static func quoteText(of annotation: Annotation, displayText: (String) -> String) -> String {
        normalizeLineEndings(displayText(annotation.text)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func noteText(of annotation: Annotation) -> String {
        normalizeLineEndings(annotation.note).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func singleMarkdown(of annotation: Annotation, displayText: (String) -> String) -> String {
        let quote = quoteText(of: annotation, displayText: displayText)
        let renderedQuote = quote.isEmpty ? "（插图）" : quote
        let note = noteText(of: annotation)
        guard !note.isEmpty else {
            return blockquote(renderedQuote)
        }
        return "\(blockquote(renderedQuote))\n\n\(note)"
    }

    fileprivate static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    fileprivate static func blockquote(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
    }
}

extension ReaderSession {
    func exportDocument(
        annotations: [Annotation]? = nil,
        colorFilter: HighlightColor? = nil
    ) -> AnnotationExport.Document? {
        guard let book else { return nil }
        let allHighlights = highlights + mismatchedAnnotations.filter { $0.kind == .highlight }
        let resolved = annotations ?? (colorFilter.map { filter in
            allHighlights.filter { $0.highlightColor == filter }
        } ?? allHighlights)
        return AnnotationExport.Document(
            book: book,
            toc: toc,
            annotations: resolved,
            colorFilter: colorFilter,
            displayText: displayText
        )
    }
}

struct AnnotationFileExport {
    let folder: URL
    private var writtenNames: Set<String> = []

    init(folder: URL) {
        self.folder = folder
    }

    @discardableResult
    mutating func write(_ data: Data, named name: String) throws -> URL {
        let nsName = name as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        var number = 1
        while true {
            let candidate: String
            if number == 1 {
                candidate = name
            } else if ext.isEmpty {
                candidate = "\(stem) (\(number))"
            } else {
                candidate = "\(stem) (\(number)).\(ext)"
            }
            number += 1
            let key = candidate.lowercased()
            guard !writtenNames.contains(key) else { continue }
            let target = folder.appending(component: candidate)
            do {
                try data.write(to: target, options: .withoutOverwriting)
                writtenNames.insert(key)
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
    }
}
