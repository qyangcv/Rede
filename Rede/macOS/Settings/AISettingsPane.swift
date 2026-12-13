import SwiftUI

struct AISettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @State private var selectedProviderID = Settings.shared.aiProviderID
    @State private var editingSessionID = UUID()

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle(isOn: $settings.aiEnabled) {
                        Text("启用 AI 功能")
                        Text("在划词菜单与工具栏中使用 AI")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .contentMargins(.bottom, 0, for: .scrollContent)
            .frame(height: 74)

            if settings.aiEnabled {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 164)
                        .padding(.leading, 20)
                        .padding(.top, 18)
                        .padding(.bottom, 20)

                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(AIProviderRegistry.presets, id: \.id) { provider in
                        AISidebarProviderRow(
                            title: provider.name,
                            isSelected: selectedProviderID == provider.id,
                            status: sidebarStatus(for: provider)
                        ) {
                            selectProvider(provider.id)
                        }
                    }

                    if !settings.aiCustomProviders.isEmpty {
                        Text("自定义")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.top, 10)
                            .padding(.bottom, 2)

                        ForEach(settings.aiCustomProviders) { custom in
                            let provider = CustomAIProvider(config: custom)
                            AISidebarProviderRow(
                                title: custom.displayName,
                                systemImage: "slider.horizontal.3",
                                isSelected: selectedProviderID == custom.id,
                                status: sidebarStatus(for: provider)
                            ) {
                                selectProvider(custom.id)
                            }
                        }
                    }
                }
                .padding(6)
            }

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 1)

            AISidebarProviderRow(
                title: "自定义",
                systemImage: "plus",
                isSelected: selectedProviderID == CustomAIProvider.newDraftID,
                status: .unconfigured
            ) {
                selectProvider(CustomAIProvider.newDraftID)
            }
            .padding(6)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var detailPane: some View {
        let isCustomSelection = selectedProviderID == CustomAIProvider.newDraftID
            || settings.aiCustomProviders.contains { $0.id == selectedProviderID }
        if isCustomSelection {
            AICustomProviderDetailView(
                initialProviderID: selectedProviderID == CustomAIProvider.newDraftID ? nil : selectedProviderID,
                onCreated: { newID in
                    selectedProviderID = newID
                },
                onDeleted: {
                    selectProvider(CustomAIProvider.newDraftID)
                }
            )
            .id(editingSessionID)
        } else {
            let provider = AIProviderRegistry.provider(id: selectedProviderID)
            AIPresetProviderDetailView(provider: provider)
                .id(editingSessionID)
        }
    }

    private func sidebarStatus(for provider: any AIProvider) -> AISidebarProviderRow.Status {
        guard catalog.isProviderConfigured(provider) else { return .unconfigured }
        return catalog.isProviderEnabled(provider) ? .active : .disabled
    }

    private func selectProvider(_ id: String) {
        guard selectedProviderID != id else { return }
        selectedProviderID = id
        editingSessionID = UUID()
    }
}

private struct AISidebarProviderRow: View {
    enum Status {
        case unconfigured
        case disabled
        case active
    }

    let title: String
    var systemImage: String? = nil
    let isSelected: Bool
    let status: Status
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }

                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(status == .disabled ? .secondary : .primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                switch status {
                case .active:
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                case .disabled:
                    Circle()
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 6, height: 6)
                case .unconfigured:
                    EmptyView()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(0.14)
                            : (hovering ? Color.primary.opacity(0.05) : .clear)
                    )
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.1), value: hovering)
    }
}
