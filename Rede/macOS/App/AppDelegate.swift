import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let readers = ReaderWindowStore()
    let editors = EpubEditorWindowStore()
    private let searchMenu = NSMenu()
    private var helpMenuObservation: NSKeyValueObservation?
    private var isUpdatingMenus = false
    private var needsMenuReconcile = false
    private var isClosingAll = false
    private var isTerminating = false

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

        if menu === rootMenu {
            scheduleReconcileMainMenu()
            return
        }

        guard let index = notification.userInfo?["NSMenuItemIndex"] as? Int,
              let item = menu.item(at: index) else { return }

        isUpdatingMenus = true
        updateMenuTitle(of: item)
        var relocated = false
        if let windowsMenu = NSApp.windowsMenu {
            if item.action == #selector(NSWindow.performClose(_:))
                || (menu === windowsMenu && item.keyEquivalent == "w") {
                relocated = relocateCloseItem(in: rootMenu, to: windowsMenu) || relocated
            }
            if item.action == #selector(NSWindow.toggleFullScreen(_:)) {
                relocated = relocateFullScreenItem(in: rootMenu, to: windowsMenu) || relocated
            }
        }
        if let topItem = rootMenu.items.first(where: { $0.submenu === menu }) {
            updateTopMenuVisibility(topItem)
        }
        isUpdatingMenus = false

        if relocated {
            scheduleReconcileMainMenu()
        }
    }

    private func scheduleReconcileMainMenu() {
        guard !needsMenuReconcile else { return }
        needsMenuReconcile = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.needsMenuReconcile = false
            if let mainMenu = NSApp.mainMenu {
                self.reconcileMainMenu(mainMenu)
            }
        }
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

        for topItem in mainMenu.items.dropFirst() {
            updateTopMenuVisibility(topItem)
        }
    }

    private func updateTopMenuVisibility(_ topItem: NSMenuItem) {
        guard let submenu = topItem.submenu, submenu !== NSApp.windowsMenu else { return }
        if submenu.numberOfItems == 0 {
            submenu.delegate?.menuNeedsUpdate?(submenu)
        }
        let isEmpty = submenu.items.allSatisfy { $0.isSeparatorItem || $0.isHidden }
        if topItem.isHidden != isEmpty {
            topItem.isHidden = isEmpty
        }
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
        if let submenu = item.submenu {
            updateMenuTitles(in: submenu)
        }
    }

    @discardableResult
    private func relocateCloseItem(in mainMenu: NSMenu, to windowsMenu: NSMenu) -> Bool {
        guard let (sourceMenu, closeItem) = findMenuItem(in: mainMenu, matching: { item in
            item.action == #selector(NSWindow.performClose(_:))
                && item.keyEquivalent == "w"
                && item.keyEquivalentModifierMask == .command
        }) else { return false }

        if closeItem.title != "关闭窗口" { closeItem.title = "关闭窗口" }

        let relocated = sourceMenu !== windowsMenu
        if relocated {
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
        }

        ensureCloseAllItem(after: closeItem, in: windowsMenu)
        return relocated
    }

    @discardableResult
    private func relocateFullScreenItem(in mainMenu: NSMenu, to windowsMenu: NSMenu) -> Bool {
        guard let (sourceMenu, fullScreenItem) = findMenuItem(in: mainMenu, matching: { item in
            item.action == #selector(NSWindow.toggleFullScreen(_:))
        }), sourceMenu !== windowsMenu else { return false }

        sourceMenu.removeItem(fullScreenItem)
        let targetIndex = fullScreenInsertionIndex(in: windowsMenu)
        windowsMenu.insertItem(fullScreenItem, at: targetIndex)
        return true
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

    private func findMenuItem(in mainMenu: NSMenu, matching predicate: (NSMenuItem) -> Bool) -> (NSMenu, NSMenuItem)? {
        for topItem in mainMenu.items.dropFirst() {
            guard let submenu = topItem.submenu else { continue }
            if let found = submenu.items.first(where: predicate) {
                return (submenu, found)
            }
        }
        return nil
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
        guard !isClosingAll else { return }
        isClosingAll = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isClosingAll = false }
            let closedEditors = await self.editors.confirmAndCloseAllEditors()
            guard closedEditors else { return }
            for window in NSApp.windows where (window.isVisible || window.isMiniaturized) && !self.editors.isEditorWindow(window) {
                if window.styleMask.contains(.closable) {
                    window.performClose(nil)
                }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating {
            return .terminateLater
        }
        if editors.hasOpenEditors {
            isTerminating = true
            Task { @MainActor [weak self] in
                guard let self else {
                    sender.reply(toApplicationShouldTerminate: true)
                    return
                }
                let confirmed = await self.editors.confirmAndCloseAllEditors(forTermination: true)
                guard confirmed else {
                    self.isTerminating = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                self.completeTermination(sender, asyncReply: true)
            }
            return .terminateLater
        }
        isTerminating = true
        editors.beginTermination()
        return completeTermination(sender, asyncReply: false)
    }

    @discardableResult
    private func completeTermination(_ sender: NSApplication, asyncReply: Bool) -> NSApplication.TerminateReply {
        readers.saveOpenBooks()
        readers.flushAll()
        guard SyncMonitor.shared.needsExport else {
            if asyncReply {
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateNow
        }
        for window in sender.windows { window.orderOut(nil) }
        SyncMonitor.shared.waitForExport(timeout: 10) {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
