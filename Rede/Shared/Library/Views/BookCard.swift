import SwiftUI

struct BookCard: View {
    let book: Book
    var isSelected = false
    var showsFavorite = true

    #if os(macOS)
    var cardSize: LibraryCardSize = .medium
    private var titleFont: Font { cardSize.titleFont }
    private var detailFont: Font { cardSize.detailFont }
    private var favoriteFont: Font { cardSize.favoriteFont }
    #else
    private var titleFont: Font { .footnote }
    private var detailFont: Font { .caption2 }
    private var favoriteFont: Font { .system(size: UIDevice.current.userInterfaceIdiom == .pad ? 16 : 14) }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCover(book: book)
                .overlay(alignment: .topTrailing) {
                    if showsFavorite && book.isFavorite {
                        Image(systemName: "star.fill")
                            .font(favoriteFont)
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(.yellow)
                            .padding(6)
                            .accessibilityLabel("已收藏")
                    }
                }

            Text(book.name)
                .font(titleFont)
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
            .font(detailFont)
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
