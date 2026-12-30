import Foundation

nonisolated struct PreviewBlock: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let tag: String
    let from: Int
    let to: Int
}

nonisolated struct PreviewProjection: Equatable, Sendable {
    let entryIDString: String
    let path: String
    let revision: Int
    let docGeneration: Int?
    let docRevision: Int?
    let isXHTML: Bool
    let html: String
    let blocks: [PreviewBlock]

    func block(atOffset offset: Int) -> PreviewBlock? {
        var best: PreviewBlock?
        var bestSpan = Int.max
        for block in blocks {
            if offset >= block.from && offset <= block.to {
                let span = block.to - block.from
                if span <= bestSpan {
                    bestSpan = span
                    best = block
                }
            }
        }
        if let best { return best }
        var nearestPreceding: PreviewBlock?
        for block in blocks where block.from <= offset {
            if let current = nearestPreceding {
                if block.from >= current.from {
                    nearestPreceding = block
                }
            } else {
                nearestPreceding = block
            }
        }
        return nearestPreceding
    }

    func block(id: String) -> PreviewBlock? {
        blocks.first { $0.id == id }
    }
}

nonisolated enum PreviewStatus: Equatable, Sendable {
    case idle
    case ready(path: String)
    case staleSyntaxError(lastValidPath: String, message: String)
    case unsupported(mediaType: String)
    case empty

    var bannerMessage: String? {
        switch self {
        case .staleSyntaxError(_, let message):
            return message
        case .idle, .ready, .unsupported, .empty:
            return nil
        }
    }

    var shortLabel: String {
        switch self {
        case .idle: "预览就绪"
        case .ready: "预览已同步"
        case .staleSyntaxError: "语法错误（保留上次预览）"
        case .unsupported: "不支持预览"
        case .empty: "无预览内容"
        }
    }
}
