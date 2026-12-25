import SwiftUI

struct AIModelSection: View {
    enum Source {
        case preset
        case custom(emptyHint: String)
    }

    let provider: any AIProvider
    let endpoint: AIProviderEndpoint
    let allModels: [AIModelOption]
    let isRefreshing: Bool
    let lastError: String?
    let canRefresh: Bool
    let source: Source
    @Binding var modelFilter: String
    let refresh: () -> Void

    private var catalog: AIModelCatalog { .shared }

    var body: some View {
        let query = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = query.isEmpty ? allModels : allModels.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
        #if os(iOS)
        VStack(alignment: .leading, spacing: 10) {
            controls(models, hasFilter: !query.isEmpty)
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))

        if models.isEmpty {
            emptyState.listRowSeparator(.hidden)
        } else {
            ForEach(models) { model in
                row(model)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }
        errorFooter
        #else
        VStack(alignment: .leading, spacing: 8) {
            controls(models, hasFilter: !query.isEmpty)
            if models.isEmpty {
                emptyState.padding(.vertical, 2)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 1)
                        }
                        row(model)
                    }
                }
            }
            errorFooter
        }
        .padding(.vertical, 2)
        #endif
    }

    @ViewBuilder
    private func controls(_ models: [AIModelOption], hasFilter: Bool) -> some View {
        let key = provider.storageKey(for: endpoint)
        if !allModels.isEmpty && AIModelPreferences.shared.needsReview(key: key) {
            HStack {
                Text("已保留旧版勾选，请核对模型。")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("确认勾选") {
                    AIModelPreferences.shared.confirm(key: key)
                }
                .buttonStyle(.borderless)
            }
            .font(AISettingsTypography.meta)
        }
        header(models, hasFilter: hasFilter)
        if !allModels.isEmpty && catalog.visibleModels(for: provider, endpoint: endpoint).isEmpty {
            Text("勾选模型后即可在聊天中使用。")
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
        }
        if !allModels.isEmpty && (allModels.count > 8 || !modelFilter.isEmpty) {
            AIModelFilterField(text: $modelFilter)
        }
    }

    private func row(_ model: AIModelOption) -> some View {
        AIModelToggleRow(
            model: model,
            isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint)
        ) { visible in
            catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
        }
    }

    private var emptyHint: String {
        switch source {
        case .preset: "暂无可用模型"
        case .custom(let hint): hint
        }
    }

    @ViewBuilder
    private var emptyState: some View {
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
            modelsErrorRow(lastError)
        } else {
            Text(emptyHint)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var errorFooter: some View {
        if let lastError {
            if case .preset = source {
                Text(lastError)
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
            } else if !allModels.isEmpty {
                modelsErrorRow(lastError)
            }
        }
    }

    private func header(_ filteredModels: [AIModelOption], hasFilter: Bool) -> some View {
        let visibleTotal = allModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let filteredVisible = filteredModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let allFilteredSelected = !filteredModels.isEmpty && filteredVisible == filteredModels.count

        return HStack(spacing: 8) {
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
    }

    private func modelsErrorRow(_ error: String) -> some View {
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
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            }
        }
    }
}

private struct AIModelFilterField: View {
    @Binding var text: String

    var body: some View {
        #if os(iOS)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)

            TextField("", text: $text, prompt: Text("搜索模型…"))
                .labelsHidden()
                .font(AISettingsTypography.item)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: AISettingsTypography.inlineControlHeight)
        .background(Color.primary.opacity(0.05), in: Capsule())
        #else
        HStack(spacing: 4) {
            TextField("", text: $text, prompt: Text("搜索模型…"))
                .labelsHidden()
                .textFieldStyle(.plain)
                .controlSize(.regular)
                .focusEffectDisabled()

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: AISettingsTypography.inlineControlHeight)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        #endif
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
                    Image(systemName: "arrow.clockwise")
                        .font(AISettingsTypography.metaMedium)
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

private struct AIModelToggleRow: View {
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
        #if os(macOS)
        .padding(.vertical, 4)
        #endif
        .frame(minHeight: AISettingsTypography.modelRowMinHeight)
    }
}
