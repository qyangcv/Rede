import SwiftUI
import SwiftData

@main
struct RedeApp: App {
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
            LibraryWindow()
                .onAppear { Settings.shared.appearance.apply() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                BackgroundUpload.shared.end()
            case .background:
                BackgroundUpload.shared.begin()
            default:
                break
            }
        }
    }
}

private struct LibraryWindow: View {
    @State private var session = ReaderSession()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        library
            .environment(session)
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { session.flush() }
            }
    }

    @ViewBuilder
    private var library: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            PadLibraryView()
                .modelContainer(.library)
        } else {
            #if REDE_TESTING
            TestLibraryView()
            #else
            LibraryView()
                .modelContainer(.library)
            #endif
        }
    }
}
