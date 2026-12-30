import AppKit
import SwiftUI

@objc protocol EditorCommandActions: AnyObject {
    @objc optional func editorSave(_ sender: Any?)
    @objc optional func editorSaveCopy(_ sender: Any?)
    @objc optional func editorCloseTab(_ sender: Any?)
    @objc optional func editorFind(_ sender: Any?)
    @objc optional func editorFindNext(_ sender: Any?)
    @objc optional func editorFindPrevious(_ sender: Any?)
    @objc optional func editorReplace(_ sender: Any?)
    @objc optional func editorToggleSidebar(_ sender: Any?)
    @objc optional func editorTogglePreview(_ sender: Any?)
    @objc optional func editorToggleDiagnostics(_ sender: Any?)
    @objc optional func editorValidatePackage(_ sender: Any?)
    @objc optional func editorZoomIn(_ sender: Any?)
    @objc optional func editorZoomOut(_ sender: Any?)
    @objc optional func editorResetZoom(_ sender: Any?)
    @objc optional func editorNextDiagnostic(_ sender: Any?)
    @objc optional func editorPreviousDiagnostic(_ sender: Any?)
}

struct EditorMenuCommands: View {
    let state: EditorCommandState

    var body: some View {
        Button("保存") {
            NSApp.sendAction(#selector(EditorCommandActions.editorSave(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("s", modifiers: .command) : nil)
        .disabled(!state.canSave || state.isSaving)

        Button("保存副本") {
            NSApp.sendAction(#selector(EditorCommandActions.editorSaveCopy(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("s", modifiers: [.command, .shift]) : nil)
        .disabled(!state.canSaveCopy || state.isSaving)

        Button("关闭标签页") {
            NSApp.sendAction(#selector(EditorCommandActions.editorCloseTab(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("w", modifiers: [.command, .shift]) : nil)
        .disabled(!state.canCloseTab)

        Divider()

        Button("查找") {
            NSApp.sendAction(#selector(EditorCommandActions.editorFind(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("f", modifiers: .command) : nil)
        .disabled(!state.canFind)

        Button("查找下一个") {
            NSApp.sendAction(#selector(EditorCommandActions.editorFindNext(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("g", modifiers: .command) : nil)
        .disabled(!state.canFind)

        Button("查找上一个") {
            NSApp.sendAction(#selector(EditorCommandActions.editorFindPrevious(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("g", modifiers: [.command, .shift]) : nil)
        .disabled(!state.canFind)

        Button("查找与替换") {
            NSApp.sendAction(#selector(EditorCommandActions.editorReplace(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("f", modifiers: [.command, .option]) : nil)
        .disabled(!state.canFind)

        Divider()

        Button("校验 EPUB") {
            NSApp.sendAction(#selector(EditorCommandActions.editorValidatePackage(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("k", modifiers: [.command, .shift]) : nil)
        .disabled(!state.hasActiveEditor)

        Button("下一个诊断问题") {
            NSApp.sendAction(#selector(EditorCommandActions.editorNextDiagnostic(_:)), to: nil, from: nil)
        }
        .disabled(!state.hasDiagnostics)

        Button("上一个诊断问题") {
            NSApp.sendAction(#selector(EditorCommandActions.editorPreviousDiagnostic(_:)), to: nil, from: nil)
        }
        .disabled(!state.hasDiagnostics)

        Divider()

        Button(state.sidebarVisible ? "隐藏侧边栏" : "显示侧边栏") {
            NSApp.sendAction(#selector(EditorCommandActions.editorToggleSidebar(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("b", modifiers: .command) : nil)
        .disabled(!state.hasActiveEditor)

        Button(state.previewVisible ? "隐藏预览" : "显示预览") {
            NSApp.sendAction(#selector(EditorCommandActions.editorTogglePreview(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("p", modifiers: [.command, .option]) : nil)
        .disabled(!state.hasActiveEditor)

        Button(state.diagnosticsVisible ? "隐藏诊断面板" : "显示诊断面板") {
            NSApp.sendAction(#selector(EditorCommandActions.editorToggleDiagnostics(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("m", modifiers: [.command, .shift]) : nil)
        .disabled(!state.hasActiveEditor)

        Divider()

        Button("增大代码字号") {
            NSApp.sendAction(#selector(EditorCommandActions.editorZoomIn(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("+", modifiers: .command) : nil)
        .disabled(!state.hasActiveEditor)

        Button("减小代码字号") {
            NSApp.sendAction(#selector(EditorCommandActions.editorZoomOut(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("-", modifiers: .command) : nil)
        .disabled(!state.hasActiveEditor)

        Button("重置代码字号") {
            NSApp.sendAction(#selector(EditorCommandActions.editorResetZoom(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(state.hasActiveEditor ? KeyboardShortcut("0", modifiers: .command) : nil)
        .disabled(!state.hasActiveEditor)
    }
}
