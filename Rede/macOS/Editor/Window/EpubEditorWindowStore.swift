import AppKit
import Observation
import SwiftData

nonisolated enum EditorWindowStoreError: LocalizedError, Sendable {
    case operationInProgress

    var errorDescription: String? {
        switch self {
        case .operationInProgress:
            return "正在执行关闭或删除操作，请稍后再试。"
        }
    }
}

@Observable
@MainActor
final class EpubEditorWindowStore {
    let commandState = EditorCommandState()

    private var controllers: [Book.ID: EpubEditorWindowController] = [:]
    private var order: [Book.ID] = []
    private weak var keyController: EpubEditorWindowController?
    private var isTerminating = false
    private var lockedBookIDsForDeletion: Set<Book.ID> = []

    var hasOpenEditors: Bool { !controllers.isEmpty }

    var hasDirtyEditors: Bool {
        controllers.values.contains { $0.isDirty || $0.session.hasInFlightOperations }
    }

    func open(
        book: Book,
        initialTarget: EditorOpenTarget? = nil,
        context: ModelContext,
        readers: ReaderWindowStore
    ) throws {
        guard !isTerminating && !lockedBookIDsForDeletion.contains(book.id) else {
            throw EditorWindowStoreError.operationInProgress
        }

        if let existing = controllers[book.id] {
            if let initialTarget {
                existing.navigate(to: initialTarget)
            } else {
                existing.showWindow(nil)
            }
            promote(book.id)
            return
        }

        let session = try EditorSession(
            book: book,
            initialTarget: initialTarget,
            context: context,
            readers: readers
        )
        let controller = EpubEditorWindowController(
            session: session,
            modelContainer: context.container,
            readers: readers,
            store: self
        )
        controllers[book.id] = controller
        order.append(book.id)
        controller.showWindow(nil)
    }

    func controller(for bookID: Book.ID) -> EpubEditorWindowController? {
        controllers[bookID]
    }

    func hasOpenEditor(for bookID: Book.ID) -> Bool {
        controllers[bookID] != nil
    }

    func hasDirtyEditor(for bookID: Book.ID) -> Bool {
        controllers[bookID]?.isDirty == true
    }

    func confirmAndCloseEditors(for bookIDs: [Book.ID], hostWindow: NSWindow? = nil) async -> Bool {
        let idSet = Set(bookIDs)
        lockedBookIDsForDeletion.formUnion(idSet)
        defer { lockedBookIDsForDeletion.subtract(idSet) }

        let openTargets = bookIDs.compactMap { controllers[$0] }
        if !openTargets.isEmpty {
            for controller in openTargets {
                await controller.session.refreshDirtyStateFromBridge()
            }

            let dirtyTargets = openTargets.filter { $0.isDirty || $0.session.hasInFlightOperations }
            if !dirtyTargets.isEmpty {
                let confirmed = await EditorClosePrompt.confirmDiscardForBookDeletion(
                    bookNames: dirtyTargets.map(\.bookName),
                    on: hostWindow ?? NSApp.keyWindow
                )
                guard confirmed else { return false }
            }

            for controller in openTargets {
                await controller.forceCloseAndDiscardAsync(deletePersistedState: true)
            }
        }
        return true
    }

    func cleanupPersistedStateIfNoBookRemains(for bookIDs: [Book.ID], in context: ModelContext) {
        for id in Set(bookIDs) {
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            if (try? context.fetchCount(descriptor)) == 0 {
                EditorStateStore.shared.remove(for: id)
            }
        }
    }

    func beginTermination() {
        isTerminating = true
    }

    func confirmAndCloseAllEditors(forTermination: Bool = false) async -> Bool {
        if forTermination {
            isTerminating = true
        }
        while let nextID = order.last(where: { controllers[$0] != nil }),
              let controller = controllers[nextID] {
            let closed = await controller.requestCloseForBatchOperation()
            if !closed {
                if forTermination {
                    isTerminating = false
                }
                return false
            }
        }
        return true
    }

    func isEditorWindow(_ window: NSWindow) -> Bool {
        controllers.values.contains { $0.window === window }
    }

    func handleKeyWindowChange(controller: EpubEditorWindowController) {
        keyController = controller
        promote(controller.bookID)
        controller.populateCommandState(commandState)
    }

    func handleWindowResignKey(controller: EpubEditorWindowController) {
        guard keyController === controller else { return }
        keyController = nil
        commandState.reset()
    }

    func syncCommandStateIfKey(_ controller: EpubEditorWindowController) {
        guard keyController === controller || controller.window?.isKeyWindow == true else { return }
        keyController = controller
        controller.populateCommandState(commandState)
    }

    func handleWindowWillClose(controller: EpubEditorWindowController) {
        if keyController === controller {
            keyController = nil
            commandState.reset()
        }
        if controllers[controller.bookID] === controller {
            controllers.removeValue(forKey: controller.bookID)
        }
        order.removeAll { $0 == controller.bookID }
    }

    private func promote(_ bookID: Book.ID) {
        order.removeAll { $0 == bookID }
        order.append(bookID)
    }
}
