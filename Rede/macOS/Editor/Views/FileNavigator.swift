import AppKit
import SwiftUI

enum FileNavigatorTab: String, CaseIterable, Identifiable {
    case files = "文件"
    case toc = "目录"

    var id: String { rawValue }

    var storageKey: String {
        switch self {
        case .files: "files"
        case .toc: "toc"
        }
    }

    init(storageKey: String) {
        switch storageKey {
        case "toc", "目录": self = .toc
        default: self = .files
        }
    }

    var icon: String {
        switch self {
        case .files: "doc.on.doc"
        case .toc: "list.bullet.indent"
        }
    }
}

struct NavigatorFileItem: Identifiable, Hashable {
    let id: String
    let path: String
    let name: String
    let icon: String
    let isDirty: Bool
    let hasError: Bool
    let hasWarning: Bool
}

struct NavigatorFileGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let items: [NavigatorFileItem]
}

struct NavigatorTOCItem: Identifiable, Hashable {
    let id: String
    let title: String
    let path: String
    let fragment: String?
    let children: [NavigatorTOCItem]?
}

private struct FlatTOCNode: Identifiable {
    let id: String
    let item: NavigatorTOCItem
    let depth: Int
    let hasChildren: Bool
}

struct FileNavigator: View {
    let groups: [NavigatorFileGroup]
    let tocItems: [NavigatorTOCItem]
    let selectedEntryID: String?
    @Binding var tab: FileNavigatorTab
    @Binding var expandedGroups: Set<String>
    @Binding var collapsedTOC: Set<String>
    let filesScrollOffsetY: Double?
    let tocScrollOffsetY: Double?
    let onFilesScrollChange: (Double) -> Void
    let onTOCScrollChange: (Double) -> Void
    let onSelectFile: (String) -> Void
    let onSelectTOC: (String, String?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var filesScrollPosition = ScrollPosition(edge: .top)
    @State private var tocScrollPosition = ScrollPosition(edge: .top)
    @State private var didRestoreFilesScroll = false
    @State private var didRestoreTOCScroll = false
    @State private var lastReportedFilesScrollY: Double = 0
    @State private var lastReportedTOCScrollY: Double = 0
    @State private var filesCollapseResetID = 0
    @State private var tocCollapseResetID = 0
    @State private var suppressFilesScrollRestore = false
    @State private var suppressTOCScrollRestore = false

    private var toggleAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }

