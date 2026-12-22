#if os(iOS)
import SwiftUI

private struct PageBookmark: View {
    let pageSize: CGSize

    private var bookmarkSize: CGSize {
        guard ReaderLayout.supportsPageLayout else { return CGSize(width: 14, height: 22) }
        let shortEdge = min(pageSize.width, pageSize.height)
        return CGSize(width: min(20, max(16, (shortEdge * 0.022).rounded())),
                      height: min(52, max(32, (pageSize.height * 0.04).rounded())))
    }

    var body: some View {
        let size = bookmarkSize
        let notchDepth = size.width * (5.28 / 14)
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: size.width, y: 0))
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.addLine(to: CGPoint(x: size.width / 2, y: size.height - notchDepth))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            path.closeSubpath()
        }
        .fill(Color(red: 217 / 255, green: 71 / 255, blue: 60 / 255))
        .frame(width: size.width, height: size.height)
    }
}

struct PageDecor: View {
    @Environment(\.colorScheme) private var colorScheme

    let chapter: TOCItem?
    let page: PageInfo?
    var showsFooter = true
    var chapterLeadingInset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let margin = ReaderLayout.supportsPageLayout
                ? max(CGFloat(Settings.readerPageMarginMinPx), geometry.size.width * CGFloat(Settings.shared.readerPageMargin) / 100)
                : CGFloat(ReaderLayout.gutter)
            labels(margin: margin, pageSize: geometry.size)
                .padding(.horizontal, margin)
        }
        .allowsHitTesting(false)
    }

    private func labels(margin: CGFloat, pageSize: CGSize) -> some View {
        ZStack {
            HStack(alignment: .top, spacing: 10) {
                if let chapter {
                    Text(chapter.path.map(\.title).joined(separator: " › "))
                        .font(.caption)
                        .foregroundStyle(Settings.shared.readerStyle.pageLabel(.header, for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .padding(.leading, max(0, chapterLeadingInset - margin))
                        .padding(.top, ReaderLayout.chapterTitleTop)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let page, !page.bookmarks.isEmpty {
                    PageBookmark(pageSize: pageSize)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            ZStack {
                if Settings.shared.showsStatus {
                    HStack {
                        TimelineView(.everyMinute) { Text($0.date, format: .dateTime.hour().minute()) }
                        Spacer()
                        BatteryLabel()
                    }
                }
                if let page {
                    Text("\(page.page + 1) / \(page.pageCount)")
                        .accessibilityIdentifier("reader.progress")
                        #if REDE_TESTING
                        .accessibilityLabel(TestEnvironment.progress(chapter: chapter?.entry.title, page: page))
                        #endif
                }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(Settings.shared.readerStyle.pageLabel(.footer, for: colorScheme))
            .padding(.bottom, ReaderLayout.pageNumberBottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .opacity(showsFooter ? 1 : 0)
        }
    }
}
#endif
