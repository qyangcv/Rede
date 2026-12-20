import SwiftData
import SwiftUI

private nonisolated struct CacheStorageRow: Identifiable {
    let id: CacheKind
    let bytes: Int64
    var name: String { id.rawValue }
}

private nonisolated struct IndexStorageRow: Identifiable {
    let id: String
    let name: String
    let bytes: Int64
}

struct CacheStorageView: View {
    let manager: StorageManager
    @Query private var books: [Book]
    @State private var selected: Set<CacheKind> = []
    @State private var selectedIDs: Set<String> = []
    @State private var sort: [KeyPathComparator<CacheStorageRow>] = []
    @State private var indexSort = [KeyPathComparator(\IndexStorageRow.bytes, order: .reverse)]
    @State private var showingIndexes = false
    @State private var cleaning = false
    @State private var failure: String?

    private var kinds: [CacheStorageRow] {
        CacheKind.allCases.map { CacheStorageRow(id: $0, bytes: manager.size(of: $0)) }
            .filter { $0.bytes > 0 }
            .sorted(using: sort)
    }

    var body: some View {
        Group {
            if showingIndexes {
                indexes
            } else {
                caches
            }
        }
        .onChange(of: manager.expired > 0, initial: true) { _, expired in
            if expired { selected.insert(.expired) }
        }
        .onChange(of: kinds.map(\.id)) { _, ids in selected.formIntersection(ids) }
        .onChange(of: manager.indexSizes.keys) { _, ids in
            selectedIDs.formIntersection(ids)
            if ids.isEmpty { showingIndexes = false }
        }
        .interactiveDismissDisabled(cleaning)
        .alert("清理未完成", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var caches: some View {
        let rows = kinds
        return StorageTablePane(title: "缓存", count: rows.count, unit: "项", bytes: manager.caches,
                                selectedCount: selected.count,
                                selectedBytes: selected.reduce(0) { $0 + manager.size(of: $1) },
                                busy: cleaning, actionTitle: "清除", action: { clear(selected) }) {
            Table(rows, selection: $selected, sortOrder: $sort) {
                TableColumn("类型", value: \.name) { row in
                    HStack {
                        Text(row.name)
                        if row.id == .indexes {
                            Button("管理…") { showingIndexes = true }
                                .buttonStyle(.link)
                        }
                    }
                }
                .width(min: 116, ideal: 118)
                TableColumn("说明") { row in
                    Text(row.id.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(row.id.detail)
                }
                .width(min: 160, ideal: 245)
                TableColumn("大小", value: \.bytes) { row in
                    Text(storageSize(row.bytes))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 74, ideal: 76)
            }
            .tableStyle(.inset)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView("没有可清除的缓存", systemImage: "internaldrive")
                }
            }
            .contextMenu(forSelectionType: CacheKind.self) { ids in
                if ids == [.indexes] {
                    Button("管理…") { showingIndexes = true }
                }
                if !ids.isEmpty {
                    Button("清除缓存") { clear(ids) }
                }
            } primaryAction: { ids in
                if ids == [.indexes] { showingIndexes = true }
            }
        }
    }

    private var indexes: some View {
        let names = Dictionary(books.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let rows = manager.indexSizes.map { id, bytes in
            IndexStorageRow(id: id, name: names[id] ?? "未匹配的书籍 · \(id)", bytes: bytes)
        }.sorted(using: indexSort)
        return StorageTablePane(title: "搜索索引", count: rows.count, unit: "项",
                                bytes: manager.indexSizes.values.reduce(0, +), selectedCount: selectedIDs.count,
                                selectedBytes: selectedIDs.reduce(0) { $0 + manager.indexSizes[$1, default: 0] },
                                back: { showingIndexes = false }, busy: cleaning,
                                actionTitle: "清除", action: { clear([.indexes], ids: selectedIDs) }) {
            Table(rows, selection: $selectedIDs, sortOrder: $indexSort) {
                TableColumn("书名", value: \.name) { row in Text(row.name).help(row.name) }
                    .width(min: 160, ideal: 320)
                TableColumn("大小", value: \.bytes) { row in
                    Text(storageSize(row.bytes))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 90)
            }
            .tableStyle(.inset)
            .contextMenu(forSelectionType: String.self) { ids in
                if !ids.isEmpty {
                    Button("清除索引") { clear([.indexes], ids: ids) }
                }
            }
        }
    }

    private func clear(_ kinds: Set<CacheKind>, ids: Set<String>? = nil) {
        cleaning = true
        Task {
            defer { cleaning = false }
            do {
                try await manager.clear(kinds, ids: ids)
                if let ids {
                    selectedIDs.subtract(ids)
                } else {
                    selected.subtract(kinds)
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
