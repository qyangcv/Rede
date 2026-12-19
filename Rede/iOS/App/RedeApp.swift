import SwiftUI
import SwiftData

@main
struct RedeApp: App {
    @State private var session = ReaderSession()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if REDE_TESTING
        TestEnvironment.prepare()
        #else
        SyncMonitor.shared.start()
        AIConfigSync.shared.start()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if REDE_TESTING
            TestLibraryView()
                .onAppear { Settings.shared.appearance.apply() }
            #else
            LibraryView()
                .onAppear { Settings.shared.appearance.apply() }
            #endif
        }
        #if !REDE_TESTING
        .modelContainer(.library)
        #endif
        .environment(session)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                BackgroundUpload.shared.end()
            case .background:
                session.flush()
                BackgroundUpload.shared.begin()
            default:
                break
            }
        }
    }
}
