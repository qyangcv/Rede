import SwiftData
import SwiftUI

struct PadShelf: View {
    @Query private var spans: [ReadingSpan]
    private let sorting: LibrarySorting
    private let books: [Book]
    private let categories: [BookCategory]
    private let section: LibrarySection
    private let actions: LibraryActions
    private let open: (Book) -> Void

    init(books: [Book], categories: [BookCategory], section: LibrarySection,
         actions: LibraryActions, open: @escaping (Book) -> Void) {
        self.books = books
        self.categories = categories
        self.section = section
        self.actions = actions
        self.open = open
        let sorting = Settings.shared.librarySorting
        self.sorting = sorting
        _spans = Query(filter: sorting.key == .readingTime ? nil : #Predicate<ReadingSpan> { _ in false })
    }

    var body: some View {
        let comparator = BookComparator(key: sorting.key, order: sorting.order,
                                        readingTimes: sorting.key == .readingTime ? spans.readingTimes : [:])
        let category: BookCategory? = if case .category(let id) = section {
            categories.first { $0.id == id }
        } else {
            nil
        }
        let filtered = switch section {
        case .library: books
        case .favorites: books.filter(\.isFavorite)
        case .category(let id): books.filter { $0.category?.id == id }
        }
        PadShelfContent(visible: filtered.sorted(using: comparator), categories: categories,
                        section: section, category: category, actions: actions, open: open)
    }
}

private struct PadShelfContent: View {
    let visible: [Book]
    let categories: [BookCategory]
    let section: LibrarySection
    let category: BookCategory?
    let actions: LibraryActions
    let open: (Book) -> Void

    @Environment(\.modelContext) private var modelContext
    @Bindable private var settings = Settings.shared
    @State private var showSettings = false
    @State private var isSelecting = false
    @State private var selection: Set<Book.ID> = []
    @State private var deleting: [Book] = []
    @State private var moving: [Book] = []
    @State private var categoryName = ""

