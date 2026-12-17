import SwiftUI
import SwiftData

@main
struct RedeApp: App {
    @State private var session = ReaderSession()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        SyncMonitor.shared.start()
        AIConfigSync.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .onAppear { Settings.shared.appearance.apply() }
        }
        .modelContainer(.library)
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
