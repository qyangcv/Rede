import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let readers = ReaderWindowStore()
    private let searchMenu = NSMenu()
    private var helpMenuObservation: NSKeyValueObservation?
    private var isUpdatingMenus = false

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

        reconcileMainMenu(menu)
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(menuItemDidUpdate(_:)),
                                                   name: name, object: nil)
        }
    }

    @objc private func menuItemDidUpdate(_ notification: Notification) {
        guard !isUpdatingMenus,
              let menu = notification.object as? NSMenu else { return }
        var rootMenu = menu
        while let parent = rootMenu.supermenu { rootMenu = parent }
        guard rootMenu === NSApp.mainMenu else { return }
        reconcileMainMenu(rootMenu)
    }

    private func reconcileMainMenu(_ mainMenu: NSMenu) {
        guard !isUpdatingMenus else { return }
        isUpdatingMenus = true
        defer { isUpdatingMenus = false }

        updateMenuTitles(in: mainMenu)

        if let windowsMenu = NSApp.windowsMenu {
            relocateCloseItem(in: mainMenu, to: windowsMenu)
            relocateFullScreenItem(in: mainMenu, to: windowsMenu)
        }

        orderTopLevelMenus(in: mainMenu)
    }

    private func updateMenuTitles(in menu: NSMenu) {
        for item in menu.items {
            if item.title.hasSuffix("…") {
                item.title = String(item.title.dropLast())
            } else if item.title.hasSuffix("...") {
                item.title = String(item.title.dropLast(3))
            }
            if let submenu = item.submenu {
                updateMenuTitles(in: submenu)
            }
        }
    }

    private func relocateCloseItem(in mainMenu: NSMenu, to windowsMenu: NSMenu) {
        guard let (topItem, sourceMenu, closeItem) = findMenuItem(in: mainMenu, matching: { item in
            item.action == #selector(NSWindow.performClose(_:))
                && item.keyEquivalent == "w"
                && item.keyEquivalentModifierMask == .command
        }) else { return }

        if closeItem.title != "关闭窗口" { closeItem.title = "关闭窗口" }

        if sourceMenu !== windowsMenu {
            let closeIndex = sourceMenu.index(of: closeItem)
            if closeIndex + 1 < sourceMenu.numberOfItems,
               let next = sourceMenu.item(at: closeIndex + 1),
               next.keyEquivalent == "w",
               next.keyEquivalentModifierMask == [.command, .option] {
                sourceMenu.removeItem(next)
            }
            sourceMenu.removeItem(closeItem)
            let targetIndex = windowsMenu.items.firstIndex {
                $0.action == #selector(NSWindow.performMiniaturize(_:))
            } ?? 0
            windowsMenu.insertItem(closeItem, at: targetIndex)
            removeTopMenuIfEmpty(topItem, in: mainMenu)
        }

        ensureCloseAllItem(after: closeItem, in: windowsMenu)
    }

    private func relocateFullScreenItem(in mainMenu: NSMenu, to windowsMenu: NSMenu) {
        guard let (topItem, sourceMenu, fullScreenItem) = findMenuItem(in: mainMenu, matching: { item in
            item.action == #selector(NSWindow.toggleFullScreen(_:))
        }) else { return }

        if sourceMenu !== windowsMenu {
            sourceMenu.removeItem(fullScreenItem)
            let targetIndex = fullScreenInsertionIndex(in: windowsMenu)
            windowsMenu.insertItem(fullScreenItem, at: targetIndex)
            removeTopMenuIfEmpty(topItem, in: mainMenu)
        }
    }

    private func fullScreenInsertionIndex(in windowsMenu: NSMenu) -> Int {
        let anchors: [Selector] = [
            #selector(NSWindow.performZoom(_:)),
            #selector(NSWindow.performMiniaturize(_:)),
            #selector(closeAllWindows(_:)),
            #selector(NSWindow.performClose(_:))
        ]
        for selector in anchors {
            if let index = windowsMenu.items.firstIndex(where: { $0.action == selector }) {
                return index + 1
            }
        }
        return 0
    }

    private func findMenuItem(in mainMenu: NSMenu, matching predicate: (NSMenuItem) -> Bool) -> (NSMenuItem, NSMenu, NSMenuItem)? {
        for (index, topItem) in mainMenu.items.enumerated() where index > 0 {
            guard let submenu = topItem.submenu else { continue }
            if let found = submenu.items.first(where: predicate) {
                return (topItem, submenu, found)
            }
        }
        return nil
    }

    private func removeTopMenuIfEmpty(_ topItem: NSMenuItem, in mainMenu: NSMenu) {
        guard let submenu = topItem.submenu, submenu !== NSApp.windowsMenu else { return }
        if submenu.items.allSatisfy({ $0.isSeparatorItem || $0.isHidden }) {
            mainMenu.removeItem(topItem)
        }
    }

    private func orderTopLevelMenus(in mainMenu: NSMenu) {
        let preferred = ["书库", "阅读"]
        var insertionIndex = 1
        for title in preferred {
            guard let currentIndex = mainMenu.items.firstIndex(where: { $0.title == title && $0.submenu != nil }),
                  insertionIndex < mainMenu.numberOfItems else { continue }
            if currentIndex != insertionIndex {
                let item = mainMenu.items[currentIndex]
                mainMenu.removeItem(at: currentIndex)
                mainMenu.insertItem(item, at: insertionIndex)
            }
            insertionIndex += 1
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
