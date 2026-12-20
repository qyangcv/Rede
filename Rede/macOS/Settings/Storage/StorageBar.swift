import SwiftUI

enum StorageCategory: String, CaseIterable, Identifiable {
    case books = "书籍"
    case fonts = "字体"
    case caches = "缓存"

    var id: Self { self }

    func size(in manager: StorageManager) -> Int64 {
        switch self {
        case .books: manager.books
        case .fonts: manager.fonts
        case .caches: manager.caches
        }
    }
}

struct StorageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.68))
                        .frame(width: fraction * geometry.size.width)
                }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
