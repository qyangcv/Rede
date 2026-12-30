import Foundation

nonisolated enum WorkspaceEditOperation: Equatable, Sendable {
    case replaceText(entryID: EntryID, text: String)
    case addText(
        path: String,
        mediaType: String,
        text: String,
        encoding: TextEncoding = .utf8,
        hasBOM: Bool = false,
        lineEnding: LineEnding = .lf
    )
    case addBinary(path: String, mediaType: String, data: Data)
    case replaceBinary(entryID: EntryID, data: Data)
    case remove(entryID: EntryID)
    case rename(entryID: EntryID, newPath: String)
}

nonisolated struct WorkspaceEdit: Equatable, Sendable {
    let id: UUID
    let label: String
    let operations: [WorkspaceEditOperation]

    init(id: UUID = UUID(), label: String, operations: [WorkspaceEditOperation]) {
        self.id = id
        self.label = label
        self.operations = operations
    }

    static func updateText(entryID: EntryID, text: String, label: String = "编辑文本") -> WorkspaceEdit {
        WorkspaceEdit(label: label, operations: [.replaceText(entryID: entryID, text: text)])
    }
}

nonisolated enum WorkspaceError: LocalizedError, Sendable {
    case entryNotFound(EntryID)
    case pathAlreadyExists(String)
    case invalidPath(String)
    case entryNotEditable(String)
    case editingBlocked([EpubRestriction])
    case draftRestoreFailed(String)

    var errorDescription: String? {
        switch self {
        case .entryNotFound(let id):
            return "工作区中不存在条目：\(id.uuidString)"
        case .pathAlreadyExists(let path):
            return "目标路径已存在：\(path)"
        case .invalidPath(let path):
            return "无效的归档路径：\(path)"
        case .entryNotEditable(let path):
            return "该条目不可编辑：\(path)"
        case .editingBlocked(let restrictions):
            return restrictions.compactMap(\.errorDescription).joined(separator: " ")
        case .draftRestoreFailed(let detail):
            return "草稿恢复失败：\(detail)"
        }
    }
}