    var body: some View {
        let selected = selection.isEmpty ? [] : visible.filter { selection.contains($0.id) }
        shelf(selected: selected)
            .id(section)
            .overlay {
                if visible.isEmpty { emptyState }
            }
            .navigationTitle(isSelecting ? "已选择 \(selection.count) 本" : shelfTitle)
            .toolbar {
                if isSelecting {
                    selectionToolbar(selected: selected)
                } else {
                    libraryToolbar
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .presentationSizing(.form)
            }
            .onChange(of: section) {
                endSelecting()
            }
            .onChange(of: visible.map(\.id)) { _, ids in
                selection.formIntersection(ids)
                if ids.isEmpty { endSelecting() }
            }
            .alert(deleting.count == 1 ? "删除：\(deleting.first?.name ?? "")？" : "删除选中的 \(deleting.count) 本书？",
                   isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                   presenting: deleting) { targets in
                Button("删除", role: .destructive) {
                    actions.delete(targets, in: modelContext)
                    endSelecting()
                }
                Button("取消", role: .cancel) {}
            } message: { targets in
                Text(BookRemover.deleteMessage(for: targets, in: modelContext))
            }
            .alert("新建分类", isPresented: Binding(get: { !moving.isEmpty }, set: { if !$0 { moving = [] } }),
                   presenting: moving) { targets in
                TextField("分类名称", text: $categoryName)
                Button("取消", role: .cancel) {}
                Button("创建并移入") {
                    actions.perform {
                        _ = try BookCategories.create(named: categoryName, books: targets, in: modelContext)
                        endSelecting()
                    }
                }
                .disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
    }

    @ViewBuilder
    private func shelf(selected: [Book]) -> some View {
        switch settings.libraryLayout {
        case .grid:
            ShelfGrid(items: visible, minCardWidth: 136, columnSpacing: 24,
                      rowSpacing: 24, horizontalPadding: 24, verticalPadding: 24) { book in
                bookButton(book, selected: selected) {
                    BookCard(book: book, isSelected: selection.contains(book.id), showsFavorite: !isSelecting)
                        .overlay(alignment: .topTrailing) {
                            if isSelecting { BookSelectionMark(selected: selection.contains(book.id)).padding(6) }
                        }
                }
            }
        case .list:
            GeometryReader { proxy in
                List {
                    Section {
                        ForEach(visible) { book in
                            bookButton(book, selected: selected) {
                                PadBookRow(content: .book(book), shelfWidth: proxy.size.width,
                                           isSelecting: isSelecting, selected: selection.contains(book.id))
                            }
                            .listRowInsets(.vertical, 4)
                            .swipeActions(allowsFullSwipe: false) {
                                if !isSelecting {
                                    Button(role: .destructive) { deleting = [book] } label: {
                                        Image(systemName: "trash")
                                    }
                                    .accessibilityLabel("删除")
                                    Button { actions.bookToEdit = book } label: {
                                        Image(systemName: "pencil")
                                    }
                                    .accessibilityLabel("编辑信息")
                                }
                            }
                        }
                    } header: {
                        if !visible.isEmpty {
                            PadBookRow(content: .header, shelfWidth: proxy.size.width, isSelecting: isSelecting)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var shelfTitle: String {
        switch section {
        case .library: BookCategories.libraryName
        case .favorites: BookCategories.favoritesName
        case .category: category?.name ?? BookCategories.libraryName
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch section {
        case .library:
            ContentUnavailableView {
                Label("书库是空的", systemImage: "books.vertical")
            } actions: {
                Button("导入书籍") { actions.isImporting = true }
                    .buttonStyle(.borderedProminent)
            }
        case .favorites:
            ContentUnavailableView {
                Label("暂无收藏", systemImage: "star")
            } description: {
                Text("长按书籍可添加收藏")
            }
        case .category:
            ContentUnavailableView {
                Label("这个分类是空的", systemImage: "folder")
            } actions: {
                Button("导入书籍") { actions.isImporting = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func bookButton<Label: View>(_ book: Book, selected: [Book], @ViewBuilder label: () -> Label) -> some View {
        Button {
            if isSelecting {
                if selection.remove(book.id) == nil { selection.insert(book.id) }
            } else {
                open(book)
            }
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.book.\(book.name)")
        .accessibilityAddTraits(selection.contains(book.id) ? .isSelected : [])
        .contextMenu {
            bookMenu(selection.contains(book.id) ? selected : [book])
        }
    }

    @ViewBuilder
    private func bookMenu(_ targets: [Book]) -> some View {
        if let book = targets.first {
            if targets.count == 1 {
                Button("显示简介", systemImage: "info.circle") { actions.bookToShowInfo = book }
                Button("编辑信息", systemImage: "pencil") { actions.bookToEdit = book }
                Button(book.isFavorite ? "取消收藏" : "收藏",
                       systemImage: book.isFavorite ? "star.slash" : "star") {
                    actions.perform {
                        book.setFavorite(!book.isFavorite)
                        try modelContext.save()
                    }
                }
            }
            bookMenuActions(targets)
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        if let progress = actions.importProgress {
            ToolbarItem(placement: .topBarLeading) { ImportProgressRing(progress: progress) }
                .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("设置", systemImage: "gearshape") { showSettings = true }
                .keyboardShortcut(",")
            Menu("更多", systemImage: "ellipsis") {
                Button("导入书籍", systemImage: "plus") { actions.isImporting = true }
                    .keyboardShortcut("o")
                    .disabled(actions.importProgress != nil)
                Button("批量管理", systemImage: "checkmark.circle") { isSelecting = true }
                    .disabled(visible.isEmpty)
                Divider()
                Menu("陈列方式", systemImage: settings.libraryLayout.icon) {
                    Picker("陈列方式", selection: $settings.libraryLayout) {
                        ForEach(LibraryLayout.allCases) { Label($0.name, systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                Menu("排序方式", systemImage: "arrow.up.arrow.down") {
                    Picker("排序方式", selection: Binding(get: { settings.librarySorting.key }, set: {
                        settings.librarySorting = LibrarySorting(key: $0)
                    })) {
                        ForEach(LibrarySort.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Picker("顺序", selection: $settings.librarySorting.order) {
                        Label("升序", systemImage: "arrow.up").tag(SortOrder.forward)
                        Label("降序", systemImage: "arrow.down").tag(SortOrder.reverse)
                    }
                    .pickerStyle(.inline)
                }
                Menu("外观", systemImage: settings.appearance.icon) {
                    Picker("外观", selection: $settings.appearance) {
                        ForEach(Appearance.allCases) { Label($0.name, systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }

    @ToolbarContentBuilder
    private func selectionToolbar(selected: [Book]) -> some ToolbarContent {
        ToolbarItem {
            let allSelected = selection.count == visible.count
            Button(allSelected ? "取消全选" : "全选",
                   systemImage: allSelected ? "checklist.checked" : "checklist.unchecked") {
                selection = allSelected ? [] : Set(visible.map(\.id))
            }
            .labelStyle(.iconOnly)
            .tint(.primary)
            .keyboardShortcut("a")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup {
            bookToolbarActions(selected)
                .disabled(selected.isEmpty)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .confirmationAction) {
            Button("完成", action: endSelecting)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    @ViewBuilder
    private func categoryMenu(_ targets: [Book]) -> some View {
        Menu("移至分类", systemImage: "folder") {
            if !categories.isEmpty {
                let current = BookCategories.Selection(targets)
                ForEach(categories) { category in
                    Toggle(category.name, isOn: Binding(
                        get: { current.commonID == category.id },
                        set: { assign(targets, to: $0 ? category : nil) }
                    ))
                }
                Divider()
            }
            Button("新建分类", systemImage: "folder.badge.plus") {
                categoryName = ""
                moving = targets
            }
        }
    }

    @ViewBuilder
    private func bookMenuActions(_ targets: [Book]) -> some View {
        categoryMenu(targets)
        Divider()
        Button("分享", systemImage: "square.and.arrow.up") { actions.share(targets) }
            .disabled(!targets.contains { $0.file != nil })
        Button("导出高亮与笔记", systemImage: "highlighter") { actions.shareAnnotations(targets, in: modelContext) }
        Divider()
        Button("删除", systemImage: "trash", role: .destructive) { deleting = targets }
    }

    @ViewBuilder
    private func bookToolbarActions(_ targets: [Book]) -> some View {
        categoryMenu(targets)
        Button("分享", systemImage: "square.and.arrow.up") { actions.share(targets) }
            .disabled(!targets.contains { $0.file != nil })
        Button("导出高亮与笔记", systemImage: "highlighter") { actions.shareAnnotations(targets, in: modelContext) }
        Button("删除", systemImage: "trash", role: .destructive) { deleting = targets }
    }

    private func assign(_ targets: [Book], to category: BookCategory?) {
        actions.perform {
            try BookCategories.assign(targets, to: category, in: modelContext)
            endSelecting()
        }
    }

    private func endSelecting() {
        selection = []
        isSelecting = false
    }
}
