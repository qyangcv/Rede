import SwiftData
import SwiftUI

struct PadSidebar: View {
    let categories: [BookCategory]
    @Binding var section: LibrarySection?
    let actions: LibraryActions

    @Environment(\.modelContext) private var modelContext
    @State private var renaming: BookCategory?
    @State private var deleting: BookCategory?
    @State private var isNaming = false
    @State private var name = ""
    @State private var showSyncProblem = false

    var body: some View {
        List(selection: $section) {
            NavigationLink(value: LibrarySection.library) {
                Label(BookCategories.libraryName, systemImage: "books.vertical")
            }
            NavigationLink(value: LibrarySection.favorites) {
                Label(BookCategories.favoritesName, systemImage: "star")
            }
            if !categories.isEmpty {
                Section("分类") {
                    ForEach(categories) { category in
                        NavigationLink(value: LibrarySection.category(category.id)) {
                            Label(category.name, systemImage: "folder")
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { deleting = category } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("删除分类")
                            Button { beginNaming(category) } label: {
                                Image(systemName: "pencil")
                            }
                            .accessibilityLabel("重命名")
                        }
                    }
                    .onMove(perform: reorder)
                }
            }
        }
        .listStyle(.sidebar)
        .toolbarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button { beginNaming(nil) } label: {
                    Label("新建分类", systemImage: "folder.badge.plus")
                        .labelStyle(.iconOnly)
                        .mobileIcon(.toolbarAction)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                Spacer()
                if SyncMonitor.shared.hasProblem {
                    Button { showSyncProblem = true } label: {
                        LibrarySyncStatus(role: .toolbarAction, width: 44)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                } else {
                    LibrarySyncStatus(role: .toolbarAction, width: 44)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .alert("iCloud 同步出错", isPresented: $showSyncProblem) {
            Button("好", role: .cancel) {}
        } message: {
            Text(SyncMonitor.shared.summary)
        }
        .onChange(of: SyncMonitor.shared.hasProblem) {
            if !SyncMonitor.shared.hasProblem { showSyncProblem = false }
        }
        .alert(renaming == nil ? "新建分类" : "重命名分类", isPresented: $isNaming) {
            TextField("分类名称", text: $name)
            Button("取消", role: .cancel) {}
            Button(renaming == nil ? "创建" : "保存", action: saveName)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("删除分类“\(deleting?.name ?? "")”？",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { category in
            Button("删除分类", role: .destructive) {
                actions.perform { try BookCategories.remove(category, from: modelContext) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("分类中的书籍将被保留在“我的书库”中。")
        }
    }

    private func beginNaming(_ category: BookCategory?) {
        renaming = category
        name = category?.name ?? ""
        isNaming = true
    }

    private func saveName() {
        actions.perform {
            if let renaming {
                try BookCategories.rename(renaming, to: name, in: modelContext)
            } else {
                let category = try BookCategories.create(named: name, in: modelContext)
                section = .category(category.id)
            }
        }
    }

    private func reorder(from offsets: IndexSet, to destination: Int) {
        var reordered = categories
        reordered.move(fromOffsets: offsets, toOffset: destination)
        actions.perform { try BookCategories.reorder(reordered, in: modelContext) }
    }
}
