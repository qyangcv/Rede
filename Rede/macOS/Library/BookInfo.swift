import SwiftUI
import SwiftData

struct BookInfoEditor: View {
    let book: Book
    let onSave: () -> Void

    @State private var name: String
    @State private var author: String
    @Environment(\.dismiss) private var dismiss

    init(book: Book, onSave: @escaping () -> Void) {
        self.book = book
        self.onSave = onSave
        _name = State(initialValue: book.name)
        _author = State(initialValue: book.displayAuthor)
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 16) {
            Form {
                TextField("书名", text: $name)
                    .focusEffectDisabled()
                TextField("作者", text: $author)
                    .focusEffectDisabled()
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    book.name = trimmed(name)
                    if trimmed(author) != book.displayAuthor { book.author = trimmed(author) }
                    onSave()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed(name).isEmpty)
            }
        }
        .padding()
        .frame(width: 360)
    }
}

struct BookInfoView: View {
    let book: Book
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var details: BookDetails?

    var body: some View {
        let sections = BookDetails.sections(for: book, details: details)
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    if index > 0 {
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(section.fields) { field in
                            Text(field.label + "：" + field.value)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            Button("确认") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(width: 360)
        .task {
            details = BookDetails(book: book, in: modelContext)
        }
    }
}
