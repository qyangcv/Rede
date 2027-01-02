import SwiftUI

struct AIPresetProviderDetailView: View {
    let provider: any AIProvider

    @State private var session: AIPresetProviderSession
    @FocusState private var keyFieldFocused: Bool

    init(provider: any AIProvider) {
        self.provider = provider
        _session = State(initialValue: AIPresetProviderSession(provider: provider))
    }

    private var endpointSelection: Binding<String> {
        Binding(
            get: { session.endpoint.id },
            set: { newID in
                _ = session.selectEndpoint(newID)
            }
        )
    }

    var body: some View {
        @Bindable var session = session
        Form {
            Section {
                if !session.editor.savedKey.isEmpty {
                    Toggle("启用", isOn: session.enabledBinding)
                }

                if provider.endpoints.count > 1 {
                    Picker("站点", selection: endpointSelection) {
                        ForEach(provider.endpoints) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                }

                AIKeyRow(
                    editor: $session.editor,
                    placeholder: provider.apiKeyPlaceholder,
                    focus: $keyFieldFocused
                ) {
                    if session.editor.canSave {
                        saveKey()
                    }
                }

                AIKeyActions(
                    editor: session.editor,
                    requiresKey: true,
                    canTest: true,
                    remove: {
                        session.removeKey()
                        keyFieldFocused = false
                    },
                    cancel: {
                        session.cancelEditing()
                        keyFieldFocused = false
                    },
                    save: saveKey,
                    test: session.runConnectionTest,
                    edit: {
                        session.beginEditing()
                        DispatchQueue.main.async {
                            keyFieldFocused = true
                        }
                    }
                )

                if case .failure(let message) = session.editor.connectionState {
                    AIErrorInlineBanner(message: message)
                }
            } footer: {
                if let attributed = session.keyFooterText {
                    Text(attributed)
                }
            }

            if session.showsModelsSection {
                Section {
                    AIModelSection(
                        provider: provider,
                        endpoint: session.endpoint,
                        allModels: session.allModels,
                        isRefreshing: session.isRefreshing,
                        lastError: session.lastError,
                        canRefresh: session.effectiveKey != nil,
                        source: .preset,
                        modelFilter: $session.modelFilter,
                        refresh: session.refreshModels
                    )
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            session.appear()
        }
        .task(id: session.storageKey) {
            await session.refreshInitialModelsIfNeeded()
        }
        .onDisappear {
            session.disappear()
        }
        .onChange(of: session.storageKey) {
            session.syncEndpointStateIfNeeded()
        }
        .onChange(of: session.editor.apiKeyInput) {
            session.handleInputChanged()
        }
        .onChange(of: session.allModels.count) {
            session.handleModelCountChanged()
        }
    }

    private func saveKey() {
        if session.saveKey() {
            keyFieldFocused = false
        }
    }
}

struct AICustomProviderDetailView: View {
    let initialProviderID: String?
    var onCreated: ((String) -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var session: AICustomProviderSession
    @FocusState private var keyFieldFocused: Bool

    init(
        initialProviderID: String?,
        onCreated: ((String) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.initialProviderID = initialProviderID
        self.onCreated = onCreated
        self.onDeleted = onDeleted
        _session = State(initialValue: AICustomProviderSession(initialProviderID: initialProviderID))
    }

    var body: some View {
        @Bindable var session = session
        Form {
            Section {
                if !session.isCreating && session.hasValidBaseURL {
                    Toggle("启用", isOn: session.enabledBinding)
                }

                LabeledContent("名称") {
                    TextField("", text: session.nameBinding, prompt: Text("自定义名称"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                }

                Picker("协议", selection: session.protocolBinding) {
                    ForEach(AIWireProtocol.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }

                LabeledContent("Base URL") {
                    TextField("", text: session.baseURLBinding, prompt: Text("接口地址"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                }

                AIKeyRow(
                    editor: $session.editor,
                    placeholder: "模型密钥",
                    focus: $keyFieldFocused
                ) {
                    if session.isCreating {
                        if session.hasValidBaseURL {
                            createProvider()
                        }
                    } else if session.editor.canSave {
                        saveKey()
                    }
                }

                if session.pendingHostChangeKey != nil {
                    AIHostChangeWarningBanner(
                        canConfirm: session.hasValidBaseURL,
                        onDismiss: session.dismissHostChangeKey,
                        onConfirm: {
                            if session.confirmReuseKey() {
                                keyFieldFocused = false
                            }
                        }
                    )
                }

                keyActionRow

                if case .failure(let message) = session.editor.connectionState {
                    AIErrorInlineBanner(message: message)
                }
            } footer: {
                baseURLFooter
            }

            Section {
                AIModelSection(
                    provider: session.provider,
                    endpoint: session.endpoint,
                    allModels: session.allModels,
                    isRefreshing: session.isRefreshing,
                    lastError: session.lastError,
                    canRefresh: !session.isCreating && session.hasValidBaseURL,
                    source: .custom(emptyHint: session.emptyModelsHint),
                    modelFilter: $session.modelFilter,
                    refresh: session.refreshModels
                )
            }

            if !session.isCreating {
                Section {
                    Button("删除提供商", role: .destructive) {
                        session.deleteProvider(onDeleted: onDeleted, dismiss: dismiss)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(session.config.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            session.appear()
        }
        .onDisappear {
            session.disappear()
        }
        .onChange(of: session.config.serviceHostKey) { _, newHost in
            session.handleHostChange(newHost)
        }
        .onChange(of: session.editor.apiKeyInput) {
            session.handleInputChanged()
        }
        .onChange(of: session.allModels.count) {
            session.handleModelCountChanged()
        }
    }

    @ViewBuilder
    private var baseURLFooter: some View {
        let raw = session.config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preview = session.config.resolvedEndpointPreview {
            Text(verbatim: "请求地址：POST \(preview)")
                .font(AISettingsTypography.metaMono)
        } else if !raw.isEmpty {
            Text("请输入以 http:// 或 https:// 开头的有效地址。")
                .foregroundStyle(.red)
        } else {
            Text(verbatim: "支持 OpenAI 兼容网关，例如 https://api.example.com/v1")
        }
    }

    private var keyActionRow: some View {
        HStack(spacing: 8) {
            if session.isCreating {
                Text(session.editor.trimmedInput.isEmpty ? "未配置密钥" : "已输入密钥")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Button("添加提供商", action: createProvider)
                    .aiActionStyle(prominent: true)
                    .disabled(!session.hasValidBaseURL)
                    .controlSize(.small)
            } else {
                AIKeyActions(
                    editor: session.editor,
                    requiresKey: false,
                    canTest: session.hasValidBaseURL,
                    remove: {
                        session.removeKey()
                        keyFieldFocused = false
                    },
                    cancel: {
                        session.cancelEditing()
                        keyFieldFocused = false
                    },
                    save: saveKey,
                    test: session.runConnectionTest,
                    edit: {
                        session.beginEditing()
                        DispatchQueue.main.async {
                            keyFieldFocused = true
                        }
                    }
                )
            }
        }
    }

    private func createProvider() {
        if session.createProvider(onCreated: onCreated) {
            keyFieldFocused = false
        }
    }

    private func saveKey() {
        if session.saveKey() {
            keyFieldFocused = false
        }
    }
}

private struct AIKeyRow: View {
    @Binding var editor: AIKeyEditor
    let placeholder: String
    let focus: FocusState<Bool>.Binding
    let submit: () -> Void

    var body: some View {
        LabeledContent("API Key") {
            HStack(spacing: 8) {
                if editor.showKeyEditor {
                    Group {
                        if editor.revealKey {
                            TextField("", text: $editor.apiKeyInput, prompt: Text(placeholder))
                        } else {
                            SecureField("", text: $editor.apiKeyInput, prompt: Text(placeholder))
                        }
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused(focus)
                    .onSubmit(submit)
                } else {
                    Text(editor.revealKey ? editor.savedKey : editor.maskedKey)
                        .font(AISettingsTypography.itemMono)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                if !editor.showKeyEditor || !editor.apiKeyInput.isEmpty {
                    AIRevealKeyButton(revealKey: $editor.revealKey)
                }
            }
        }
    }
}

private struct AIModelSection: View {
    let provider: any AIProvider
    let endpoint: AIProviderEndpoint
    let allModels: [AIModelOption]
    let isRefreshing: Bool
    let lastError: String?
    let canRefresh: Bool
    let source: AIModelSource
    @Binding var modelFilter: String
    let refresh: () -> Void

    private var catalog: AIModelCatalog { .shared }

    var body: some View {
        let filtered = aiFilterModels(allModels, filter: modelFilter)
        VStack(alignment: .leading, spacing: 10) {
            AIModelSectionHeader(
                provider: provider,
                endpoint: endpoint,
                allModels: allModels,
                filteredModels: filtered.models,
                hasFilter: filtered.hasFilter,
                isRefreshing: isRefreshing,
                canRefresh: canRefresh,
                refresh: refresh
            )

            if !allModels.isEmpty && (allModels.count > 8 || !modelFilter.isEmpty) {
                AIModelFilterField(text: $modelFilter)
            }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))

        if filtered.models.isEmpty {
            AIModelEmptyState(
                allModels: allModels,
                isRefreshing: isRefreshing,
                lastError: lastError,
                canRefresh: canRefresh,
                source: source,
                refresh: refresh
            )
            .listRowSeparator(.hidden)
        } else {
            ForEach(filtered.models) { model in
                AIModelToggleRow(
                    model: model,
                    isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint)
                ) { visible in
                    catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }

        AIModelErrorFooter(
            allModels: allModels,
            isRefreshing: isRefreshing,
            lastError: lastError,
            canRefresh: canRefresh,
            source: source,
            refresh: refresh
        )
    }
}

private struct AIModelFilterField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .mobileIcon(.inlineMeta)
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
                        .mobileIcon(.compactAction)
                        .foregroundStyle(.tertiary)
                        .frame(width: 36, height: AISettingsTypography.inlineControlHeight)
                        .contentShape(.rect)
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: AISettingsTypography.inlineControlHeight)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }
}
