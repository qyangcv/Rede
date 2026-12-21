import SwiftUI

private struct PageBookmark: View {
    let page: PageInfo?

    var body: some View {
        if let page, !page.bookmarks.isEmpty {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 14, y: 0))
                path.addLine(to: CGPoint(x: 14, y: 22))
                path.addLine(to: CGPoint(x: 7, y: 16.72))
                path.addLine(to: CGPoint(x: 0, y: 22))
                path.closeSubpath()
            }
            .fill(Color(red: 217 / 255, green: 71 / 255, blue: 60 / 255))
            .frame(width: 14, height: 22)
            .padding(.trailing, CGFloat(ReaderLayout.gutter))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

struct PageDecor: View {
    @Environment(\.colorScheme) private var colorScheme

    let chapter: TOCItem?
    let page: PageInfo?

    var body: some View {
        ZStack {
            PageBookmark(page: page)
            if let chapter {
                Text(chapter.path.map(\.title).joined(separator: " › "))
                    .font(.caption)
                    .foregroundStyle(Settings.shared.readerStyle.pageLabel(.header, for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.horizontal, CGFloat(ReaderLayout.gutter))
                    .padding(.top, ReaderLayout.chapterTitleTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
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
            .padding(.horizontal, CGFloat(ReaderLayout.gutter))
            .padding(.bottom, ReaderLayout.pageNumberBottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }
}
