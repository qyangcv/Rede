import SwiftUI

struct ShelfGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let minCardWidth: CGFloat
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    @ViewBuilder let cell: (Item) -> Cell

    @State private var columnCount = 1

    private struct Row: Identifiable {
        struct ID: Hashable {
            let index: Int
            let columns: Int
        }

        let id: ID
        let items: [Item]
    }

    private var rows: [Row] {
        let columns = max(1, columnCount)
        var result: [Row] = []
        result.reserveCapacity((items.count + columns - 1) / columns)
        var start = 0
        var rowIndex = 0
        while start < items.count {
            let end = min(start + columns, items.count)
            result.append(Row(id: Row.ID(index: rowIndex, columns: columns),
                              items: Array(items[start..<end])))
            start = end
            rowIndex += 1
        }
        return result
    }

    var body: some View {
        let halfSpacing = rowSpacing / 2
        let edgeMargin = max(0, verticalPadding - halfSpacing)
        let allRows = rows
        let lastIndex = allRows.count - 1

        List {
            ForEach(allRows) { row in
                let topInset = row.id.index == 0 ? min(verticalPadding, halfSpacing) : halfSpacing
                let bottomInset = row.id.index == lastIndex ? min(verticalPadding, halfSpacing) : halfSpacing
                HStack(alignment: .top, spacing: columnSpacing) {
                    ForEach(row.items) { item in
                        cell(item)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                    if row.items.count < row.id.columns {
                        ForEach(0..<(row.id.columns - row.items.count), id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: 0)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: topInset, leading: horizontalPadding,
                                          bottom: bottomInset, trailing: horizontalPadding))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, edgeMargin, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 1)
        .onGeometryChange(for: Int.self) { [horizontalPadding, columnSpacing, minCardWidth] proxy in
            let available = max(0, proxy.size.width - horizontalPadding * 2)
            return max(1, Int((available + columnSpacing) / (minCardWidth + columnSpacing)))
        } action: { newCount in
            columnCount = newCount
        }
    }
}
