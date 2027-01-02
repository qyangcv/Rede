import SwiftUI
#if os(macOS)
import AppKit
#endif

struct TOCList: View {
    let items: [TOCItem]
    let current: TOCItem.ID?
    @Binding var collapsed: Set<TOCItem.ID>
    var collapseAllCount: Int = 0
    let onSelect: (EpubTocEntry) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localCollapseAllCount = 0

    private var toggleAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    private func toggle(_ id: TOCItem.ID, recursive: Bool) {
        withAnimation(toggleAnimation) {
            TOCTree.toggle(id, recursive: recursive, in: items, collapsed: &collapsed)
        }
    }

    private func expandAll() {
        withAnimation(toggleAnimation) {
            TOCTree.expandAll(collapsed: &collapsed)
        }
    }

    private func collapseAll() {
        TOCTree.collapseAll(in: items, collapsed: &collapsed)
        localCollapseAllCount += 1
    }

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView("没有目录", systemImage: "list.bullet")
        } else {
            let hasHierarchy = TOCTree.hasHierarchy(in: items)
            let visible = TOCTree.visibleItems(in: items, collapsed: collapsed)
            let highlight = TOCTree.highlightedID(for: current, in: items, collapsed: collapsed)
            let allCollapsed = TOCTree.areAllCollapsed(collapsed, in: items)

            ScrollViewReader { proxy in
                List {
                    ForEach(visible) { item in
                        row(for: item,
                            hasHierarchy: hasHierarchy,
                            highlight: highlight,
                            allCollapsed: allCollapsed)
                            .id(item.id)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.vertical, 6, for: .scrollContent)
                .environment(\.defaultMinListRowHeight, 1)
                .onAppear {
                    if let target = highlight?.id {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .id(collapseAllCount + localCollapseAllCount)
            .transition(.identity)
        }
    }

    @ViewBuilder
    private func row(
        for item: TOCItem,
        hasHierarchy: Bool,
        highlight: (id: TOCItem.ID, isCollapsedAncestor: Bool)?,
        allCollapsed: Bool
    ) -> some View {
        let isCollapsed = collapsed.contains(item.id)
        let isCurrent = highlight?.id == item.id && highlight?.isCollapsedAncestor == false
        let isCollapsedAncestor = highlight?.id == item.id && highlight?.isCollapsedAncestor == true
        let content = TOCRow(
            title: item.entry.title,
            depth: item.depth,
            hasHierarchy: hasHierarchy,
            hasChildren: item.hasChildren,
            isNavigable: item.isNavigable,
            isCollapsed: isCollapsed,
            isCurrent: isCurrent,
            isCollapsedAncestor: isCollapsedAncestor,
            onSelect: { onSelect(item.entry) },
            onToggle: { recursive in toggle(item.id, recursive: recursive) }
        )

        if hasHierarchy {
            content.contextMenu {
                if item.hasChildren {
                    Button(isCollapsed ? "展开" : "折叠") {
                        toggle(item.id, recursive: false)
                    }
                    Divider()
                }
                if !collapsed.isEmpty {
                    Button("全部展开", action: expandAll)
                }
                if !allCollapsed {
                    Button("全部折叠", action: collapseAll)
                }
            }
        } else {
            content
        }
    }
}

private struct TOCRow: View {
    let title: String
    let depth: Int
    let hasHierarchy: Bool
    let hasChildren: Bool
    let isNavigable: Bool
    let isCollapsed: Bool
    let isCurrent: Bool
    let isCollapsedAncestor: Bool
    let onSelect: () -> Void
    let onToggle: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @State private var isHovering = false
    @State private var isHoveringChevron = false
    #endif

    private var displayTitle: String {
        title.isEmpty ? "未命名章节" : title
    }

    private var rowBackground: Color {
        if isCurrent { return Color.accentColor.opacity(0.15) }
        if isCollapsedAncestor { return Color.accentColor.opacity(0.10) }
        #if os(macOS)
        if isHovering && (isNavigable || hasChildren) { return Color.primary.opacity(0.08) }
        #endif
        return .clear
    }

    var body: some View {
        #if os(macOS)
        Group {
            if hasChildren {
                HStack(spacing: 4) {
                    Button {
                        onToggle(NSEvent.modifierFlags.contains(.option))
                    } label: {
                        Image(systemName: "chevron.right")
                            .macIcon(.disclosure)
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isCollapsed)
                            .foregroundStyle(isHoveringChevron ? .primary : .secondary)
                            .frame(width: 20, height: 20)
                            .background(isHoveringChevron ? Color.primary.opacity(0.1) : .clear,
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onHover { isHoveringChevron = $0 }
                    .accessibilityLabel(isCollapsed ? "展开 \(displayTitle)" : "折叠 \(displayTitle)")

                    titleControl
                }
                .padding(.leading, 10 + CGFloat(depth) * 16)
            } else {
                titleControl
            }
        }
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(.rect)
        .padding(.horizontal, 6)
        .onHover { isHovering = $0 }
        #else
        HStack(spacing: 0) {
            titleControl
            if hasChildren {
                Button {
                    onToggle(false)
                } label: {
                    Image(systemName: "chevron.right")
                        .mobileIcon(.disclosure)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isCollapsed)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCollapsed ? "展开 \(displayTitle)" : "折叠 \(displayTitle)")
            }
        }
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6)
        #endif
    }

    @ViewBuilder
    private var titleControl: some View {
        if isNavigable || hasChildren {
            Button {
                if isNavigable {
                    onSelect()
                } else {
                    #if os(macOS)
                    onToggle(NSEvent.modifierFlags.contains(.option))
                    #else
                    onToggle(false)
                    #endif
                }
            } label: {
                titleLabel
            }
            .buttonStyle(.plain)
            .modifier(TOCTitleAccessibility(
                isCurrent: isCurrent,
                hasChildren: hasChildren,
                isCollapsed: isCollapsed,
                isCollapsedAncestor: isCollapsedAncestor,
                onToggle: { onToggle(false) }
            ))
        } else {
            titleLabel
                .modifier(TOCTitleAccessibility(
                    isCurrent: isCurrent,
                    hasChildren: false,
                    isCollapsed: false,
                    isCollapsedAncestor: false,
                    onToggle: {}
                ))
        }
    }

    private var titleLabel: some View {
        Text(displayTitle)
            .font(depth == 0 ? .body : .callout)
            .foregroundStyle(depth == 0 ? HierarchicalShapeStyle.primary : .secondary)
            .fontWeight((isCurrent || isCollapsedAncestor) ? .semibold : nil)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            .padding(.leading, hasChildren ? 0 : 10 + CGFloat(depth) * 16 + (hasHierarchy ? 24 : 0))
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            #else
            .padding(.leading, 10 + CGFloat(depth) * 16)
            .padding(.trailing, hasChildren ? 4 : 10)
            .padding(.vertical, 6)
            .frame(minHeight: UIDevice.current.userInterfaceIdiom == .pad || hasChildren ? 44 : nil)
            #endif
            .contentShape(.rect)
    }
}

private struct TOCTitleAccessibility: ViewModifier {
    let isCurrent: Bool
    let hasChildren: Bool
    let isCollapsed: Bool
    let isCollapsedAncestor: Bool
    let onToggle: () -> Void

    func body(content: Content) -> some View {
        if hasChildren {
            content
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityValue(isCollapsedAncestor ? "包含当前章节，已折叠" : isCollapsed ? "已折叠" : "已展开")
                .accessibilityAction(named: isCollapsed ? "展开" : "折叠", onToggle)
        } else {
            content
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
    }
}

#Preview("TOCList") {
    @Previewable @State var collapsed: Set<TOCItem.ID> = []
    TOCList(items: TOCItem.flatten([
        EpubTocEntry(id: "0", title: "第一部 面壁者", path: "a.xhtml", fragment: nil, children: [
            EpubTocEntry(id: "0.0", title: "序章", path: "a.xhtml", fragment: "p1", children: []),
            EpubTocEntry(id: "0.1", title: "上篇", path: "b.xhtml", fragment: nil, children: []),
        ]),
        EpubTocEntry(id: "1", title: "第二部 咒语", path: "c.xhtml", fragment: nil, children: []),
    ]), current: "0.1", collapsed: $collapsed, onSelect: { print($0.title) })
}
