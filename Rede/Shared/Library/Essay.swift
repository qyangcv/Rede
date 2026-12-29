import Foundation
import SwiftData

@Model
final class Essay {
    var id: String = UUID().uuidString
    var bookID: String = ""
    var text: String = ""
    var created: Date = Date.now
    var updated: Date = Date.now
    var updatedAt: Date?

    init(bookID: String, text: String) {
        let now = Date.now
        self.bookID = bookID
        self.text = text
        self.created = now
        self.updated = now
        self.updatedAt = now
    }

    var lastUpdated: Date {
        updatedAt ?? created
    }

    var title: String {
        Essay.title(of: text)
    }

    static func title(of text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }
}
