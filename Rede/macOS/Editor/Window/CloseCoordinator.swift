import AppKit

enum EditorCloseState: Equatable {
    case open
    case confirming
    case closing
}

enum EditorCloseDecision {
    case save
    case discard
    case cancel
}

enum EditorClosePrompt {
    @MainActor
    static func confirmUnsavedChanges(
        bookName: String,
        on window: NSWindow
    ) async -> EditorCloseDecision {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "是否保存对“\(bookName)”的更改？"
        alert.informativeText = "如果不保存，最近的修改将会丢失。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不保存")
        alert.buttons[2].hasDestructiveAction = true

        let response = await alert.beginSheetModal(for: window)
        switch response {
        case .alertFirstButtonReturn:
            return .save
        case .alertThirdButtonReturn:
            return .discard
        default:
            return .cancel
        }
    }

    @MainActor
    static func confirmDiscardForBookDeletion(
        bookNames: [String],
        on window: NSWindow?
    ) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if bookNames.count == 1, let name = bookNames.first {
            alert.messageText = "“\(name)”正在编辑器中打开且有未保存的更改"
            alert.informativeText = "删除书籍将关闭编辑器并丢弃所有未保存的修改。"
        } else {
            alert.messageText = "\(bookNames.count) 本书籍正在编辑器中打开且有未保存的更改"
            alert.informativeText = "删除这些书籍将关闭对应的编辑器并丢弃所有未保存的修改。"
        }
        alert.addButton(withTitle: "丢弃更改并删除")
        alert.buttons[0].hasDestructiveAction = true
        alert.addButton(withTitle: "取消")

        let response: NSApplication.ModalResponse
        if let window {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        return response == .alertFirstButtonReturn
    }
}
