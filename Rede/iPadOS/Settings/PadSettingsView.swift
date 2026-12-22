import SwiftUI

struct PadSettingsView: View {
    var body: some View {
        NavigationStack {
            SettingsList()
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
