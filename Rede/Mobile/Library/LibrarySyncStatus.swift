import SwiftUI

struct LibrarySyncStatus: View {
    var role: MobileIconRole = .panelAction
    var width: CGFloat = 32
    @State private var phase: SyncMonitor.ImportPhase?

    private var monitor: SyncMonitor { .shared }

    var body: some View {
        ZStack {
            if let phase {
                Image(systemName: phase.symbol)
                    .mobileIcon(role)
                    .symbolEffect(.rotate.byLayer, isActive: phase == .syncing)
                    .accessibilityLabel(phase.title)
                    .foregroundStyle(phase == .problem ? Color.primary : Color(uiColor: .secondaryLabel))
                    .id(phase)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: 44)
        .animation(.easeInOut(duration: 0.25), value: phase)
        .task(id: monitor.importActivity) {
            await monitor.updateImportIndicator(from: phase) { phase = $0 }
        }
    }
}
