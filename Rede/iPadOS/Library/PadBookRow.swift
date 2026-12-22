import SwiftUI

struct PadBookRow: View {
    enum Content {
        case header
        case book(Book)
    }

    let content: Content
    let shelfWidth: CGFloat
    let isSelecting: Bool
    var selected = false

    @ScaledMetric private var singleLineWidth: CGFloat = 540
    @ScaledMetric(relativeTo: .subheadline) private var progressWidth: CGFloat = 68

    var body: some View {
        switch content {
        case .header:
            if shelfWidth >= singleLineWidth {
                HStack(spacing: 12) {
                    if isSelecting { BookSelectionMark(selected: false).hidden() }
                    columns(title: "书名", author: "作者", category: "分类", progress: "进度")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.secondary)
                }
            }
        case .book(let book):
            HStack(spacing: 12) {
                if isSelecting { BookSelectionMark(selected: selected) }
                if shelfWidth >= singleLineWidth {
                    columns(title: book.name, author: book.displayAuthor,
                            category: book.category?.name ?? "", progress: book.progressText ?? "")
                } else {
                    compactRow(book)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
    }

    private func columns(title: String, author: String, category: String, progress: String) -> some View {
        HStack(spacing: 16) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(author)
                .foregroundStyle(Color.secondary)
                .frame(width: shelfWidth * 0.22, alignment: .leading)
            Text(category)
                .foregroundStyle(Color.secondary)
                .frame(width: shelfWidth * 0.15, alignment: .leading)
            progressLabel(progress)
        }
        .lineLimit(1)
    }

    private func compactRow(_ book: Book) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                HStack(spacing: 12) {
                    Text(book.displayAuthor)
                    if let category = book.category { Text(category.name) }
                }
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            progressLabel(book.progressText ?? "")
        }
        .lineLimit(1)
    }

    private func progressLabel(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(Color.secondary)
            .frame(width: progressWidth, alignment: .trailing)
    }
}
