import Foundation
import SwiftData

extension ReaderSession {
    func quoteFromSelection() async -> AIQuoteAnchor? {
        guard let reader else { return nil }
        guard let selection = await reader.takeSelection(), self.reader === reader else { return nil }
        let title = reader.tocItem(chapter: selection.chapter, offset: selection.start, anchors: selection.anchors)?.entry.title
        return AIQuoteAnchor(
            text: displayText(selection.text),
            chapter: selection.chapter,
            start: selection.start,
            end: selection.end,
            chapterTitle: title
        )
    }

    func quoteFromHighlight(id: String) -> AIQuoteAnchor? {
        guard let annotation = annotation(id: id) else { return nil }
        let title = toc.first { $0.id == annotation.tocID }?.entry.title
            ?? chapterTitle(chapter: annotation.chapter, offset: annotation.start)
        return AIQuoteAnchor(
            text: displayText(annotation.text),
            chapter: annotation.chapter,
            start: annotation.start,
            end: annotation.end,
            chapterTitle: title
        )
    }

    func aiBookSnapshot() -> AIBookSnapshot? {
        guard let book, let reader, let data = try? book.epubData() else { return nil }
        let spine = reader.book.model.spine
        let tocEntries: [AIBookSnapshot.TOCEntry] = toc.map { item in
            AIBookSnapshot.TOCEntry(
                title: item.entry.title,
                depth: item.depth,
                chapterIndex: reader.spineIndex[item.entry.path],
                fragment: item.entry.fragment
            )
        }
        let breadcrumb = chapter?.path.map(\.title).joined(separator: " > ")
        let annotationItems = annotations.compactMap { item -> AIBookSnapshot.AnnotationItem? in
            guard let kind = item.kind else { return nil }
            return AIBookSnapshot.AnnotationItem(
                kind: kind.rawValue,
                chapter: item.chapter,
                start: item.start,
                end: item.end,
                text: displayText(item.text),
                note: item.note
            )
        }
        let essayItems: [AIBookSnapshot.EssayItem]
        if Settings.shared.essayEnabled, let context = book.modelContext {
            let bookID = book.id
            let descriptor = FetchDescriptor<Essay>(
                predicate: #Predicate { $0.bookID == bookID },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.created, order: .reverse)]
            )
            let essays = (try? context.fetch(descriptor)) ?? []
            essayItems = essays.compactMap { item in
                guard !item.text.allSatisfy(\.isWhitespace) else { return nil }
                return AIBookSnapshot.EssayItem(
                    id: item.id,
                    title: item.title,
                    text: item.text,
                    created: item.created,
                    updated: item.lastUpdated
                )
            }
        } else {
            essayItems = []
        }
        return AIBookSnapshot(
            bookID: book.id,
            title: displayText(book.name),
            author: displayText(book.author),
            toc: tocEntries,
            currentBreadcrumb: breadcrumb,
            currentChapter: position?.chapter,
            currentOffset: position?.offset,
            progressText: book.progressText,
            epubData: data,
            spine: spine,
            tocAnchors: reader.tocAnchors,
            conversion: chineseConversion,
            annotations: annotationItems,
            essays: essayItems
        )
    }
}
