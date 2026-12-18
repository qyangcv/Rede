import SwiftUI

struct LibrarySyncStatus: View {
    private enum Phase {
        case syncing, done, problem

        var title: String {
            switch self {
            case .syncing: "正在从 iCloud 同步"
            case .done: "已同步"
            case .problem: "iCloud 同步出错"
            }
        }

        var symbol: String {
            switch self {
            case .syncing: "arrow.trianglehead.2.clockwise.rotate.90.icloud"
            case .done: "checkmark.icloud"
            case .problem: "exclamationmark.icloud"
            }
        }
    }

    @State private var phase: Phase?

    private var monitor: SyncMonitor { .shared }
    private var visiblePhase: Phase? { monitor.hasProblem ? .problem : phase }

    var body: some View {
        ZStack {
            if let phase = visiblePhase {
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
        .animation(.easeInOut(duration: 0.25), value: visiblePhase)
        .task(id: monitor.isImporting) {
            if monitor.isImporting { phase = .syncing; return }
            guard phase == .syncing else { return }
            guard !monitor.hasProblem else { phase = nil; return }
            do {
                try await Task.sleep(for: .seconds(1))
                guard !monitor.hasProblem else { phase = nil; return }
                phase = .done
                try await Task.sleep(for: .seconds(2))
                phase = nil
            } catch {}
        }
    }
}
