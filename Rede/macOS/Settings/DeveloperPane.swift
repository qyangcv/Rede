import SwiftUI

struct DeveloperPane: View {
    @Environment(AppUpdater.self) private var appUpdater
    @Bindable private var settings = Settings.shared

    var body: some View {
        @Bindable var updater = appUpdater
        Form {
            Section {
                Toggle(isOn: $updater.receiveBetaUpdates) {
                    Text("接收 Beta 更新")
                    Text("提前体验实验性功能。")
                }
            }
            Section {
                Toggle(isOn: $settings.epubEditorEnabled) {
                    Text("Editor")
                    Text("在 Editor 中编辑 EPUB 文件。")
                }
            }
        }
        .formStyle(.grouped)
    }
}
