import SwiftUI

enum AIModelSource {
    case preset
    case custom(emptyHint: String)

    var emptyHint: String {
        switch self {
        case .preset: "暂无可用模型"
        case .custom(let hint): hint
        }
    }
}

func aiFilterModels(_ allModels: [AIModelOption], filter: String) -> (models: [AIModelOption], hasFilter: Bool) {
    let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    let models = query.isEmpty ? allModels : allModels.filter {
        $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
    }
    return (models, !query.isEmpty)
}

struct AIModelSectionHeader: View {
    let provider: any AIProvider
    let endpoint: AIProviderEndpoint
    let allModels: [AIModelOption]
    let filteredModels: [AIModelOption]
    let hasFilter: Bool
    let isRefreshing: Bool
    let canRefresh: Bool
    let refresh: () -> Void

    private var catalog: AIModelCatalog { .shared }

    var body: some View {
        let visibleTotal = allModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let filteredVisible = filteredModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let allFilteredSelected = !filteredModels.isEmpty && filteredVisible == filteredModels.count

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(allModels.isEmpty ? "模型" : "模型（\(visibleTotal)/\(allModels.count)）")
                    .font(AISettingsTypography.metaMedium)
                    .foregroundStyle(.secondary)

                Spacer()

                if !filteredModels.isEmpty {
                    AISelectAllModelsButton(
                        allSelected: allFilteredSelected,
                        partiallySelected: filteredVisible > 0 && !allFilteredSelected,
                        filteredCount: hasFilter ? filteredModels.count : nil
                    ) {
                        catalog.setModelsHidden(
                            allFilteredSelected,
                            modelIDs: filteredModels.map(\.id),
                            for: provider,
                            endpoint: endpoint
                        )
                    }
                }

                AIRefreshModelsButton(
                    isRefreshing: isRefreshing,
                    disabled: !canRefresh || isRefreshing,
                    action: refresh
                )
            }

            if !allModels.isEmpty && catalog.visibleModels(for: provider, endpoint: endpoint).isEmpty {
                Text("勾选模型后即可在聊天中使用。")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct AIModelEmptyState: View {
    let allModels: [AIModelOption]
    let isRefreshing: Bool
    let lastError: String?
    let canRefresh: Bool
    let source: AIModelSource
    let refresh: () -> Void

    var body: some View {
        if !allModels.isEmpty {
            Text("未找到匹配的模型")
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
        } else if isRefreshing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在获取模型…")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }
        } else if case .custom = source, let lastError {
            AIModelErrorRow(error: lastError, isRefreshing: isRefreshing, canRefresh: canRefresh, refresh: refresh)
        } else {
            Text(source.emptyHint)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
        }
    }
}

struct AIModelErrorFooter: View {
    let allModels: [AIModelOption]
    let isRefreshing: Bool
    let lastError: String?
    let canRefresh: Bool
    let source: AIModelSource
    let refresh: () -> Void

    var body: some View {
        if let lastError {
            if case .preset = source {
                Text(lastError)
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
            } else if !allModels.isEmpty {
                AIModelErrorRow(error: lastError, isRefreshing: isRefreshing, canRefresh: canRefresh, refresh: refresh)
            }
        }
    }
}

struct AIModelToggleRow: View {
    let model: AIModelOption
    let isVisible: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                onToggle(!isVisible)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                        .font(AISettingsTypography.itemIcon)
                        .foregroundStyle(isVisible ? Color.accentColor : Color.secondary.opacity(0.5))

                    Text(model.name)
                        .font(AISettingsTypography.item)
                        .foregroundStyle(isVisible ? .primary : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                if model.supportsReasoningSelection {
                    HStack(spacing: 3) {
                        Image(systemName: "brain")
                            .font(AISettingsTypography.badgeIcon)
                        Text("思考")
                            .font(AISettingsTypography.badge)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                }

                if let window = model.contextWindowDisplay {
                    Text(window)
                        .font(AISettingsTypography.badge)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }
            .fixedSize()
        }
        .padding(.vertical, AISettingsTypography.modelRowVerticalPadding)
        .frame(minHeight: AISettingsTypography.modelRowMinHeight)
    }
}

private struct AIModelErrorRow: View {
    let error: String
    let isRefreshing: Bool
    let canRefresh: Bool
    let refresh: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(error)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)

            if canRefresh {
                Button("重试", action: refresh)
                    .aiActionStyle()
                    .disabled(isRefreshing)
                    .controlSize(.small)
            }
        }
    }
}

private struct AISelectAllModelsButton: View {
    let allSelected: Bool
    let partiallySelected: Bool
    let filteredCount: Int?
    let action: () -> Void

    @State private var hovering = false

    private var iconName: String {
        if allSelected { return "checkmark.circle.fill" }
        if partiallySelected { return "minus.circle.fill" }
        return "circle"
    }

    private var title: String {
        if let filteredCount {
            return "全选（\(filteredCount)）"
        }
        return "全选"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(allSelected || partiallySelected ? Color.accentColor : .secondary)
                Text(title)
                    .font(AISettingsTypography.metaMedium)
                    .foregroundStyle(hovering ? .primary : .secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                hovering ? Color.primary.opacity(0.07) : .clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct AIRefreshModelsButton: View {
    let isRefreshing: Bool
    let disabled: Bool
    @State private var hovering = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                } else {
                    #if os(macOS)
                    Image(systemName: "arrow.clockwise")
                        .macIcon(.compactAction)
                    #else
                    Image(systemName: "arrow.clockwise")
                        .font(AISettingsTypography.metaMedium)
                    #endif
                }
                Text("刷新")
                    .font(AISettingsTypography.metaMedium)
            }
            .foregroundStyle(disabled ? Color.primary.opacity(0.3) : (hovering ? .primary : .secondary))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                !disabled && hovering ? Color.primary.opacity(0.07) : .clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .padding(.trailing, -6)
        .help("刷新可用模型")
    }
}
