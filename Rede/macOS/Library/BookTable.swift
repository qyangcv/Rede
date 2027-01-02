import Observation
import SwiftUI

struct BookTable<Menu: View>: View {
    let section: LibrarySection?
    let books: [Book]
    let readingTimes: [Book.ID: Duration]
    @Binding var sorting: LibrarySorting
    @Binding var selection: Set<Book.ID>
    let open: (Book) -> Void
    let toggleFavorite: (Book) -> Void
    @ViewBuilder let menu: (Set<Book.ID>) -> Menu

    @AppStorage("BookTableColumns") private var columns = TableColumnCustomization<Book>()
    @State private var hover = TableHover()

    private var sortOrder: Binding<[BookComparator]> {
        Binding {
            [BookComparator(key: sorting.key, order: sorting.order, readingTimes: readingTimes)]
        } set: {
            guard let first = $0.first else { return }
            sorting = LibrarySorting(key: first.key, order: first.order)
        }
    }

    private func comparator(_ key: LibrarySort) -> BookComparator {
        BookComparator(key: key, order: key.defaultOrder, readingTimes: readingTimes)
    }

    private func columnTitle(_ key: LibrarySort) -> Text {
        Text(key.name)
            .foregroundStyle(sorting.key == key ? .primary : .secondary)
    }

    var body: some View {
        Table(books, selection: $selection, sortOrder: sortOrder, columnCustomization: $columns) {
            TableColumn(columnTitle(.title), sortUsing: comparator(.title)) { book in
                Text(book.name).help(book.name)
            }
            .width(min: 160, ideal: 280)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn(columnTitle(.author), sortUsing: comparator(.author)) { book in
                Text(book.displayAuthor)
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 140)
            .customizationID("author")

            TableColumn(columnTitle(.category), sortUsing: comparator(.category)) { book in
                if let name = book.category?.name {
                    Text(name)
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 60, ideal: 100)
            .customizationID("category")

            TableColumn(columnTitle(.wordCount), sortUsing: comparator(.wordCount)) { book in
                if let count = book.wordCount {
                    Text(count.formatted())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .width(min: 60, ideal: 80)
            .customizationID("wordCount")
            
            TableColumn(columnTitle(.imported), sortUsing: comparator(.imported)) { book in
                Text(book.date.formatted(.dateTime.year().month().day().hour().minute()
                    .locale(Locale(identifier: "zh_Hans"))))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 140, ideal: 160)
            .customizationID("date")

            TableColumn(columnTitle(.lastRead), sortUsing: comparator(.lastRead)) { book in
                if let date = book.lastRead {
                    Text(date.formatted(.dateTime.year().month().day().hour().minute()
                        .locale(Locale(identifier: "zh_Hans"))))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 140, ideal: 160)
            .customizationID("lastRead")

            TableColumn(columnTitle(.favorite), sortUsing: comparator(.favorite)) { book in
                FavoriteCell(
                    book: book,
                    hover: hover,
                    toggle: { toggleFavorite(book) }
                )
            }
            .width(min: 46, ideal: 52, max: 64)
            .customizationID("favorite")

            TableColumn(columnTitle(.progress), sortUsing: comparator(.progress)) { book in
                if let text = book.progressText {
                    Text(text)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .width(min: 50, ideal: 60)
            .customizationID("progress")

            TableColumn(columnTitle(.readingTime), sortUsing: comparator(.readingTime)) { book in
                if let text = readingTimes[book.id]?.readingText {
                    Text(text)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .width(min: 70, ideal: 100)
            .customizationID("readingTime")
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds()
        .contextMenu(forSelectionType: Book.ID.self, menu: menu) { ids in
            guard ids.count == 1, let book = books.first(where: { ids.contains($0.id) }) else { return }
            open(book)
        }
        .id(section)
    }
}

@Observable
private final class TableHover {
    var hoveredID: Book.ID?
}

private struct FavoriteCell: View {
    let book: Book
    let hover: TableHover
    let toggle: () -> Void

    private var showsStar: Bool {
        book.isFavorite || hover.hoveredID == book.id
    }

    var body: some View {
        Button(action: toggle) {
            Image(systemName: book.isFavorite ? "star.fill" : "star")
                .macIcon(.inlineMeta)
                .foregroundStyle(.yellow)
                .opacity(showsStar ? 1 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hover.hoveredID = book.id
            } else if hover.hoveredID == book.id {
                hover.hoveredID = nil
            }
        }
        .onDisappear {
            if hover.hoveredID == book.id {
                hover.hoveredID = nil
            }
        }
        .help(book.isFavorite ? "取消收藏" : "收藏")
        .accessibilityLabel(book.isFavorite ? "取消收藏" : "收藏")
    }
}
