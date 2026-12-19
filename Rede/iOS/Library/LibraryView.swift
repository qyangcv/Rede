import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import ZIPFoundation

private enum LibraryDropdown: Equatable {
    case categories, more
    case book(Book.ID)
}

struct LibraryView: View {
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
    @State private var categoryID: UUID?
    @State private var categoryPanel: LibraryCategoryPanel?
    @Bindable private var settings = Settings.shared
    @State private var isImporting = false
    @State private var importProgress: ImportProgress?
    @State private var showSettings = false
    @State private var errors: [String] = []
    @State private var pendingDeletion: PendingDeletion?
    @State private var isSelecting = false
    @State private var selection: Set<Book.ID> = []
    @State private var bookToEdit: Book?
    @State private var bookToShowInfo: Book?
    @State private var shareItem: ShareItem?

    var body: some View {
        NavigationStack {
            ZStack {
                switch settings.libraryLayout {
                case .grid:
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 0, alignment: .top)], spacing: 8) {
                            ForEach(sortedBooks) { book in
                                bookButton(for: book, size: .atTouch(matchAnchorWidth: true)) { open in
                                    BookCard(book: book, isSelected: open)
                                        .overlay(alignment: .topTrailing) {
                                            if isSelecting { selectionMark(for: book).padding(4) }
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
                                    if isSelecting { selectionMark(for: book) }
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
            .onChange(of: books.map(\.id), initial: true) {
                Task { BookMerger.merge(in: modelContext) }
            }
            .onChange(of: visibleBooks.map(\.id)) { _, ids in
                selection.formIntersection(ids)
                if ids.isEmpty { isSelecting = false }
            }
            .onChange(of: categories.map(\.id)) { _, ids in
                if let categoryID, !ids.contains(categoryID) {
                    self.categoryID = nil
                    endSelecting()
                }
            }
            .overlay {
                if visibleBooks.isEmpty {
                    ContentUnavailableView {
                        if categoryID == nil {
                            Label("书库是空的", systemImage: "books.vertical")
                        } else {
                            Label("这个分类是空的", systemImage: "folder")
                        }
                    } description: {
                        if categoryID == nil {
                            Text("导入电子书开始阅读")
                        }
                    } actions: {
                        Button("导入书籍") { isImporting = true }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, categoryID == nil ? 0 : 12)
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
                            if let progress = importProgress {
                                ImportProgressRing(progress: progress)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .animation(.easeInOut(duration: 0.25), value: importProgress != nil)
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
            .fileImporter(isPresented: $isImporting, allowedContentTypes: BookImporter.supportedContentTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): importBooks(urls)
                case .failure(let error): errors.append(error.localizedDescription)
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(item: $categoryPanel) { panel in
                LibraryCategories(panel: panel, onMove: endSelecting)
            }
            .sheet(item: $bookToEdit) { book in
                BookInfoEditor(book: book, onSave: save)
            }
            .sheet(item: $bookToShowInfo) { book in
                BookInfoView(book: book)
            }
            .sheet(item: $shareItem) { item in
                ActivityView(items: [item.url]) {
                    if shareItem?.id == item.id { shareItem = nil }
                }
                .presentationDetents([.medium, .large])
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
                .ignoresSafeArea()
            }
            .onChange(of: shareItem?.folder) { oldFolder, _ in
                if let oldFolder { try? FileManager.default.removeItem(at: oldFolder) }
            }
            .onOpenURL { url in
                Task {
                    ImportProgress.begin(&importProgress, count: 1)
                    defer { ImportProgress.advance(&importProgress) }
                    do {
                        open(try await BookImporter.importBook(from: url, into: modelContext))
                    } catch {
                        errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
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
                            onImport: { isImporting = true },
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
            } else if !errors.isEmpty {
                LibraryAlert(title: "操作失败", message: errors.joined(separator: "\n"),
                             dismiss: { errors = [] })
            }
        }
    }

    private var isShowingAlert: Bool { pendingDeletion != nil || !errors.isEmpty }

    private var shelfTitle: String { selectedCategory?.name ?? BookCategories.libraryName }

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
        if categories.isEmpty {
            title.accessibilityAddTraits(.isHeader)
        } else {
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
            .accessibilityLabel("分类，\(shelfTitle)")
        }
    }

    @ViewBuilder
    private var categoryOptions: some View {
        DropdownRow(title: BookCategories.libraryName, detail: String(books.count), selected: categoryID == nil) {
            categoryID = nil
        }
        if !categories.isEmpty {
            DropdownDivider()
        }
        ForEach(categories) { category in
            DropdownRow(title: category.name, detail: String(category.books?.count ?? 0), selected: categoryID == category.id) {
                categoryID = category.id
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
                Button(shareTitle(selection.count), systemImage: "square.and.arrow.up") { share(Array(selection)) }
                Spacer()
                Button("删除", systemImage: "trash", role: .destructive) { confirmDeletion(of: selectedBooks) }
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private func selectionMark(for book: Book) -> some View {
        let selected = selection.contains(book.id)
        return Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected ? .white : .secondary, selected ? Color.accentColor : .clear)
            .background(.regularMaterial, in: Circle())
    }

    private var selectedBooks: [Book] {
        visibleBooks.filter { selection.contains($0.id) }
    }

    private var selectedCategory: BookCategory? {
        categories.first { $0.id == categoryID }
    }

    private var visibleBooks: [Book] {
        guard let categoryID else { return books }
        return books.filter { $0.category?.id == categoryID }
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
            DropdownRow(title: "显示简介", systemImage: "info.circle") { bookToShowInfo = book }
            DropdownRow(title: "编辑信息", systemImage: "pencil") { bookToEdit = book }
        }
        DropdownRow(title: "移至分类", systemImage: "folder") { categoryPanel = .move(targets.map(\.id)) }
        if multiple || book.file != nil {
            DropdownRow(title: shareTitle(targets.count), systemImage: "square.and.arrow.up") { share(targets.map(\.id)) }
        }
        DropdownDivider()
        DropdownRow(title: multiple ? "删除 \(targets.count) 本" : "删除", systemImage: "trash", role: .destructive) {
            confirmDeletion(of: targets)
        }
    }

    private func shareTitle(_ count: Int) -> String {
        count > 1 ? "分享 \(count) 本" : "分享"
    }

    private func share(_ ids: [Book.ID]) {
        do {
            let books = try modelContext.books(ids).filter { $0.file != nil }
            shareItem = try ShareItem(books: books)
        } catch {
            errors.append(error.localizedDescription)
        }
    }

    private func save() {
        do {
            try modelContext.save()
        } catch {
            errors.append(error.localizedDescription)
        }
    }

    private func confirmDeletion(of books: [Book]) {
        guard let first = books.first else { return }
        let title = books.count > 1 ? "删除选中的 \(books.count) 本书？" : "删除：\(first.name)？"
        pendingDeletion = PendingDeletion(books: books, title: title,
                                          message: BookRemover.deleteMessage(for: books, in: modelContext))
    }

    private func delete(_ books: [Book]) {
        withAnimation {
            for book in books {
                do {
                    try BookRemover.remove(book, from: modelContext)
                } catch {
                    errors.append("\(book.name)：\(error.localizedDescription)")
                }
            }
        }
        if isSelecting { endSelecting() }
    }

    private func open(_ book: Book) {
        do {
            try session.open(book, context: modelContext)
        } catch {
            errors.append(error.localizedDescription)
        }
    }

    private func importBooks(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        ImportProgress.begin(&importProgress, count: urls.count)
        let category = selectedCategory
        Task {
            let newErrors = await BookImporter.importBooks(from: urls, into: modelContext, category: category) {
                ImportProgress.advance(&importProgress)
            }
            errors += newErrors
        }
    }
}

private struct ShareItem: Identifiable {
    let url: URL
    let folder: URL
    var id: URL { url }

    init?(books: [Book]) throws {
        guard let first = books.first else { return nil }
        folder = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let content = books.count == 1 ? folder : folder.appending(component: "Rede 分享", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
            if books.count == 1 {
                url = content.appending(component: first.exportName)
                try first.epubData().write(to: url)
            } else {
                var batch = BookExport(folder: content)
                for book in books {
                    try batch.write(book.epubData(), named: book.exportName)
                }
                url = folder.appending(component: content.lastPathComponent + ".zip")
                try FileManager.default.zipItem(at: content, to: url, compressionMethod: .none)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
