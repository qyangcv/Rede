import SwiftUI

private nonisolated struct FontStorageRow: Identifiable {
    let id: String
    let name: String
    let status: String
    let downloading: Bool
    let bytes: Int64
}

struct FontStorageView: View {
    let manager: StorageManager
    @State private var selection: Set<String> = []
    @State private var sort = [KeyPathComparator(\FontStorageRow.bytes, order: .reverse)]
    @State private var confirming = false
    @State private var targets: Set<String> = []
    @State private var failure: String?

    private var rows: [FontStorageRow] {
        let store = FontStore.shared
        return manager.fontSizes.map { id, bytes in
            let font = ReaderFont(rawValue: id)
            let downloading = font.map { store.received[$0] != nil } ?? false
            var status: [String] = []
            if font?.package == nil { status.append("未识别的文件") }
            if Settings.shared.readerStyle.font == font { status.append("使用中") }
            if downloading {
                status.append("下载中")
            } else if let font, store.outdated.contains(font) {
                status.append("有更新")
            }
            return FontStorageRow(id: id, name: font?.name ?? id, status: status.joined(separator: " · "),
                                  downloading: downloading, bytes: bytes)
        }.sorted(using: sort)
    }

    var body: some View {
        let fonts = rows
        let available = Set(fonts.filter { !$0.downloading }.map(\.id))
        StorageTablePane(title: "字体", count: fonts.count, unit: "款", bytes: manager.fonts,
                         selectedCount: selection.count,
                         selectedBytes: selection.reduce(0) { $0 + manager.fontSizes[$1, default: 0] },
                         actionTitle: "删除…", action: { requestDeletion(selection) }) {
            Table(of: FontStorageRow.self, selection: $selection, sortOrder: $sort) {
                TableColumn("字体", value: \.name) { row in
                    HStack {
                        Text(row.name).help(row.name)
                        if !row.status.isEmpty { Text(row.status).foregroundStyle(.secondary) }
                    }
                }
                .width(min: 160, ideal: 320)
                TableColumn("大小", value: \.bytes) { row in
                    Text(storageSize(row.bytes))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 90)
            } rows: {
                ForEach(fonts) { row in
                    TableRow(row).selectionDisabled(row.downloading)
                }
            }
            .tableStyle(.inset)
            .overlay {
                if fonts.isEmpty {
                    ContentUnavailableView("没有已下载的字体", systemImage: "textformat")
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if !ids.isEmpty {
                    Button("删除字体…", role: .destructive) { requestDeletion(ids) }
                        .disabled(!ids.isSubset(of: available))
                }
            }
        }
        .onChange(of: available) { _, ids in selection.formIntersection(ids) }
        .alert("删除选中的 \(targets.count) 款字体？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("删除字体", role: .destructive) { remove() }
        } message: {
            Text(targets.sorted().map { ReaderFont(rawValue: $0)?.name ?? $0 }.joined(separator: "、"))
            if targets.contains(Settings.shared.readerStyle.font.rawValue) { Text("阅读字体将切换为默认字体。") }
            if targets.contains(where: { ReaderFont(rawValue: $0)?.package == nil }) { Text("未识别的文件可能无法重新下载。") }
        }
        .alert("未能删除字体", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func requestDeletion(_ ids: Set<String>) {
        targets = ids
        confirming = true
    }

    private func remove() {
        var errors: [String] = []
        for id in targets {
            do {
                try manager.removeFont(id)
                selection.remove(id)
            } catch {
                errors.append("\(ReaderFont(rawValue: id)?.name ?? id) · \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { failure = errors.joined(separator: "\n") }
        Task { await manager.refresh() }
    }
}
