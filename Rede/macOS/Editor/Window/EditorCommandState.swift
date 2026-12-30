import Observation

@Observable
@MainActor
final class EditorCommandState {
    var hasActiveEditor = false
    var canSave = false
    var isSaving = false
    var canSaveCopy = false
    var canUndo = false
    var canRedo = false
    var canFind = false
    var canCloseTab = false
    var hasActiveDocument = false
    var sidebarVisible = true
    var previewVisible = true
    var diagnosticsVisible = false
    var hasDiagnostics = false

    func reset() {
        hasActiveEditor = false
        canSave = false
        isSaving = false
        canSaveCopy = false
        canUndo = false
        canRedo = false
        canFind = false
        canCloseTab = false
        hasActiveDocument = false
        sidebarVisible = true
        previewVisible = true
        diagnosticsVisible = false
        hasDiagnostics = false
    }
}
