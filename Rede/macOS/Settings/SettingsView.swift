import Observation
import SwiftUI

enum SettingsTab: Hashable {
    case general
    case fonts
    case sync
    case ai
    case pdf
    case storage
    case update
}

@MainActor
@Observable
final class SettingsRouter {
    static let shared = SettingsRouter()
    var selectedTab: SettingsTab = .general
}

struct SettingsView: View {
    @Bindable private var router = SettingsRouter.shared

    var body: some View {
        TabView(selection: $router.selectedTab) {
            Tab("通用", systemImage: "gearshape", value: SettingsTab.general) {
                PreferencesPane()
                    .frame(width: 480, height: 380)
            }
            Tab("字体", systemImage: "f.cursive", value: SettingsTab.fonts) {
                FontsPane()
                    .frame(width: 480, height: 300)
            }
            Tab("同步", systemImage: "icloud", value: SettingsTab.sync) {
                SyncPane()
                    .frame(width: 480, height: 300)
            }
            Tab("AI", systemImage: AIIcon.systemImage, value: SettingsTab.ai) {
                AISettingsPane()
                    .frame(width: 600, height: 460)
            }
            Tab("PDF 转换", systemImage: "doc.text.viewfinder", value: SettingsTab.pdf) {
                PDFSettingsPane()
                    .frame(width: 480, height: 300)
            }
            Tab("清理", systemImage: "internaldrive", value: SettingsTab.storage) {
                StoragePane()
                    .frame(width: 510, height: 252)
            }
            Tab("更新", systemImage: "arrow.trianglehead.2.clockwise", value: SettingsTab.update) {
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
