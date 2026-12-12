import SwiftUI

struct UpdatePane: View {
    @Environment(AppUpdater.self) private var appUpdater

    var body: some View {
        @Bindable var updater = appUpdater
        Form {
            Section {
                Toggle(isOn: $updater.receiveBetaUpdates) {
                    Text("接收 Beta 更新")
                    Text("提前体验实验性功能。")
                }
            }
        }
        .formStyle(.grouped)
    }
}
