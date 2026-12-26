struct TOCItem: Identifiable {
    let entry: EpubTocEntry
    let path: [EpubTocEntry]
    let hasChildren: Bool
    let isNavigable: Bool
    var depth: Int { path.count - 1 }
    var id: String { entry.id }

    static func flatten(_ entries: [EpubTocEntry],
                        ancestors: [EpubTocEntry] = [],
                        spine: SpineIndex? = nil) -> [TOCItem] {
        entries.flatMap { entry in
            let path = ancestors + [entry]
            let isNavigable = spine.map { $0[entry.path] != nil } ?? !entry.path.isEmpty
            return [TOCItem(entry: entry, path: path,
                            hasChildren: !entry.children.isEmpty,
                            isNavigable: isNavigable)]
                + flatten(entry.children, ancestors: path, spine: spine)
        }
    }
}

enum TOCTree {
    static func collapsibleIDs(in items: [TOCItem]) -> Set<TOCItem.ID> {
        Set(items.lazy.filter(\.hasChildren).map(\.id))
    }

    static func hasHierarchy(in items: [TOCItem]) -> Bool {
        items.contains(where: \.hasChildren)
    }

    static func areAllCollapsed(_ collapsed: Set<TOCItem.ID>, in items: [TOCItem]) -> Bool {
        let ids = collapsibleIDs(in: items)
        return !ids.isEmpty && ids.isSubset(of: collapsed)
    }

    static func visibleItems(in items: [TOCItem], collapsed: Set<TOCItem.ID>) -> [TOCItem] {
        guard !collapsed.isEmpty else { return items }
        var result: [TOCItem] = []
        result.reserveCapacity(items.count)
        var hiddenDepth: Int?
        for item in items {
            if let depth = hiddenDepth {
                if item.depth > depth { continue }
                hiddenDepth = nil
            }
            result.append(item)
            if item.hasChildren, collapsed.contains(item.id) {
                hiddenDepth = item.depth
            }
        }
        return result
    }

    static func highlightedID(
        for current: TOCItem.ID?,
        in items: [TOCItem],
        collapsed: Set<TOCItem.ID>
    ) -> (id: TOCItem.ID, isCollapsedAncestor: Bool)? {
        guard let current, let item = items.first(where: { $0.id == current }) else { return nil }
        if let ancestor = item.path.dropLast().first(where: { collapsed.contains($0.id) }) {
            return (ancestor.id, true)
        }
        return (current, false)
    }

    static func descendantCollapsibleIDs(of id: TOCItem.ID, in items: [TOCItem]) -> Set<TOCItem.ID> {
        guard let startIndex = items.firstIndex(where: { $0.id == id }) else { return [] }
        let root = items[startIndex]
        guard root.hasChildren else { return [] }
        var result: Set<TOCItem.ID> = [root.id]
        for item in items.dropFirst(startIndex + 1) {
            if item.depth <= root.depth { break }
            if item.hasChildren {
                result.insert(item.id)
            }
        }
        return result
    }

    static func toggle(
        _ id: TOCItem.ID,
        recursive: Bool,
        in items: [TOCItem],
        collapsed: inout Set<TOCItem.ID>
    ) {
        if recursive {
            let ids = descendantCollapsibleIDs(of: id, in: items)
            if collapsed.contains(id) {
                collapsed.subtract(ids)
            } else {
                collapsed.formUnion(ids)
            }
        } else if collapsed.contains(id) {
            collapsed.remove(id)
        } else {
            collapsed.insert(id)
        }
    }

    static func collapseAll(in items: [TOCItem], collapsed: inout Set<TOCItem.ID>) {
        collapsed = collapsibleIDs(in: items)
    }

    static func expandAll(collapsed: inout Set<TOCItem.ID>) {
        collapsed.removeAll()
    }
}

struct SpineIndex {
    let paths: [String]
    private let chapters: [String: Int]

    subscript(path: String) -> Int? { chapters[path] }

    init(_ spine: [EpubManifestItem]) {
        paths = spine.map(\.path)
        chapters = Dictionary(paths.enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
    }
}

final class TOCIndex {
    let spine: SpineIndex
    let tocAnchors: [[String]]
    private let items: [TOCItem]
    private var convertedItems: [ChineseConversion: [TOCItem]] = [:]
    private let destinations: [(chapter: Int, fragment: String?, index: Int)]

    init(model: EpubModel) {
        let spine = SpineIndex(model.spine)
        let items = TOCItem.flatten(model.toc, spine: spine)
        var anchorsByPath: [String: [String]] = [:]
        var destinations: [(Int, String?, Int)] = []
        for (index, item) in items.enumerated() {
            let entry = item.entry
            guard let chapter = spine[entry.path] else { continue }
            if let fragment = entry.fragment {
                anchorsByPath[entry.path, default: []].append(fragment)
            }
            destinations.append((chapter, entry.fragment, index))
        }
        self.items = items
        self.spine = spine
        self.tocAnchors = spine.paths.map { anchorsByPath[$0] ?? [] }
        self.destinations = destinations
    }

    func itemIndex(chapter: Int, offset: Int, anchors: [String: Int]) -> Int? {
        let target = (chapter, offset < 0 ? Int.max : offset)
        var best: (Int, Int, Int)?
        for destination in destinations where destination.chapter <= chapter {
            let start = destination.fragment.flatMap { anchors[$0] } ?? 0
            guard (destination.chapter, start) <= target else { continue }
            let candidate = (destination.chapter, start, destination.index)
            if let best, candidate <= best { continue }
            best = candidate
        }
        return best?.2
    }

    func items(using conversion: ChineseConversion?) -> [TOCItem] {
        guard let conversion else { return items }
        if let cached = convertedItems[conversion] { return cached }
        var path: [EpubTocEntry] = []
        let result = items.map { item in
            let entry = item.entry
            let converted = EpubTocEntry(
                id: entry.id,
                title: conversion.convert(entry.title),
                path: entry.path,
                fragment: entry.fragment,
                children: []
            )
            path.removeLast(path.count - item.depth)
            path.append(converted)
            return TOCItem(entry: converted, path: path,
                           hasChildren: item.hasChildren,
                           isNavigable: item.isNavigable)
        }
        convertedItems[conversion] = result
        return result
    }
}
