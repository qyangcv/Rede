import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("通用", systemImage: "gearshape") {
                PreferencesPane()
                    .frame(width: 480, height: 380)
            }
            Tab("字体", systemImage: "f.cursive") {
                FontsPane()
                    .frame(width: 480, height: 300)
            }
            Tab("同步", systemImage: "icloud") {
                SyncPane()
                    .frame(width: 480, height: 300)
            }
            Tab("AI", systemImage: AIIcon.systemImage) {
                AISettingsPane()
                    .frame(width: 600, height: 460)
            }
            Tab("更新", systemImage: "arrow.trianglehead.2.clockwise") {
                UpdatePane()
                    .frame(width: 480, height: 300)
            }
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
    }
}

#Preview {
    SettingsView() 
}
