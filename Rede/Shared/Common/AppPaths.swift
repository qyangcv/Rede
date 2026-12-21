import Foundation

nonisolated enum AppPaths {
    #if REDE_TESTING
    static let root = TestEnvironment.root
    static let caches = TestEnvironment.root.appending(component: "Caches", directoryHint: .isDirectory)
    #else
    #if os(macOS) && DEBUG
    static let caches = URL.cachesDirectory.appending(component: "Rede-Debug", directoryHint: .isDirectory)
    #else
    static let caches = URL.cachesDirectory
    #endif
    #if DEBUG
    static let root = URL.applicationSupportDirectory
        .appending(component: "Rede-Debug", directoryHint: .isDirectory)
    #else
    static let root = URL.applicationSupportDirectory
        .appending(component: "Rede", directoryHint: .isDirectory)
    #endif
    #endif
    static let library = root.appending(component: ".library", directoryHint: .isDirectory)
    static let store = library.appending(component: "library.store")
    static let settingsDirectory = root.appending(component: ".settings", directoryHint: .isDirectory)
    static let settings = settingsDirectory.appending(component: "settings.json")
    static let fonts = root.appending(component: ".fonts", directoryHint: .isDirectory)
}
