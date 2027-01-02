import SwiftUI

struct PadMarginNotes: View {
    let onEdit: (String) -> Void

    @Environment(ReaderSession.self) private var session

    var body: some View {
        if Settings.shared.showMarginNotes, let viewport = session.pageViewport,
           let layout = MarginNotesLayout(viewport: viewport) {
            let columns = layout.split(notes)
            ZStack(alignment: .topLeading) {
                column(columns.leading, side: .leading, layout: layout)
                column(columns.trailing, side: .trailing, layout: layout)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
        }
    }

    private var pageKey: MarginNotesPageKey {
        MarginNotesPageKey(chapter: session.position?.chapter,
                           offset: session.position?.offset,
                           page: session.page?.page)
    }

    private var notes: [MarginNoteItem] {
        session.pageHighlights.compactMap { anchor -> MarginNoteItem? in
            guard let annotation = session.annotation(id: anchor.id), !annotation.note.isEmpty else { return nil }
            return MarginNoteItem(id: anchor.id, note: annotation.note, color: annotation.highlightColor,
                                  anchorMidY: (anchor.top + anchor.bottom) / 2, midX: anchor.midX,
                                  widthRatio: anchor.widthRatio)
        }
        .sorted { $0.anchorMidY < $1.anchorMidY }
    }

    @ViewBuilder
    private func column(_ items: [MarginNoteItem], side: MarginSide, layout: MarginNotesLayout) -> some View {
        if !items.isEmpty {
            let leading = side == .leading
            let stack = PadNoteColumn(layout: layout, anchors: items.map(\.anchorMidY)) {
                ForEach(items) { item in
                    Button { onEdit(item.id) } label: {
                        Text(item.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(leading ? .trailing : .leading)
                            .lineLimit(6)
                            .frame(maxWidth: .infinity, alignment: leading ? .trailing : .leading)
                            .padding(.horizontal, 10)
                            .overlay(alignment: leading ? .trailing : .leading) {
                                Capsule().fill(item.color.accent).frame(width: 2)
                            }
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .contextMenu {
                        Button("编辑笔记", systemImage: "pencil") { onEdit(item.id) }
                        HighlightColorMenu(selection: item.color) { color in
                            if let annotation = session.annotation(id: item.id) {
                                session.setColor(color, of: annotation)
                            }
                        }
                        Divider()
                        Button("移除高亮与笔记", systemImage: "trash", role: .destructive) {
                            session.deleteAnnotation(id: item.id)
                        }
                    }
                }
            }
            ViewThatFits(in: .vertical) {
                stack
                ScrollView { stack }
                    .id(pageKey)
            }
            .frame(width: leading ? layout.leadingWidth : layout.trailingWidth, height: layout.height)
            .offset(x: leading ? layout.leadingX : layout.trailingX, y: layout.top)
        }
    }
}

private struct PadNoteColumn: Layout {
    let layout: MarginNotesLayout
    let anchors: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let heights = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        let placement = layout.place(anchors: anchors, heights: heights)
        return CGSize(width: width, height: placement.contentHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = ProposedViewSize(width: bounds.width, height: nil)
        let heights = subviews.map { $0.sizeThatFits(size).height }
        let placement = layout.place(anchors: anchors, heights: heights)
        for (view, offset) in zip(subviews, placement.offsets) {
            view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + offset), proposal: size)
        }
    }
}
