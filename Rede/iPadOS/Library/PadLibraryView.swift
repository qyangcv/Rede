import SwiftData
import SwiftUI

enum PadLibrarySection: Hashable {
    case library
    case category(UUID)
}

struct PadLibraryView: View {
    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query private var books: [Book]
    @Query(sort: BookCategories.sortDescriptors) private var categories: [BookCategory]
    @State private var section: PadLibrarySection? = .library
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var actions = LibraryActions()

    private var category: BookCategory? {
        guard case .category(let id) = section else { return nil }
        return categories.first { $0.id == id }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            PadSidebar(categories: categories, section: $section, actions: actions)
                .navigationSplitViewColumnWidth(min: 220, ideal: 256, max: 320)
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    if horizontalSizeClass == .regular {
                        sidebarToggle(placement: .topBarTrailing)
                    }
                }
        } detail: {
            PadShelf(books: books, categories: categories, category: category, actions: actions, open: open)
                .toolbar {
                    if horizontalSizeClass == .regular, columnVisibility == .detailOnly {
                        sidebarToggle(placement: .topBarLeading)
                    }
                }
        }
        .ignoresSafeArea(.keyboard)
        .modifier(LibrarySheets(actions: actions, category: category, open: open))
        .fullScreenCover(isPresented: Binding(get: { session.reader != nil },
                                              set: { if !$0 { session.close() } })) {
            PadReaderScreen()
                .id(session.book?.id)
        }
        .onChange(of: books.map(\.id), initial: true) { _, ids in
            BookMerger.scheduleIfNeeded(ids, in: modelContext)
        }
        .onChange(of: categories.map(\.id)) { _, ids in
            if case .category(let id) = section, !ids.contains(id) {
                section = .library
            }
        }
        .alert("操作失败", isPresented: Binding(get: { !actions.errors.isEmpty },
                                           set: { if !$0 { actions.errors = [] } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(actions.errors.joined(separator: "\n"))
        }
    }

    private func sidebarToggle(placement: ToolbarItemPlacement) -> some ToolbarContent {
        ToolbarItem(placement: placement) {
            let hidden = columnVisibility == .detailOnly
            Button(hidden ? "显示侧边栏" : "隐藏侧边栏", systemImage: "sidebar.left") {
                withAnimation {
                    columnVisibility = hidden ? .all : .detailOnly
                }
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func open(_ book: Book) {
        actions.perform { try session.open(book, context: modelContext) }
    }
}
