import SwiftUI

enum LibraryCardSize: String, CaseIterable, Identifiable, Codable {
    case small, medium, large

    var id: Self { self }

    var name: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    var cardWidth: CGFloat {
        switch self {
        case .small: 120
        case .medium: 150
        case .large: 180
        }
    }

    var minSpacing: CGFloat {
        switch self {
        case .small: 20
        case .medium: 24
        case .large: 28
        }
    }

    var rowSpacing: CGFloat {
        switch self {
        case .small: 24
        case .medium: 28
        case .large: 32
        }
    }

    var titleFont: Font {
        switch self {
        case .small: .system(size: 12)
        case .medium: .system(size: 13)
        case .large: .system(size: 14)
        }
    }

    var detailFont: Font {
        switch self {
        case .small: .system(size: 11)
        case .medium: .system(size: 12)
        case .large: .system(size: 13)
        }
    }

    var favoriteFont: Font {
        switch self {
        case .small: .system(size: 14)
        case .medium: .system(size: 16)
        case .large: .system(size: 18)
        }
    }
}

struct BookGrid<Menu: View>: View {
    let section: LibrarySection?
    let books: [Book]
    let cardSize: LibraryCardSize
    @Binding var selection: Set<Book.ID>
    @Binding var anchor: Book.ID?
    let open: (Book) -> Void
    @ViewBuilder var menu: (Book) -> Menu
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let grid = Self.layout(width: proxy.size.width, cardWidth: cardSize.cardWidth, minSpacing: cardSize.minSpacing)
            ScrollView {
                LazyVGrid(columns: grid.columns, spacing: cardSize.rowSpacing) {
                    ForEach(books) { book in
                        BookCard(book: book, isSelected: selection.contains(book.id), cardSize: cardSize)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("library.book.\(book.name)")
                            .onTapGesture(count: 2) { open(book) }
                            .simultaneousGesture(TapGesture().onEnded { click(book) })
                            .contextMenu { menu(book) }
                    }
                }
                .padding(.horizontal, grid.spacing)
                .padding(.vertical, cardSize.rowSpacing)
                .frame(minHeight: proxy.size.height, alignment: .top)
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { selection = [] }
                }
            }
            .id(section)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onCommand(#selector(NSResponder.selectAll(_:))) { selection = Set(books.map(\.id)) }
            .onExitCommand { selection = [] }
            .onAppear { focused = true }
        }
    }

    private func click(_ book: Book) {
        focused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.remove(book.id) == nil { selection.insert(book.id) }
            anchor = book.id
        } else if flags.contains(.shift), let anchor {
            guard let a = books.firstIndex(where: { $0.id == anchor }),
                  let b = books.firstIndex(where: { $0.id == book.id }) else { return }
            selection = Set(books[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [book.id]
            anchor = book.id
        }
    }

    private static func layout(width: CGFloat, cardWidth: CGFloat,
                               minSpacing: CGFloat) -> (columns: [GridItem], spacing: CGFloat) {
        let n = max(1, Int((width - minSpacing) / (cardWidth + minSpacing)))
        let spacing = (width - CGFloat(n) * cardWidth) / CGFloat(n + 1)
        let column = GridItem(.fixed(cardWidth), spacing: spacing, alignment: .top)
        return (columns: Array(repeating: column, count: n), spacing: spacing)
    }
}
