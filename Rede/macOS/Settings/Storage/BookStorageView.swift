import AppKit
import SwiftData
import SwiftUI

private nonisolated struct BookStorageRow: Identifiable {
    let id: String
    let name: String
    let author: String
    let size: BookContentSize?
    var bytes: Int64 { size?.bytes ?? -1 }
}

struct BookStorageView: View {
    let manager: StorageManager
    let dismissWindow: DismissWindowAction
    @Environment(\.modelContext) private var context
    @Environment(ReaderWindowStore.self) private var readers
    @Query(sort: \Book.name) private var books: [Book]
    @State private var selection: Set<String> = []
    @State private var search = ""
    @State private var sort = [KeyPathComparator(\BookStorageRow.bytes, order: .reverse)]
    @State private var confirming = false
    @State private var targets: Set<String> = []
    @State private var errorMessage: String?

    private var rows: [BookStorageRow] {
        books.compactMap { book -> BookStorageRow? in
            guard search.isEmpty || book.name.localizedStandardContains(search)
                || book.displayAuthor.localizedStandardContains(search) else { return nil }
            return BookStorageRow(id: book.id, name: book.name, author: book.displayAuthor,
                                  size: manager.bookSizes[book.id])
        }.sorted(using: sort)
    }

    var body: some View {
        let visible = rows
        StorageTablePane(title: "书籍", count: visible.count, unit: "本",
                         bytes: visible.reduce(0) { $0 + ($1.size?.bytes ?? 0) },
                         selectedCount: selection.count,
                         selectedBytes: selection.reduce(0) { $0 + (manager.bookSizes[$1]?.bytes ?? 0) },
                         search: $search, actionTitle: "删除…", action: { requestDeletion(selection) }) {
            table(visible)
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            selection.formIntersection(ids)
        }
        .alert("删除选中的 \(targets.count) 本书？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("删除书籍", role: .destructive) {
                Task { await deleteBooks() }
            }
        } message: {
            let sync = CloudSync.isActive ? "删除将通过 iCloud 同步到其他设备。" : ""
            Text("书籍及其书签、笔记、高亮、阅读记录、进度和 AI 对话都会被删除。\(sync)此操作无法撤销。")
        }
        .alert("操作未完成", isPresented: Binding(get: { errorMessage != nil },
                                             set: { if !$0 { errorMessage = nil } })) {
            Button("好") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func table(_ rows: [BookStorageRow]) -> some View {
        ScrollViewReader { proxy in
            Table(rows, selection: $selection, sortOrder: $sort) {
                TableColumn("书名", value: \.name) { row in Text(row.name).help(row.name) }
                    .width(min: 160, ideal: 240)
                TableColumn("作者", value: \.author) { row in Text(row.author).help(row.author) }
                    .width(min: 72, ideal: 120)
                TableColumn("大小", value: \.bytes) { row in
                    Text(row.size.map { storageSize($0.bytes) } ?? "—")
                        .help(row.size.map { "正文 \($0.text.map(storageSize) ?? "尚未同步") · 封面 \(storageSize($0.cover))" } ?? "")
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 90)
            }
            .tableStyle(.inset)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView(books.isEmpty ? "书库为空" : "没有匹配的书籍",
                                           systemImage: books.isEmpty ? "books.vertical" : "magnifyingglass")
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if !ids.isEmpty {
                    Button("删除书籍…", role: .destructive) { requestDeletion(ids) }
                }
            }
            .onChange(of: search) {
                if let first = rows.first?.id {
                    proxy.scrollTo(first, anchor: .top)
                }
            }
        }
    }

    private func requestDeletion(_ ids: Set<String>) {
        targets = ids
        confirming = true
    }

    private func deleteBooks() async {
        let chosen = books.filter { targets.contains($0.id) }
        let chosenIDs = chosen.map(\.id)
        let editors = (NSApp.delegate as? AppDelegate)?.editors
        if let editors {
            let confirmed = await editors.confirmAndCloseEditors(for: chosenIDs)
            guard confirmed else { return }
        }
        for book in chosen {
            if let window = readers.close(bookID: book.id) {
                dismissWindow(id: RedeApp.readerWindowID, value: window)
            }
        }
        do {
            if context.hasChanges { try context.save() }
            do {
                for book in chosen { try BookRemover.remove(book, from: context) }
            } catch {
                context.rollback()
                throw error
            }
            editors?.cleanupPersistedStateIfNoBookRemains(for: chosenIDs, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
        Task { await manager.refresh() }
    }
}
