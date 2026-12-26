import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let readers = ReaderWindowStore()
    private let searchMenu = NSMenu()
    private var helpMenuObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .background) {
            PdfConversionCache.pruneExpired()
        }
        helpMenuObservation = NSApp.observe(\.helpMenu, options: [.initial]) { [weak self] app, _ in
            MainActor.assumeIsolated {
                guard let self, app.helpMenu !== self.searchMenu else { return }
                app.helpMenu = self.searchMenu
            }
        }

        guard let menu = NSApp.mainMenu else { return }

        updateMenuTitles(in: menu)
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(menuItemDidUpdate(_:)),
                                                   name: name, object: nil)
        }
    }

    @objc private func menuItemDidUpdate(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu,
              let index = notification.userInfo?["NSMenuItemIndex"] as? Int,
              let item = menu.item(at: index) else { return }
        var rootMenu = menu
        while let parent = rootMenu.supermenu { rootMenu = parent }
        guard rootMenu === NSApp.mainMenu else { return }
        updateMenuTitle(of: item)
    }

    private func updateMenuTitles(in menu: NSMenu) {
        for item in menu.items {
            updateMenuTitle(of: item)
        }
    }

    private func updateMenuTitle(of item: NSMenuItem) {
        if item.title.hasSuffix("…") {
            item.title = String(item.title.dropLast())
        } else if item.title.hasSuffix("...") {
            item.title = String(item.title.dropLast(3))
        }
        if item.action == #selector(NSWindow.performClose(_:)),
           item.keyEquivalent == "w",
           item.keyEquivalentModifierMask == .command {
            if item.title != "关闭窗口" { item.title = "关闭窗口" }
            if let menu = item.menu {
                ensureCloseAllItem(after: item, in: menu)
            }
        }
        if let submenu = item.submenu {
            if item.menu === NSApp.mainMenu, submenu.item(withTitle: LibraryDisplayCommands.layoutMenuTitle) != nil {
                if submenu.title != "书库" { submenu.title = "书库" }
                if item.title != "书库" { item.title = "书库" }
            }
            updateMenuTitles(in: submenu)
        }
    }

    private func ensureCloseAllItem(after closeItem: NSMenuItem, in menu: NSMenu) {
        let closeIndex = menu.index(of: closeItem)
        guard closeIndex >= 0 else { return }
        if closeIndex + 1 < menu.numberOfItems,
           let next = menu.item(at: closeIndex + 1),
           next.keyEquivalent == "w",
           next.keyEquivalentModifierMask == [.command, .option] {
            if next.title != "全部关闭" { next.title = "全部关闭" }
            if !next.isAlternate { next.isAlternate = true }
            if next.action != #selector(closeAllWindows(_:)) { next.action = #selector(closeAllWindows(_:)) }
            if next.target !== self { next.target = self }
            return
        }
        let closeAll = NSMenuItem(
            title: "全部关闭",
            action: #selector(closeAllWindows(_:)),
            keyEquivalent: "w"
        )
        closeAll.keyEquivalentModifierMask = [.command, .option]
        closeAll.isAlternate = true
        closeAll.target = self
        menu.insertItem(closeAll, at: closeIndex + 1)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeAllWindows(_:)) {
            return NSApp.windows.contains {
                ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.closable)
            }
        }
        return true
    }

    @objc private func closeAllWindows(_ sender: Any?) {
        for window in NSApp.windows where window.isVisible || window.isMiniaturized {
            if window.styleMask.contains(.closable) { window.performClose(nil) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        readers.saveOpenBooks()
        readers.flushAll()
        guard SyncMonitor.shared.needsExport else { return .terminateNow }
        for window in sender.windows { window.orderOut(nil) }
        SyncMonitor.shared.waitForExport(timeout: 10) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
