import Foundation

enum MarginSide: Equatable {
    case leading
    case trailing
}

nonisolated struct MarginNotesLayout: Equatable {
    static let leadingGap: CGFloat = 15
    static let trailingPadding: CGFloat = 15
    static let minCardWidth: CGFloat = 150
    static let maxCardWidth: CGFloat = 300
    static let itemSpacing: CGFloat = 10

    let leadingX: CGFloat
    let leadingWidth: CGFloat
    let trailingX: CGFloat
    let trailingWidth: CGFloat
    let top: CGFloat
    let bottom: CGFloat

    var height: CGFloat { max(bottom - top, 0) }
    var hasLeading: Bool { leadingWidth >= Self.minCardWidth }

    init?(viewport: PageViewport) {
        guard viewport.columns == 1 else { return nil }
        let trailingAvailable = CGFloat(viewport.width - viewport.contentRight) - Self.leadingGap - Self.trailingPadding
        guard trailingAvailable >= Self.minCardWidth else { return nil }
        let top = CGFloat(viewport.contentTop)
        let bottom = CGFloat(viewport.contentBottom)
        guard bottom > top else { return nil }

        let trailingWidth = min(trailingAvailable, Self.maxCardWidth)
        let leadingAvailable = CGFloat(viewport.contentLeft) - Self.leadingGap - Self.trailingPadding
        let leadingWidth = leadingAvailable >= Self.minCardWidth ? min(leadingAvailable, Self.maxCardWidth) : 0

        self.leadingWidth = leadingWidth
        self.leadingX = CGFloat(viewport.contentLeft) - Self.leadingGap - leadingWidth
        self.trailingWidth = trailingWidth
        self.trailingX = CGFloat(viewport.contentRight) + Self.leadingGap
        self.top = top
        self.bottom = bottom
    }

    func split(_ items: [MarginNoteItem]) -> (leading: [MarginNoteItem], trailing: [MarginNoteItem]) {
        guard hasLeading else { return ([], items) }
        var leading: [MarginNoteItem] = []
        var trailing: [MarginNoteItem] = []
        var leadingCursor = top
        var trailingCursor = top
        let nominalHeight: CGFloat = 36

        for item in items {
            let desiredTop = max(top, item.anchorMidY - nominalHeight / 2)
            let isCenteredWide = item.widthRatio >= 0.5 && item.midX >= 0.4 && item.midX <= 0.6
            let side: MarginSide
            if isCenteredWide {
                let trailingCollides = trailingCursor > desiredTop
                let leadingCollides = leadingCursor > desiredTop
                side = (trailingCollides && !leadingCollides) ? .leading : .trailing
            } else {
                side = item.midX < 0.5 ? .leading : .trailing
            }

            switch side {
            case .leading:
                leading.append(item)
                leadingCursor = max(desiredTop, leadingCursor) + nominalHeight + Self.itemSpacing
            case .trailing:
                trailing.append(item)
                trailingCursor = max(desiredTop, trailingCursor) + nominalHeight + Self.itemSpacing
            }
        }
        return (leading, trailing)
    }

    func place(anchors: [CGFloat], heights: [CGFloat]) -> (offsets: [CGFloat], contentHeight: CGFloat) {
        guard !anchors.isEmpty else { return ([], height) }
        var ys = [CGFloat]()
        ys.reserveCapacity(anchors.count)
        var cursor = top
        for i in anchors.indices {
            let centered = anchors[i] - heights[i] / 2
            let y = max(centered, cursor)
            ys.append(y)
            cursor = y + heights[i] + Self.itemSpacing
        }

        if let lastY = ys.last, let lastH = heights.last, lastY + lastH > bottom {
            for i in stride(from: ys.count - 1, through: 0, by: -1) {
                let limit = i == ys.count - 1 ? bottom : ys[i + 1] - Self.itemSpacing
                if ys[i] + heights[i] > limit {
                    ys[i] = limit - heights[i]
                }
            }
            if ys[0] < top {
                var packed = top
                for i in ys.indices {
                    ys[i] = packed
                    packed += heights[i] + Self.itemSpacing
                }
            }
        }

        let totalEnd = (ys.last ?? top) + (heights.last ?? 0)
        return (ys.map { $0 - top }, max(height, totalEnd - top))
    }
}

struct MarginNoteItem: Identifiable, Equatable {
    let id: String
    let note: String
    let color: HighlightColor
    let anchorMidY: CGFloat
    let midX: Double
    let widthRatio: Double
}

struct MarginNotesPageKey: Hashable {
    let chapter: Int?
    let offset: Int?
    let page: Int?
}