    private var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredGroups: [NavigatorFileGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return groups }
        return groups.compactMap { group in
            let matches = group.items.filter {
                $0.name.localizedStandardContains(query) || $0.path.localizedStandardContains(query)
            }
            return matches.isEmpty ? nil : NavigatorFileGroup(id: group.id, title: group.title, items: matches)
        }
    }

    private var filteredTOCItems: [NavigatorTOCItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tocItems }
        return filterTOC(tocItems, matching: query)
    }

    private func filterTOC(_ items: [NavigatorTOCItem], matching query: String) -> [NavigatorTOCItem] {
        items.compactMap { item in
            let filteredChildren = item.children.map { filterTOC($0, matching: query) }
            let selfMatches = item.title.localizedStandardContains(query) || item.path.localizedStandardContains(query)
            if selfMatches || !(filteredChildren?.isEmpty ?? true) {
                return NavigatorTOCItem(
                    id: item.id,
                    title: item.title,
                    path: item.path,
                    fragment: item.fragment,
                    children: (filteredChildren?.isEmpty ?? true) ? nil : filteredChildren
                )
            }
            return nil
        }
    }

    private var tocParentIDs: Set<String> {
        var ids: Set<String> = []
        func walk(_ items: [NavigatorTOCItem]) {
            for item in items {
                if let children = item.children, !children.isEmpty {
                    ids.insert(item.id)
                    walk(children)
                }
            }
        }
        walk(filteredTOCItems)
        return ids
    }

    private var visibleTOCNodes: [FlatTOCNode] {
        var result: [FlatTOCNode] = []
        let ignoreCollapse = isFiltering
        func walk(_ items: [NavigatorTOCItem], depth: Int) {
            for item in items {
                let hasChildren = !(item.children?.isEmpty ?? true)
                result.append(FlatTOCNode(id: item.id, item: item, depth: depth, hasChildren: hasChildren))
                if hasChildren, let children = item.children, ignoreCollapse || !collapsedTOC.contains(item.id) {
                    walk(children, depth: depth + 1)
                }
            }
        }
        walk(filteredTOCItems, depth: 0)
        return result
    }

    private var hasCollapsibleNodes: Bool {
        switch tab {
        case .files:
            return !filteredGroups.isEmpty
        case .toc:
            return !tocParentIDs.isEmpty
        }
    }

    private var canCollapseAny: Bool {
        switch tab {
        case .files:
            return filteredGroups.contains { expandedGroups.contains($0.id) }
        case .toc:
            let parents = tocParentIDs
            return !parents.isEmpty && !parents.isSubset(of: collapsedTOC)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Group {
                switch tab {
                case .files:
                    filesTree
                case .toc:
                    tocTree
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .macIcon(.inlineMeta)
                    .foregroundStyle(.secondary)
                TextField(tab == .files ? "搜索文件" : "搜索目录", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .macIcon(.inlineMeta)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: EditorChromeMetrics.bottomBarHeight)
            .background(.bar, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) {
                Divider()
            }
        }
        .onChange(of: searchText) { oldValue, newValue in
            let oldTrimmed = oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newTrimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard oldTrimmed != newTrimmed else { return }
            switch tab {
            case .files:
                if isFiltering {
                    filesScrollPosition.scrollTo(edge: .top)
                } else if let savedY = filesScrollOffsetY, savedY > 0 {
                    didRestoreFilesScroll = false
                    lastReportedFilesScrollY = savedY
                    DispatchQueue.main.async {
                        if !isFiltering {
                            filesScrollPosition.scrollTo(y: savedY)
                        }
                        didRestoreFilesScroll = true
                    }
                } else {
                    filesScrollPosition.scrollTo(edge: .top)
                }
            case .toc:
                if isFiltering {
                    tocScrollPosition.scrollTo(edge: .top)
                } else if let savedY = tocScrollOffsetY, savedY > 0 {
                    didRestoreTOCScroll = false
                    lastReportedTOCScrollY = savedY
                    DispatchQueue.main.async {
                        if !isFiltering {
                            tocScrollPosition.scrollTo(y: savedY)
                        }
                        didRestoreTOCScroll = true
                    }
                } else {
                    tocScrollPosition.scrollTo(edge: .top)
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            ForEach(FileNavigatorTab.allCases) { item in
                SidebarTabButton(
                    title: item.rawValue,
                    icon: item.icon,
                    isSelected: tab == item
                ) {
                    tab = item
                }
            }

            Spacer(minLength: 4)

            SidebarCollapseToggleButton(
                canCollapseAny: canCollapseAny,
                isDisabled: !hasCollapsibleNodes || isFiltering,
                action: toggleCollapseExpandAll
            )
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: EditorChromeMetrics.topBarHeight)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var filesTree: some View {
        let resetID = filesCollapseResetID

        return Group {
            if filteredGroups.isEmpty {
                ContentUnavailableView(
                    groups.isEmpty ? "无文件" : "无匹配文件",
                    systemImage: groups.isEmpty ? "doc" : "magnifyingglass"
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(filteredGroups.enumerated()), id: \.element.id) { index, group in
                                let isExpanded = isFiltering || expandedGroups.contains(group.id)
                                FileGroupHeaderRow(
                                    title: group.title,
                                    count: group.items.count,
                                    isExpanded: isExpanded,
                                    isFirst: index == 0,
                                    onToggle: { toggleGroup(group.id) }
                                )
                                if isExpanded {
                                    ForEach(group.items) { item in
                                        FileNavigatorRow(
                                            item: item,
                                            isSelected: item.id == selectedEntryID,
                                            onSelect: { onSelectFile(item.id) }
                                        )
                                        .id(item.id)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .scrollPosition($filesScrollPosition)
                    .onScrollGeometryChange(for: Double.self) { geometry in
                        Double(max(0, geometry.contentOffset.y + geometry.contentInsets.top))
                    } action: { _, newY in
                        guard filesCollapseResetID == resetID, didRestoreFilesScroll, !isFiltering, abs(newY - lastReportedFilesScrollY) >= 1 else { return }
                        lastReportedFilesScrollY = newY
                        onFilesScrollChange(newY)
                    }
                    .onAppear {
                        if suppressFilesScrollRestore {
                            suppressFilesScrollRestore = false
                            didRestoreFilesScroll = true
                        } else if !didRestoreFilesScroll {
                            if !isFiltering {
                                if let savedY = filesScrollOffsetY, savedY > 0 {
                                    lastReportedFilesScrollY = savedY
                                    DispatchQueue.main.async {
                                        if !isFiltering {
                                            filesScrollPosition.scrollTo(y: savedY)
                                        }
                                        didRestoreFilesScroll = true
                                    }
                                } else {
                                    if let selectedEntryID {
                                        proxy.scrollTo(selectedEntryID, anchor: .center)
                                    }
                                    didRestoreFilesScroll = true
                                }
                            } else {
                                filesScrollPosition.scrollTo(edge: .top)
                                didRestoreFilesScroll = true
                            }
                        }
                    }
                    .onDisappear {
                        if filesCollapseResetID == resetID {
                            didRestoreFilesScroll = false
                        }
                    }
                }
                .id(resetID)
            }
        }
    }

    private var tocTree: some View {
        let parents = tocParentIDs
        let hasHierarchy = !parents.isEmpty
        let nodes = visibleTOCNodes
        let allCollapsed = hasHierarchy && parents.isSubset(of: collapsedTOC)
        let resetID = tocCollapseResetID

        return Group {
            if nodes.isEmpty {
                ContentUnavailableView(
                    tocItems.isEmpty ? "无目录" : "无匹配目录",
                    systemImage: tocItems.isEmpty ? "list.bullet" : "magnifyingglass"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(nodes) { node in
                            let isCollapsed = !isFiltering && collapsedTOC.contains(node.id)
                            let row = NavigatorTOCRow(
                                title: node.item.title,
                                path: node.item.path,
                                fragment: node.item.fragment,
                                depth: node.depth,
                                hasHierarchy: hasHierarchy,
                                hasChildren: node.hasChildren,
                                isCollapsed: isCollapsed,
                                onSelect: {
                                    if !node.item.path.isEmpty {
                                        onSelectTOC(node.item.path, node.item.fragment)
                                    } else if node.hasChildren {
                                        toggleTOCNode(node.item, recursive: false)
                                    }
                                },
                                onToggle: { recursive in
                                    toggleTOCNode(node.item, recursive: recursive)
                                }
                            )

                            if hasHierarchy {
                                row.contextMenu {
                                    if node.hasChildren {
                                        Button(isCollapsed ? "展开" : "折叠") {
                                            toggleTOCNode(node.item, recursive: false)
                                        }
                                        Divider()
                                    }
                                    if !collapsedTOC.isEmpty {
                                        Button("全部展开") {
                                            withAnimation(toggleAnimation) {
                                                collapsedTOC.removeAll()
                                            }
                                        }
                                    }
                                    if !allCollapsed {
                                        Button("全部折叠") {
                                            collapseAllTOC(parents)
                                        }
                                    }
                                }
                            } else {
                                row
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .scrollPosition($tocScrollPosition)
                .onScrollGeometryChange(for: Double.self) { geometry in
                    Double(max(0, geometry.contentOffset.y + geometry.contentInsets.top))
                } action: { _, newY in
                    guard tocCollapseResetID == resetID, didRestoreTOCScroll, !isFiltering, abs(newY - lastReportedTOCScrollY) >= 1 else { return }
                    lastReportedTOCScrollY = newY
                    onTOCScrollChange(newY)
                }
                .onAppear {
                    if suppressTOCScrollRestore {
                        suppressTOCScrollRestore = false
                        didRestoreTOCScroll = true
                    } else if !didRestoreTOCScroll {
                        if !isFiltering, let savedY = tocScrollOffsetY, savedY > 0 {
                            lastReportedTOCScrollY = savedY
                            DispatchQueue.main.async {
                                if !isFiltering {
                                    tocScrollPosition.scrollTo(y: savedY)
                                }
                                didRestoreTOCScroll = true
                            }
                        } else {
                            if isFiltering {
                                tocScrollPosition.scrollTo(edge: .top)
                            }
                            didRestoreTOCScroll = true
                        }
                    }
                }
                .onDisappear {
                    if tocCollapseResetID == resetID {
                        didRestoreTOCScroll = false
                    }
                }
                .id(resetID)
            }
        }
    }

    private func toggleGroup(_ id: String) {
        withAnimation(toggleAnimation) {
            if expandedGroups.contains(id) {
                expandedGroups.remove(id)
            } else {
                expandedGroups.insert(id)
            }
        }
    }

    private func toggleTOCNode(_ item: NavigatorTOCItem, recursive: Bool) {
        withAnimation(toggleAnimation) {
            let willCollapse = !collapsedTOC.contains(item.id)
            if recursive {
                var targetIDs: [String] = []
                func collect(_ current: NavigatorTOCItem) {
                    if let children = current.children, !children.isEmpty {
                        targetIDs.append(current.id)
                        for child in children {
                            collect(child)
                        }
                    }
                }
                collect(item)
                if willCollapse {
                    collapsedTOC.formUnion(targetIDs)
                } else {
                    collapsedTOC.subtract(targetIDs)
                }
            } else {
                if willCollapse {
                    collapsedTOC.insert(item.id)
                } else {
                    collapsedTOC.remove(item.id)
                }
            }
        }
    }

    private func collapseAllFiles() {
        expandedGroups.subtract(filteredGroups.map(\.id))
        filesScrollPosition = ScrollPosition(edge: .top)
        lastReportedFilesScrollY = 0
        suppressFilesScrollRestore = true
        filesCollapseResetID += 1
        onFilesScrollChange(0)
    }

    private func collapseAllTOC(_ parents: Set<String>) {
        collapsedTOC.formUnion(parents)
        tocScrollPosition = ScrollPosition(edge: .top)
        lastReportedTOCScrollY = 0
        suppressTOCScrollRestore = true
        tocCollapseResetID += 1
        onTOCScrollChange(0)
    }

    private func toggleCollapseExpandAll() {
        switch tab {
        case .files:
            if canCollapseAny {
                collapseAllFiles()
            } else {
                withAnimation(toggleAnimation) {
                    expandedGroups.formUnion(filteredGroups.map(\.id))
                }
            }
        case .toc:
            let parents = tocParentIDs
            if canCollapseAny {
                collapseAllTOC(parents)
            } else {
                withAnimation(toggleAnimation) {
                    collapsedTOC.subtract(parents)
                }
            }
        }
    }
}

private struct SidebarTabButton: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var backgroundColor: Color {
        if isSelected { return Color.primary.opacity(0.10) }
        if isHovering { return Color.primary.opacity(0.05) }
        return .clear
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .macIcon(.inlineMeta)
                Text(title)
                    .font(.callout.weight(isSelected ? .medium : .regular))
            }
            .foregroundStyle(isSelected ? .primary : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct SidebarCollapseToggleButton: View {
    let canCollapseAny: Bool
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: canCollapseAny ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                .macIcon(.compactAction)
                .foregroundStyle(isDisabled ? .quaternary : (isHovering ? .primary : .secondary))
                .frame(width: 22, height: 22)
                .background(
                    !isDisabled && isHovering ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: MacIconRole.compactAction.cornerRadius, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
        .help(canCollapseAny ? "全部折叠" : "全部展开")
        .accessibilityLabel(canCollapseAny ? "全部折叠" : "全部展开")
    }
}

private struct FileGroupHeaderRow: View {
    let title: String
    let count: Int
    let isExpanded: Bool
    let isFirst: Bool
    let onToggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .macIcon(.disclosure)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
                    .frame(width: 18, height: 18)

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(
                isHovering ? Color.primary.opacity(0.05) : .clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .padding(.top, isFirst ? 0 : 6)
        .onHover { isHovering = $0 }
    }
}

private struct FileNavigatorRow: View {
    let item: NavigatorFileItem
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false

    private var rowBackground: Color {
        if isSelected { return Color.accentColor.opacity(0.16) }
        if isHovering { return Color.primary.opacity(0.06) }
        return .clear
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                Image(systemName: item.icon)
                    .macIcon(.inlineMeta)
                    .foregroundStyle(item.hasError ? .red : (isSelected ? .primary : .secondary))
                    .frame(width: 14)

                Text(item.name)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .lineLimit(1)
                    .foregroundStyle(item.hasError ? .red : .primary)

                Spacer(minLength: 4)

                if item.hasError {
                    Image(systemName: "exclamationmark.circle.fill")
                        .macIcon(.inlineBadge)
                        .foregroundStyle(.red)
                } else if item.hasWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .macIcon(.inlineBadge)
                        .foregroundStyle(.orange)
                }
                if item.isDirty {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { isHovering = $0 }
        .help(item.path)
    }
}

private struct NavigatorTOCRow: View {
    let title: String
    let path: String
    let fragment: String?
    let depth: Int
    let hasHierarchy: Bool
    let hasChildren: Bool
    let isCollapsed: Bool
    let onSelect: () -> Void
    let onToggle: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var isHoveringChevron = false

    private var displayTitle: String {
        title.isEmpty ? "未命名章节" : title
    }

    var body: some View {
        HStack(spacing: 4) {
            if hasChildren {
                Button {
                    onToggle(NSEvent.modifierFlags.contains(.option))
                } label: {
                    Image(systemName: "chevron.right")
                        .macIcon(.disclosure)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isCollapsed)
                        .foregroundStyle(isHoveringChevron ? .primary : .secondary)
                        .frame(width: 18, height: 18)
                        .background(
                            isHoveringChevron ? Color.primary.opacity(0.09) : .clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isHoveringChevron = $0 }
                .accessibilityLabel(isCollapsed ? "展开 \(displayTitle)" : "折叠 \(displayTitle)")
            }

            Button(action: onSelect) {
                Text(displayTitle)
                    .font(.callout)
                    .foregroundStyle(depth == 0 ? HierarchicalShapeStyle.primary : .secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .padding(.trailing, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 6 + CGFloat(depth) * 14 + (hasChildren ? 0 : (hasHierarchy ? 22 : 4)))
        .background(
            isHovering ? Color.primary.opacity(0.06) : .clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 6)
        .onHover { isHovering = $0 }
        .help(fragment.map { "\(path)#\($0)" } ?? path)
    }
}
