import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SaveCopyRequest: Identifiable {
    let id = UUID()
    let defaultBookName: String
    let defaultFileName: String
    let snapshot: WorkspaceSnapshot
}

struct SaveBlockedInfo: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let affectedChapters: [String]
}

struct PositionShiftInfo: Identifiable {
    let id = UUID()
    let message: String
}

struct RemoteConflictInfo: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct DraftRecoveryBanner: View {
    let updatedAt: Date
    let modifiedCount: Int
    let baseDigestMismatch: Bool
    let onRestore: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: baseDigestMismatch ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                .macIcon(.inlineMeta)
                .foregroundStyle(baseDigestMismatch ? .orange : .accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(baseDigestMismatch
                     ? "发现未保存的本地恢复草稿（原书版本已更新，恢复后仅支持保存副本）"
                     : "发现上次未保存的本地恢复草稿（请先选择恢复或丢弃再继续编辑）")
                    .font(.callout.weight(.medium))
                Text("\(modifiedCount) 个文件有未保存更改 · 更新于 \(updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("丢弃草稿", role: .destructive, action: onDiscard)
                .controlSize(.small)
            Button(baseDigestMismatch ? "恢复为副本草稿" : "恢复草稿", action: onRestore)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background((baseDigestMismatch ? Color.orange : Color.accentColor).opacity(0.1), ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

struct BaseMismatchRecoveryBanner: View {
    let onSaveCopy: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .macIcon(.inlineMeta)
                .foregroundStyle(.orange)
            Text("当前已从旧版本草稿恢复，原书在外部已更新，禁止原地覆盖。请使用“保存副本”导出或另存为新书。")
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer()
            Button("保存副本…", action: onSaveCopy)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12), ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

struct EditorSaveCopySheet: View {
    let request: SaveCopyRequest
    let onExportFile: (WorkspaceSnapshot, URL) async throws -> Void
    let onAddAsNewBook: (WorkspaceSnapshot, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copyTitle: String
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(
        request: SaveCopyRequest,
        onExportFile: @escaping (WorkspaceSnapshot, URL) async throws -> Void,
        onAddAsNewBook: @escaping (WorkspaceSnapshot, String) async throws -> Void
    ) {
        self.request = request
        self.onExportFile = onExportFile
        self.onAddAsNewBook = onAddAsNewBook
        _copyTitle = State(initialValue: "\(request.defaultBookName)（副本）")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("保存副本")
                .font(.headline)

            Text("将当前编辑后的 EPUB 导出为独立文件，或作为一本新书添加到 Rede 书库（不会影响原书的阅读记录与标注）。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("新书书名")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("书名", text: $copyTitle)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isWorking)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Spacer()
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("导出 EPUB 文件…") {
                    exportToFile()
                }
                .disabled(isWorking)
                Button("另存为新书") {
                    saveAsNewBook()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isWorking)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func exportToFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.epub]
        panel.nameFieldStringValue = request.defaultFileName
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await onExportFile(request.snapshot, url)
                isWorking = false
                dismiss()
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func saveAsNewBook() {
        let trimmed = copyTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "\(request.defaultBookName)（副本）" : trimmed
        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await onAddAsNewBook(request.snapshot, finalName)
                isWorking = false
                dismiss()
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct EditorSaveBlockedSheet: View {
    let info: SaveBlockedInfo
    let onSaveCopy: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(info.title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)

            Text(info.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !info.affectedChapters.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("受影响的章节：")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(info.affectedChapters, id: \.self) { path in
                                Text(path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxHeight: 110)
                    .padding(8)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack {
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存副本…") {
                    dismiss()
                    onSaveCopy()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct EditorPositionShiftSheet: View {
    let info: PositionShiftInfo
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("阅读进度将自动调整", systemImage: "bookmark.circle")
                .font(.headline)

            Text(info.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("取消", role: .cancel) {
                    dismiss()
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("继续保存") {
                    dismiss()
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

struct EditorRemoteConflictSheet: View {
    let info: RemoteConflictInfo
    let onSaveCopy: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(info.title, systemImage: "exclamationmark.icloud.fill")
                .font(.headline)
                .foregroundStyle(.red)

            Text(info.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("关闭", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存副本…") {
                    dismiss()
                    onSaveCopy()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
