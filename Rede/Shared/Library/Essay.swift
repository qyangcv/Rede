import Foundation
import SwiftData

@Model
final class Essay {
    var id: String = UUID().uuidString
    var bookID: String = ""
    var text: String = ""
    var created: Date = Date.now
    var updated: Date = Date.now

    init(bookID: String, text: String) {
        self.bookID = bookID
        self.text = text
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
