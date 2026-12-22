#if os(iOS)
import SwiftUI

struct LibrarySyncStatus: View {
    @State private var phase: SyncMonitor.ImportPhase?

    private var monitor: SyncMonitor { .shared }

    var body: some View {
        ZStack {
            if let phase {
                Image(systemName: phase.symbol)
                    .imageScale(.medium)
                    .symbolEffect(.rotate.byLayer, isActive: phase == .syncing)
                    .accessibilityLabel(phase.title)
                    .foregroundStyle(phase == .problem ? Color.primary : Color(uiColor: .secondaryLabel))
                    .id(phase)
                    .transition(.opacity)
            }
        }
        .frame(width: 32, height: 44)
        .animation(.easeInOut(duration: 0.25), value: phase)
        .task(id: monitor.importActivity) {
            await monitor.updateImportIndicator(from: phase) { phase = $0 }
        }
    }
}
#endif
