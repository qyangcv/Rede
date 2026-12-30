import SwiftUI
import SwiftData
import Sparkle

@main
struct RedeApp: App {
    static let libraryWindowID = "library"
    static let readerWindowID = "reader"
    private static let libraryFrameName: NSWindow.FrameAutosaveName = "Rede.Library"
    private static let readerFrameName: NSWindow.FrameAutosaveName = "Rede.Reader"

    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    private var readers: ReaderWindowStore { appDelegate.readers }
    private var editors: EpubEditorWindowStore { appDelegate.editors }
    private let appUpdater = AppUpdater()

    init () {
        #if REDE_TESTING
        TestEnvironment.prepare()
        #elseif DEBUG
        if CommandLine.arguments.contains(CloudKitSchema.argument) {
            do {
                try CloudKitSchema.initialize()
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        #endif
        Settings.shared.appearance.apply()
        #if !REDE_TESTING
        SyncMonitor.shared.start()
        AIConfig.shared.start()
        #endif
        NSWindow.allowsAutomaticWindowTabbing = false
        UserDefaults.standard.set(true, forKey: "NSDisabledDictationMenuItem")
        UserDefaults.standard.set(true, forKey: "NSDisabledCharacterPaletteMenuItem")
    }

    var body: some Scene {
        Window("书库", id: Self.libraryWindowID) {
            #if REDE_TESTING
            TestLibraryView()
            #else
            LibraryView()
                .background(WindowFramePersistence(name: Self.libraryFrameName))
            #endif
        }
        .defaultWindowPlacement { _, context in
            WindowFramePersistence.placement(for: Self.libraryFrameName, in: context) {
                let bounds = context.defaultDisplay.bounds
                let size = CGSize(width: 600, height: 400)
                let position = CGPoint(
                    x: bounds.midX - size.width / 2,
                    y: bounds.midY - size.height / 2
                )
                return WindowPlacement(position, size: size)
            }
        }
        .restorationBehavior(.disabled)
        #if REDE_TESTING
        .defaultLaunchBehavior(.presented)
        #else
        .modelContainer(.library)
        #endif
        .environment(readers)
        .environment(editors)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: appUpdater.updater)
            }
            CommandGroup(after: .appSettings) {
                SettingsLink { Text("设置") }
                    .keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .toolbar) {}
            CommandMenu("书库") {
                LibraryMenuCommands()
            }
            CommandMenu("阅读") {
                ReaderMenuCommands()
            }
            CommandMenu("编辑器") {
                EditorMenuCommands(state: editors.commandState)
            }
            CommandGroup(before: .windowList) {
                OpenLibraryCommand()
            }
            CommandGroup(replacing: .appTermination) {
                Button("退出 Rede") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            CommandGroup(replacing: .help) {
                Button("提交反馈") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/qyangcv/Rede/issues")!)
                }
            }
        }

        WindowGroup("阅读", id: Self.readerWindowID, for: UUID.self) { $windowID in
            if let windowID {
                ReaderWindow(windowID: windowID)
                    .background(WindowFramePersistence(name: Self.readerFrameName, cascading: true))
            }
        }
        .defaultWindowPlacement { _, context in
            WindowFramePersistence.placement(for: Self.readerFrameName, cascading: true, in: context) {
                let bounds = context.defaultDisplay.bounds
                #if REDE_TESTING
                let size = CGSize(width: 840, height: 680)
                #else
                let scale: CGFloat = 3.0 / 4.0
                let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                #endif
                let position = CGPoint(
                    x: bounds.midX - size.width / 2,
                    y: bounds.midY - size.height / 2
                )
                return WindowPlacement(position, size: size)
            }
        }
        .environment(readers)
        .environment(editors)
        #if !REDE_TESTING
        .modelContainer(.library)
        #endif
        .windowManagerRole(.principal)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        SwiftUI.Settings {
            SettingsView()
                .environment(appUpdater)
                .environment(readers)
                .environment(editors)
                #if !REDE_TESTING
                .modelContainer(.library)
                #endif
        }
        .commandsRemoved()
    }
}
