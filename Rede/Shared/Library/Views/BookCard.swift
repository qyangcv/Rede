import SwiftUI

struct BookCard: View {
    let book: Book
    var isSelected = false
    var showsFavorite = true

    #if os(macOS)
    private static let titleFont = Font.callout
    private static let detailFont = Font.caption
    private static let favoriteFont = Font.system(size: 16)
    #else
    private static let titleFont = Font.footnote
    private static let detailFont = Font.caption2
    private static let favoriteFont = Font.system(size: 14)
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCover(book: book)
                .overlay(alignment: .topTrailing) {
                    if showsFavorite && book.isFavorite {
                        Image(systemName: "star.fill")
                            .font(Self.favoriteFont)
                            .foregroundStyle(.yellow)
                            .padding(6)
                            .accessibilityLabel("已收藏")
                    }
                }

            Text(book.name)
                .font(Self.titleFont)
                .lineLimit(1)
                .help(book.name)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(book.displayAuthor)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let text = book.progressText {
                    Text(text)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .font(Self.detailFont)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary)
                .padding(-8)
                .opacity(isSelected ? 1 : 0)
        }
    }
}
