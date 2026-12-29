import Foundation

enum LibrarySection: Hashable {
    case library
    case favorites
    case category(UUID)
}

enum LibraryLayout: String, CaseIterable, Identifiable, Codable {
    case grid, list

    var id: Self { self }

    var name: String {
        switch self {
        case .grid: "卡片"
        case .list: "列表"
        }
    }

    var icon: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable, Codable {
    case imported, lastRead, title, author, category, favorite, wordCount, progress, readingTime

    var id: Self { self }

    var name: String {
        switch self {
        case .title: "书名"
        case .author: "作者"
        case .category: "分类"
        case .favorite: "收藏"
        case .imported: "添加日期"
        case .lastRead: "最近阅读"
        case .wordCount: "字数"
        case .progress: "进度"
        case .readingTime: "阅读时长"
        }
    }

    var defaultOrder: SortOrder {
        switch self {
        case .title, .author, .category: .forward
        default: .reverse
        }
    }
}
