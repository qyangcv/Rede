import AppKit
import SwiftUI

struct AIPresetProviderDetailView: View {
    let provider: any AIProvider

    @State private var session: AIPresetProviderSession
    @State private var clipboardKey: String?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @FocusState private var keyFieldFocused: Bool

    init(provider: any AIProvider) {
        self.provider = provider
        _session = State(initialValue: AIPresetProviderSession(provider: provider))
    }

    private var endpointSelection: Binding<String> {
        Binding(
            get: { session.endpoint.id },
            set: { newID in
                if session.selectEndpoint(newID) {
                    checkClipboard()
                }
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
                    fieldWidth: 160,
                    focus: $keyFieldFocused
                ) {
                    if session.editor.canSave {
                        saveKey()
                    }
                } accessory: {
                    if let clipboardKey, clipboardKey != session.editor.trimmedInput {
                        Button("粘贴") {
                            session.editor.apiKeyInput = clipboardKey
                            saveKey()
                        }
                        .aiActionStyle()
                        .controlSize(.small)
                    }
                }

                AIKeyActions(
                    editor: session.editor,
                    requiresKey: true,
                    canTest: true,
                    remove: {
                        session.removeKey()
                        clipboardKey = nil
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
                        checkClipboard()
                        DispatchQueue.main.async {
                            keyFieldFocused = true
                        }
                    }
                )

                if case .failure(let message) = session.editor.connectionState {
                    AIErrorInlineBanner(message: message)
                }
            } header: {
                Text(provider.name)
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
        .scrollPosition($scrollPosition)
        .onAppear {
            session.appear()
            checkClipboard()
        }
        .task(id: session.storageKey) {
            await session.refreshInitialModelsIfNeeded()
        }
        .onDisappear {
            session.disappear()
        }
        .onChange(of: session.storageKey) {
            if session.syncEndpointStateIfNeeded() {
                checkClipboard()
            }
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: session.modelFilter) {
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: session.editor.apiKeyInput) {
            session.handleInputChanged()
        }
        .onChange(of: session.allModels.count) {
            session.handleModelCountChanged()
        }
    }

    private func saveKey() {
        guard session.saveKey() else { return }
        clipboardKey = nil
        keyFieldFocused = false
    }

    private func checkClipboard() {
        guard let candidate = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              provider.matchesClipboardAPIKey(candidate) else {
            clipboardKey = nil
            return
        }
        clipboardKey = candidate
    }
}

struct AICustomProviderDetailView: View {
    let initialProviderID: String?
    var onCreated: ((String) -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var session: AICustomProviderSession
    @State private var scrollPosition = ScrollPosition(edge: .top)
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

                TextField("名称", text: session.nameBinding, prompt: Text("自定义名称"))
                    .focusEffectDisabled()

                Picker("协议", selection: session.protocolBinding) {
                    ForEach(AIWireProtocol.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }

                TextField("Base URL", text: session.baseURLBinding, prompt: Text("接口地址"))
                    .focusEffectDisabled()
                    .autocorrectionDisabled()

                AIKeyRow(
                    editor: $session.editor,
                    placeholder: "模型密钥（本地服务可留空）",
                    fieldWidth: 180,
                    focus: $keyFieldFocused
                ) {
                    if session.isCreating {
                        if session.hasValidBaseURL {
                            createProvider()
                        }
                    } else if session.editor.canSave {
                        saveKey()
                    }
                } accessory: {
                    EmptyView()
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
            } header: {
                Text(session.config.displayName)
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
        .scrollPosition($scrollPosition)
        .onAppear {
            session.appear()
        }
        .onDisappear {
            session.disappear()
        }
        .onChange(of: session.modelFilter) {
            scrollPosition.scrollTo(edge: .top)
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
            Text(verbatim: "支持 OpenAI 兼容网关或本地服务，例如 https://api.example.com/v1")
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

private struct AIKeyRow<Accessory: View>: View {
    @Binding var editor: AIKeyEditor
    let placeholder: String
    let fieldWidth: CGFloat
    let focus: FocusState<Bool>.Binding
    let submit: () -> Void
    @ViewBuilder let accessory: () -> Accessory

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
                    .focused(focus)
                    .focusEffectDisabled()
                    .frame(maxWidth: fieldWidth)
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
                if editor.showKeyEditor {
                    accessory()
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
        VStack(alignment: .leading, spacing: 8) {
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

            if filtered.models.isEmpty {
                AIModelEmptyState(
                    allModels: allModels,
                    isRefreshing: isRefreshing,
                    lastError: lastError,
                    canRefresh: canRefresh,
                    source: source,
                    refresh: refresh
                )
                .padding(.vertical, 2)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filtered.models.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 1)
                        }
                        AIModelToggleRow(
                            model: model,
                            isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint)
                        ) { visible in
                            catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
                        }
                    }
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
        .padding(.vertical, 2)
    }
}

private struct AIModelFilterField: View {
    @Binding var text: String

    var body: some View {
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
    }
}
