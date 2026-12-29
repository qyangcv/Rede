import SwiftUI

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            SettingsList()
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct SettingsList: View {
    @Bindable private var settings = Settings.shared

    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(short) (\(build))"
    }()

    var body: some View {
        List {
            Section {
                NavigationLink {
                    PersonalizationPane().navigationTitle("个性化")
                } label: {
                    Label("个性化", systemImage: "hand.tap")
                }
                NavigationLink {
                    FontsPane().navigationTitle("字体")
                } label: {
                    Label("字体", systemImage: "f.cursive")
                }
                NavigationLink {
                    SyncPane().navigationTitle("同步")
                } label: {
                    Label("同步", systemImage: "icloud")
                }
                NavigationLink {
                    AISettingsPane().navigationTitle("AI")
                } label: {
                    Label("AI", systemImage: AIIcon.systemImage)
                }
            }

            Section {
                Toggle(isOn: $settings.essayEnabled) {
                    Label("随笔", systemImage: "pencil")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 24) {
                    Text("版本 \(Self.version)")
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }
}
