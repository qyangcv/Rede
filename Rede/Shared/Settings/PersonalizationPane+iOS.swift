#if os(iOS)
import SwiftUI

struct PersonalizationPane: View {
    @Bindable private var settings = Settings.shared

    var body: some View {
        Form {
            Section {
                Toggle("点击左侧翻到下一页", isOn: $settings.tapLeftToTurnNext)
            } header: {
                Text("阅读器翻页")
            } footer: {
                Text("适合左手用户。开启后，点击屏幕左右两侧都会翻到下一页，向右滑动仍可返回上一页。")
            }
        }
        .formStyle(.grouped)
    }
}
#endif
