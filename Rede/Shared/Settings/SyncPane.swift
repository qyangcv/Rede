import SwiftUI

struct SyncPane: View {
    @Bindable private var settings = Settings.shared

    private var monitor: SyncMonitor { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("iCloud 同步", isOn: $settings.iCloudSync)
                if CloudSync.isActive {
                    LabeledContent("状态", value: monitor.summary)
                    if let date = monitor.lastSynced {
                        LabeledContent("上次同步", value: date.formatted(date: .abbreviated, time: .standard))
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("在登录了同一 Apple ID 的设备之间同步书籍。")
                    if settings.iCloudSync != CloudSync.isActive {
                        Text("重启应用后生效").foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
