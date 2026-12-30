import Foundation
import SwiftData
import os

@Model
final class Annotation {
    enum Kind: String {
        case bookmark
        case highlight
    }

    var id: String = UUID().uuidString
    var bookID: String = ""
    var kindRaw: String = Kind.highlight.rawValue
    var chapter: Int = 0
    var start: Int = 0
    var end: Int = 0
    var text: String = ""
    var note: String = ""
    var created: Date = Date.now
    var tocID: String?
    var colorRaw: String = HighlightColor.yellow.rawValue
    var coordinateVersion: String?

    init(bookID: String, kind: Kind, chapter: Int, start: Int, end: Int, text: String, tocID: String?,
         color: HighlightColor = .yellow, coordinateVersion: String? = nil) {
        self.bookID = bookID
        self.kindRaw = kind.rawValue
        self.chapter = chapter
        self.start = start
        self.end = end
        self.text = text
        self.tocID = tocID
        self.colorRaw = color.rawValue
        self.coordinateVersion = coordinateVersion
    }

    var kind: Kind? { Kind(rawValue: kindRaw) }
    var highlightColor: HighlightColor { HighlightColor(rawValue: colorRaw) ?? .yellow }
}

struct AnnotationMark: Equatable {
    let id: String
    let kind: Annotation.Kind
    let chapter: Int
    let start: Int
    let end: Int
    let hasNote: Bool
    let color: HighlightColor

    init?(_ annotation: Annotation) {
        guard let kind = annotation.kind else { return nil }
        id = annotation.id
        self.kind = kind
        chapter = annotation.chapter
        start = annotation.start
        end = annotation.end
        hasNote = !annotation.note.isEmpty
        color = annotation.highlightColor
    }

    var jsObject: [String: Any] {
        [
            "id": id,
            "kind": kind.rawValue,
            "chapter": chapter,
            "start": start,
            "end": end,
            "note": hasNote,
            "color": color.rawValue,
        ]
    }
}

struct TextSelection: Decodable {
    struct Merge: Decodable {
        let id: String
        let start: Int
        let end: Int
        let text: String
    }

    let chapter: Int
    let start: Int
    let end: Int
    let text: String
    let plainText: String
    let rect: WebRect
    let anchors: [String: Int]
    let merge: Merge?
}

final class AnnotationStore {
    private static let log = Logger(subsystem: "Rede", category: "Annotation")

    private let bookID: String
    private let coordinateVersion: String?
    private let context: ModelContext

    init(bookID: String, coordinateVersion: String? = nil, context: ModelContext) {
        self.bookID = bookID
        self.coordinateVersion = coordinateVersion
        self.context = context
    }

    func annotations() -> [Annotation] {
        let id = bookID
        let descriptor = FetchDescriptor<Annotation>(
            predicate: #Predicate { $0.bookID == id },
            sortBy: [SortDescriptor(\.chapter), SortDescriptor(\.start)])
        do {
            return try context.fetch(descriptor)
        } catch {
            Self.log.error("读取标注失败：\(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func addBookmark(chapter: Int, offset: Int, text: String, tocID: String?) {
        context.insert(Annotation(bookID: bookID, kind: .bookmark, chapter: chapter,
                                  start: offset, end: offset, text: text, tocID: tocID,
                                  coordinateVersion: coordinateVersion))
        save()
    }

    func addHighlight(_ selection: TextSelection, color: HighlightColor, tocID: String?) -> Annotation {
        if let merge = selection.merge,
           let existing = annotations().first(where: {
               $0.id == merge.id && $0.kind == .highlight && $0.chapter == selection.chapter &&
               $0.start == merge.start && $0.end == merge.end && $0.highlightColor == color &&
               $0.coordinateVersion == coordinateVersion
           }) {
            if selection.start < existing.start {
                existing.start = selection.start
                existing.tocID = tocID
            }
            existing.end = max(existing.end, selection.end)
            existing.text = merge.text
            save()
            return existing
        }

        let annotation = Annotation(bookID: bookID, kind: .highlight, chapter: selection.chapter,
                                    start: selection.start, end: selection.end, text: selection.text,
                                    tocID: tocID, color: color, coordinateVersion: coordinateVersion)
        context.insert(annotation)
        save()
        return annotation
    }

    func setColor(_ color: HighlightColor, of annotation: Annotation) {
        guard annotation.colorRaw != color.rawValue else { return }
        annotation.colorRaw = color.rawValue
        save()
    }

    func setNote(_ note: String, of annotation: Annotation) {
        guard annotation.note != note else { return }
        annotation.note = note
        save()
    }

    func delete(ids: [String]) {
        for annotation in annotations() where ids.contains(annotation.id) {
            context.delete(annotation)
        }
        save()
    }

    private func save() {
        do {
            try context.save()
        } catch {
            Self.log.error("保存标注失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
