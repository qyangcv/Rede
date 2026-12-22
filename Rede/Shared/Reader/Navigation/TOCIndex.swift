struct TOCItem: Identifiable {
    let entry: EpubTocEntry
    let path: [EpubTocEntry]
    var depth: Int { path.count - 1 }
    var id: String { entry.id }

    static func flatten(_ entries: [EpubTocEntry], ancestors: [EpubTocEntry] = []) -> [TOCItem] {
        entries.flatMap { entry in
            let path = ancestors + [entry]
            return [TOCItem(entry: entry, path: path)] + flatten(entry.children, ancestors: path)
        }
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
        let items = TOCItem.flatten(model.toc)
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
            return TOCItem(entry: converted, path: path)
        }
        convertedItems[conversion] = result
        return result
    }
}
