import SwiftUI

struct BookCover: View {
    let book: Book
    var cornerRadius: CGFloat = 4
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let coverImage = book.cover.flatMap(Image.init(data:))
        let isDark = colorScheme == .dark
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let coverImage {
                    coverImage
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(alignment: .bottomTrailing) {
                if book.file == nil { downloadBadge }
            }
            .shadow(
                color: .black.opacity(coverImage != nil ? (isDark ? 0.42 : 0.13) : (isDark ? 0.22 : 0.08)),
                radius: coverImage != nil ? 3 : 2.5,
                y: coverImage != nil ? 2 : 1.5
            )
    }

    private var downloadBadge: some View {
        Image(systemName: "icloud.and.arrow.down")
            #if os(iOS)
            .mobileIcon(.inlineBadge)
            #else
            .font(.caption)
            #endif
            .padding(5)
            .background(.regularMaterial, in: Circle())
            .padding(4)
            #if os(macOS)
            .help("正在从 iCloud 下载")
            #endif
    }

    private var placeholder: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return GeometryReader { proxy in
            let scale = proxy.size.width / 150
            Color(white: isDark ? 0.165 : 0.95)
                .overlay {
                    Image(systemName: "book")
                        .font(.system(size: 40 * scale, weight: .regular))
                        .foregroundStyle(isDark ? Color.white.opacity(0.48) : Color.black.opacity(0.45))
                }
                .overlay {
                    shape.strokeBorder(
                        isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.06),
                        lineWidth: 0.5
                    )
                }
        }
    }
}
