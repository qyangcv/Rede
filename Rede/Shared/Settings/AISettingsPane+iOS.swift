#if os(iOS)
import SwiftUI

struct AISettingsPane: View {
    @Bindable private var settings = Settings.shared

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.aiEnabled) {
                    Text("AI 功能")
                    Text("在阅读时向 AI 提问")
                }
            }

            if settings.aiEnabled {
                Section("提供商") {
                    ForEach(AIProviderRegistry.presets, id: \.id) { provider in
                        NavigationLink {
                            AIPresetProviderDetailView(provider: provider)
                                .navigationTitle(provider.name)
                                .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            providerRowLabel(provider: provider)
                        }
                    }
                }

                Section("自定义") {
                    ForEach(settings.aiCustomProviders) { config in
                        let custom = CustomAIProvider(config: config)
                        NavigationLink {
                            AICustomProviderDetailView(initialProviderID: config.id)
                        } label: {
                            providerRowLabel(provider: custom)
                        }
                    }

                    NavigationLink {
                        AICustomProviderDetailView(initialProviderID: nil)
                    } label: {
                        Label("添加提供商", systemImage: "plus")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func providerRowLabel(provider: any AIProvider) -> some View {
        let configured = catalog.isProviderConfigured(provider)
        let enabled = catalog.isProviderEnabled(provider)
        let modelCount = catalog.visibleModels(for: provider).count
        return HStack(spacing: 8) {
            Text(provider.name)
                .foregroundStyle(configured && !enabled ? .secondary : .primary)

            Spacer()

            if configured && enabled {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text(modelCount > 0 ? "\(modelCount) 个模型" : "已启用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if configured {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Text("已停用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("未配置")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
#endif
