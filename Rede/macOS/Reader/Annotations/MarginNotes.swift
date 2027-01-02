import AppKit
import SwiftUI

struct MarginNotesOverlay: View {
    let layout: MarginNotesLayout
    let pageKey: MarginNotesPageKey
    let items: [MarginNoteItem]
    let editingID: String?
    @Binding var editingDraft: String
    @Binding var hoveredID: String?
    let onStartEditing: (String) -> Void
    let onChangeColor: (String, HighlightColor) -> Void
    let onDelete: (String) -> Void
    let onCommit: () -> Void
    var onOccupiedRectsChange: (([CGRect]) -> Void)? = nil

    @State private var heights: [String: CGFloat] = [:]

    private struct Column {
        let items: [MarginNoteItem]
        let side: MarginSide
        let frame: CGRect
        let offsets: [CGFloat]
        let contentHeight: CGFloat
        let needsScroll: Bool
        let occupiedRects: [CGRect]
    }

    private func placeColumn(_ items: [MarginNoteItem], side: MarginSide) -> Column? {
        guard !items.isEmpty else { return nil }
        let x = side == .leading ? layout.leadingX : layout.trailingX
        let width = side == .leading ? layout.leadingWidth : layout.trailingWidth
        let frame = CGRect(x: x, y: layout.top, width: width, height: layout.height)
        let measured = items.map { heights[$0.id] ?? ($0.id == editingID ? 116 : 36) }
        let placement = layout.place(anchors: items.map(\.anchorMidY), heights: measured)
        let needsScroll = placement.contentHeight > layout.height + 1
        let rects = needsScroll ? [frame] : zip(placement.offsets, measured).map { offset, height in
            CGRect(x: x, y: layout.top + offset, width: width, height: height)
        }
        return Column(items: items, side: side, frame: frame, offsets: placement.offsets,
                      contentHeight: placement.contentHeight, needsScroll: needsScroll, occupiedRects: rects)
    }

    var body: some View {
        let columns = layout.split(items)
        let leading = placeColumn(columns.leading, side: .leading)
        let trailing = placeColumn(columns.trailing, side: .trailing)
        let occupiedRects = (leading?.occupiedRects ?? []) + (trailing?.occupiedRects ?? [])
        ZStack {
            if let leading { column(leading) }
            if let trailing { column(trailing) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: items.map(\.id)) { _, ids in
            let valid = Set(ids)
            heights = heights.filter { valid.contains($0.key) }
        }
        .onChange(of: occupiedRects, initial: true) { _, rects in
            onOccupiedRectsChange?(rects)
        }
        .onDisappear {
            onOccupiedRectsChange?([])
        }
    }

    private func column(_ column: Column) -> some View {
        Group {
            if column.needsScroll {
                ScrollView(.vertical) {
                    cardsStack(column)
                }
                .scrollIndicators(.automatic)
                .id(pageKey)
            } else {
                cardsStack(column)
            }
        }
        .frame(width: column.frame.width, height: column.frame.height, alignment: .topLeading)
        .position(x: column.frame.midX, y: column.frame.midY)
    }

    private func cardsStack(_ column: Column) -> some View {
        let width = column.frame.width
        let contentHeight = column.needsScroll ? column.contentHeight : column.frame.height
        return ZStack(alignment: .topLeading) {
            ForEach(Array(column.items.enumerated()), id: \.element.id) { index, item in
                MarginNoteCard(
                    item: item,
                    side: column.side,
                    availableWidth: width,
                    isEditing: editingID == item.id,
                    draft: $editingDraft,
                    isHovered: hoveredID == item.id,
                    onHover: { hovered in
                        if hovered {
                            hoveredID = item.id
                        } else if hoveredID == item.id {
                            hoveredID = nil
                        }
                    },
                    onStartEditing: {
                        onStartEditing(item.id)
                    },
                    onChangeColor: { color in
                        onChangeColor(item.id, color)
                    },
                    onDelete: {
                        if hoveredID == item.id { hoveredID = nil }
                        onDelete(item.id)
                    },
                    onCommit: onCommit
                )
                .frame(width: width, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if abs((heights[item.id] ?? 0) - height) > 0.5 {
                        heights[item.id] = height
                    }
                }
                .offset(y: column.offsets[index])
            }
        }
        .frame(width: width, height: contentHeight, alignment: .topLeading)
    }
}

private struct MarginNoteCard: View {
    let item: MarginNoteItem
    let side: MarginSide
    let availableWidth: CGFloat
    let isEditing: Bool
    @Binding var draft: String
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let onStartEditing: () -> Void
    let onChangeColor: (HighlightColor) -> Void
    let onDelete: () -> Void
    let onCommit: () -> Void

    var body: some View {
        if isEditing {
            NoteEditor(
                draft: $draft,
                color: item.color,
                hasSavedNote: !item.note.isEmpty,
                surface: .margin(side),
                availableWidth: availableWidth,
                onChangeColor: onChangeColor,
                onDelete: onDelete,
                onCommit: onCommit
            )
        } else {
            preview
        }
    }

    private var accentBar: some View {
        Capsule()
            .fill(item.color.accent.opacity(isHovered ? 0.95 : 0.6))
            .frame(width: 2)
            .padding(.vertical, 2)
    }

    private var previewText: some View {
        let metrics = NoteEditorMetrics.current
        return Text(item.note)
            .font(.system(size: metrics.fontSize))
            .lineSpacing(metrics.lineSpacing)
            .foregroundStyle(.primary.opacity(isHovered ? 0.92 : 0.72))
            .lineLimit(6)
            .multilineTextAlignment(side == .leading ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: side == .leading ? .trailing : .leading)
    }

    private var preview: some View {
        HStack(alignment: .top, spacing: 8) {
            if side == .leading {
                previewText
                accentBar
            } else {
                accentBar
                previewText
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(isHovered ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: onStartEditing)
        .onHover(perform: onHover)
        .contextMenu {
            Button("编辑笔记", systemImage: "pencil", action: onStartEditing)
            HighlightColorMenu(selection: item.color, onSelect: onChangeColor)
            Divider()
            Button("移除高亮与笔记", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}
