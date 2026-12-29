import SwiftUI
import SwiftData

private enum LibraryDropdown: Equatable {
    case categories, more
    case book(Book.ID)
}

struct LibraryView: View {
    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            PadLibraryView()
        } else {
            PhoneLibraryView()
        }
    }
}

private struct PhoneLibraryView: View {
    private struct PendingDeletion {
        let books: [Book]
        let title: String
        let message: String
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderSession.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @Query private var books: [Book]
    @Query(sort: BookCategories.sortDescriptors) private var categories: [BookCategory]
    @State private var section: LibrarySection = .library
    @State private var categoryPanel: LibraryCategoryPanel?
    @Bindable private var settings = Settings.shared
    @State private var actions = LibraryActions()
    @State private var showSettings = false
    @State private var pendingDeletion: PendingDeletion?
    @State private var isSelecting = false
    @State private var selection: Set<Book.ID> = []

    var body: some View {
        NavigationStack {
            ZStack {
                switch settings.libraryLayout {
                case .grid:
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 0, alignment: .top)], spacing: 8) {
                            ForEach(sortedBooks) { book in
                                bookButton(for: book, size: .atTouch(matchAnchorWidth: true)) { open in
                                    BookCard(book: book, isSelected: open, showsFavorite: !isSelecting)
                                        .overlay(alignment: .topTrailing) {
                                            if isSelecting { BookSelectionMark(selected: selection.contains(book.id)).padding(4) }
                                        }
                                        .padding(8)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                    .dropdownViewport()
                case .list:
                    List {
                        ForEach(sortedBooks) { book in
                            bookButton(for: book, size: .standard()) { open in
                                HStack(spacing: 12) {
                                    if isSelecting { BookSelectionMark(selected: selection.contains(book.id)) }
                                    BookRow(book: book, isHighlighted: open)
                                }
                            }
                            .padding(.horizontal, 16)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !isSelecting {
                                    Button("删除", systemImage: "trash") {
                                        confirmDeletion(of: [book])
                                    }
                                    .tint(.red)
                                }
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .listRowSpacing(8)
                    .scrollContentBackground(.hidden)
                    .contentMargins(.vertical, 8, for: .scrollContent)
                }
            }
            .animation(.default, value: settings.librarySorting.key)
            .onChange(of: books.map(\.id), initial: true) { _, ids in
                BookMerger.scheduleIfNeeded(ids, in: modelContext)
            }
            .onChange(of: visibleBooks.map(\.id)) { _, ids in
                selection.formIntersection(ids)
                if ids.isEmpty { isSelecting = false }
            }
            .onChange(of: categories.map(\.id)) { _, ids in
                if case .category(let id) = section, !ids.contains(id) {
                    section = .library
                    endSelecting()
                }
            }
            .overlay {
                if visibleBooks.isEmpty {
                    switch section {
                    case .library:
                        ContentUnavailableView {
                            Label("书库是空的", systemImage: "books.vertical")
                        } description: {
                            Text("导入电子书开始阅读")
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
                                .padding(.top, 12)
                        }
                    }
                }
            }
            .navigationTitle(isSelecting ? "已选择 \(selection.count) 本" : shelfTitle)
            .toolbarTitleDisplayMode(.inline)
            .containerBackground(colorScheme == .dark ? Color(.sRGB, white: 0x1A / 255)
                                                      : Color(.systemBackground),
                                 for: .navigation)
            .toolbar {
                if isSelecting {
                    selectionToolbar
                } else {
                    ToolbarItem(placement: .principal) {
                        shelfHeading
                            .padding(.horizontal, 36)
                            .overlay(alignment: .trailing) { LibrarySyncStatus() }
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .topBarLeading) {
                        ZStack {
                            if let progress = actions.importProgress {
                                ImportProgressRing(progress: progress)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .animation(.easeInOut(duration: 0.25), value: actions.importProgress != nil)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .topBarTrailing) {
                        DropdownButton(item: LibraryDropdown.more, alignment: .trailing, size: .standard(244)) { _ in
                            Label("更多", systemImage: "ellipsis")
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            .modifier(LibrarySheets(actions: actions, category: selectedCategory, open: open))
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(item: $categoryPanel) { panel in
                LibraryCategories(panel: panel, onMove: endSelecting)
            }
            .fullScreenCover(isPresented: Binding(get: { session.reader != nil },
                                                  set: { if !$0 { session.close() } })) {
                ReaderScreen()
            }
        }
        .dropdownHost(background: Color(uiColor: .secondarySystemGroupedBackground)) { (menu: LibraryDropdown) in
            switch menu {
            case .categories:
                categoryOptions
            case .book(let id):
                if let book = visibleBooks.first(where: { $0.id == id }) {
                    bookMenu(for: book)
                }
            case .more:
                LibraryMenu(sort: Binding { settings.librarySorting.key } set: {
                                settings.librarySorting = LibrarySorting(key: $0)
                            },
                            layout: $settings.libraryLayout,
                            appearance: $settings.appearance,
                            onImport: { actions.isImporting = true },
                            onSelect: { isSelecting = true },
                            onSettings: { showSettings = true })
            }
        }
        .allowsHitTesting(!isShowingAlert)
        .accessibilityHidden(isShowingAlert)
        .overlay {
            if let pendingDeletion {
                LibraryAlert(title: pendingDeletion.title, message: pendingDeletion.message,
                             onDelete: { delete(pendingDeletion.books) },
                             dismiss: { self.pendingDeletion = nil })
            } else if !actions.errors.isEmpty {
                LibraryAlert(title: "操作失败", message: actions.errors.joined(separator: "\n"),
                             dismiss: { actions.errors = [] })
            }
        }
    }

    private var isShowingAlert: Bool { pendingDeletion != nil || !actions.errors.isEmpty }

    private var shelfTitle: String {
        switch section {
        case .library: BookCategories.libraryName
        case .favorites: BookCategories.favoritesName
        case .category: selectedCategory?.name ?? BookCategories.libraryName
        }
    }

    @ViewBuilder
    private var shelfHeading: some View {
        let name = Text(shelfTitle)
        let title = ViewThatFits(in: .horizontal) {
            name.font(.headline).lineLimit(1)
            name.font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        DropdownButton(item: LibraryDropdown.categories, alignment: .center, size: .standard(228)) { open in
            HStack(spacing: 5) {
                title
                Image(systemName: "chevron.down")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("书库视图，\(shelfTitle)")
    }

    @ViewBuilder
    private var categoryOptions: some View {
        DropdownRow(title: BookCategories.libraryName, detail: String(books.count), selected: section == .library) {
            section = .library
        }
        DropdownRow(title: BookCategories.favoritesName, detail: String(books.count(where: \.isFavorite)),
                    selected: section == .favorites) {
            section = .favorites
        }
        if !categories.isEmpty {
            DropdownDivider()
        }
        ForEach(categories) { category in
            DropdownRow(title: category.name, detail: String(category.books?.count ?? 0),
                        selected: section == .category(category.id)) {
                section = .category(category.id)
            }
        }
        DropdownDivider()
        DropdownRow(title: "管理分类", systemImage: "folder") { categoryPanel = .manage }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("取消", systemImage: "xmark") { endSelecting() }
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem {
            if selection.count == visibleBooks.count {
                Button("取消全选", systemImage: "checklist.checked") { selection = [] }
            } else {
                Button("全选", systemImage: "checklist.unchecked") { selection = Set(visibleBooks.map(\.id)) }
            }
        }
        .sharedBackgroundVisibility(.hidden)
        if !selection.isEmpty {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("移至分类", systemImage: "folder") {
                    categoryPanel = .move(selectedBooks.map(\.id))
                }
                Spacer()
                Button(shareTitle(selection.count), systemImage: "square.and.arrow.up") { actions.share(selectedBooks) }
                Spacer()
                Button("删除", systemImage: "trash", role: .destructive) { confirmDeletion(of: selectedBooks) }
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private var selectedBooks: [Book] {
        visibleBooks.filter { selection.contains($0.id) }
    }

    private var selectedCategory: BookCategory? {
        guard case .category(let id) = section else { return nil }
        return categories.first { $0.id == id }
    }

    private var visibleBooks: [Book] {
        switch section {
        case .library: books
        case .favorites: books.filter(\.isFavorite)
        case .category(let id): books.filter { $0.category?.id == id }
        }
    }

    private var sortedBooks: [Book] {
        visibleBooks.sorted(using: BookComparator(key: settings.librarySorting.key, order: settings.librarySorting.order,
                                                  readingTimes: [:]))
    }

    private func tap(_ book: Book) {
        guard isSelecting else { return open(book) }
        if selection.remove(book.id) == nil { selection.insert(book.id) }
    }

    private func endSelecting() {
        isSelecting = false
        selection = []
    }

    private func bookButton<Label: View>(for book: Book, size: DropdownSize,
                                         @ViewBuilder label: @escaping (Bool) -> Label) -> some View {
        DropdownButton(item: LibraryDropdown.book(book.id), alignment: .center, size: size,
                       trigger: .longPress { tap(book) }, label: label)
            .accessibilityIdentifier("library.book.\(book.name)")
    }

    @ViewBuilder
    private func bookMenu(for book: Book) -> some View {
        let targets = isSelecting && selection.contains(book.id) ? selectedBooks : [book]
        let multiple = targets.count > 1
        if !multiple {
            DropdownRow(title: "显示简介", systemImage: "info.circle") { actions.bookToShowInfo = book }
            DropdownRow(title: "编辑信息", systemImage: "pencil") { actions.bookToEdit = book }
            DropdownRow(title: book.isFavorite ? "取消收藏" : "收藏",
                        systemImage: book.isFavorite ? "star.slash" : "star") {
                actions.perform {
                    book.setFavorite(!book.isFavorite)
                    try modelContext.save()
                }
            }
        }
        DropdownRow(title: "移至分类", systemImage: "folder") { categoryPanel = .move(targets.map(\.id)) }
        if multiple || book.file != nil {
            DropdownRow(title: shareTitle(targets.count), systemImage: "square.and.arrow.up") { actions.share(targets) }
        }
        DropdownDivider()
        DropdownRow(title: multiple ? "删除 \(targets.count) 本" : "删除", systemImage: "trash", role: .destructive) {
            confirmDeletion(of: targets)
        }
    }

    private func shareTitle(_ count: Int) -> String {
        count > 1 ? "分享 \(count) 本" : "分享"
    }

    private func confirmDeletion(of books: [Book]) {
        guard let first = books.first else { return }
        let title = books.count > 1 ? "删除选中的 \(books.count) 本书？" : "删除：\(first.name)？"
        pendingDeletion = PendingDeletion(books: books, title: title,
                                          message: BookRemover.deleteMessage(for: books, in: modelContext))
    }

    private func delete(_ books: [Book]) {
        actions.delete(books, in: modelContext)
        endSelecting()
    }

    private func open(_ book: Book) {
        actions.perform { try session.open(book, context: modelContext) }
    }
}
