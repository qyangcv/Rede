import SwiftUI
#if os(macOS)
import AppKit
#endif

private enum AIConnectionState: Equatable {
    case idle
    case testing
    case success
    case failure(String)

    @MainActor
    static func test(
        provider: any AIProvider,
        endpoint: AIProviderEndpoint,
        key: String,
        state: Binding<AIConnectionState>
    ) -> Task<Void, Never> {
        state.wrappedValue = .testing
        return Task {
            let catalog = AIModelCatalog.shared
            do {
                if catalog.allModels(for: provider, endpoint: endpoint).isEmpty {
                    await catalog.refresh(provider: provider, endpoint: endpoint, apiKey: key)
                }
                try Task.checkCancellation()
                guard let model = catalog.currentModel(
                    for: provider, selectedID: Settings.shared.aiModelID, endpoint: endpoint
                ) ?? catalog.allModels(for: provider, endpoint: endpoint).first else {
                    throw AIClientError.invalidResponse
                }
                try await AIClient.shared.testConnection(
                    provider: provider, endpoint: endpoint, apiKey: key, model: model.id
                )
                guard !Task.isCancelled else { return }
                state.wrappedValue = .success
            } catch {
                guard !Task.isCancelled else { return }
                state.wrappedValue = .failure(error.localizedDescription)
            }
        }
    }
}

struct AIPresetProviderDetailView: View {
    let provider: any AIProvider

    @Bindable private var settings = Settings.shared
    @State private var apiKeyInput = ""
    @State private var savedKey = ""
    #if os(macOS)
    @State private var clipboardKey: String?
    #endif
    @State private var isEditingKey = false
    @State private var revealKey = false
    @State private var hoveringReveal = false
    @State private var hoveringRefresh = false
    @State private var justSaved = false
    @State private var modelFilter = ""
    @State private var loadedStorageKey = ""
    @State private var connectionState: AIConnectionState = .idle
    @State private var testTask: Task<Void, Never>?
    @FocusState private var keyFieldFocused: Bool

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    private var endpoint: AIProviderEndpoint {
        catalog.activeEndpoint(for: provider)
    }

    private var storageKey: String {
        provider.storageKey(for: endpoint)
    }

    private var allModels: [AIModelOption] {
        catalog.allModels(for: provider, endpoint: endpoint)
    }

    private var filteredModels: [AIModelOption] {
        let query = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allModels }
        return allModels.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    private var showModelFilter: Bool {
        !allModels.isEmpty && (allModels.count > 8 || !modelFilter.isEmpty)
    }

    private var isRefreshing: Bool {
        catalog.isRefreshing(for: provider, endpoint: endpoint)
    }

    private var lastError: String? {
        catalog.lastError(for: provider, endpoint: endpoint)
    }

    private var showKeyEditor: Bool {
        isEditingKey || savedKey.isEmpty
    }

    private var trimmedInput: String {
        apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedInput != savedKey
    }

    private var effectiveKey: String? {
        let candidate = showKeyEditor ? trimmedInput : savedKey
        return candidate.isEmpty ? nil : candidate
    }

    private var endpointSelection: Binding<String> {
        Binding(
            get: { endpoint.id },
            set: { newID in
                settings.aiProviderEndpoints[provider.id] = newID
                syncEndpointStateIfNeeded()
            }
        )
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { catalog.isProviderEnabled(provider) },
            set: { catalog.setProviderEnabled($0, for: provider) }
        )
    }

    var body: some View {
        Form {
            Section {
                if !savedKey.isEmpty {
                    Toggle("启用", isOn: enabledBinding)
                }

                if provider.endpoints.count > 1 {
                    Picker("站点", selection: endpointSelection) {
                        ForEach(provider.endpoints) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                }

                keyRow
                keyActionRow

                if case .failure(let message) = connectionState {
                    AIErrorInlineBanner(message: message)
                }
            } header: {
                #if os(macOS)
                Text(provider.name)
                #endif
            } footer: {
                keyFooterText
            }

            if !savedKey.isEmpty || !allModels.isEmpty || isRefreshing || lastError != nil {
                Section {
                    #if os(iOS)
                    modelsSectionRows
                    #else
                    modelsSection
                    #endif
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loadedStorageKey = storageKey
            loadKey()
            #if os(macOS)
            checkClipboard()
            #endif
        }
        .task(id: storageKey) {
            let key = AIKeychain.apiKey(for: storageKey) ?? ""
            if !key.isEmpty, allModels.isEmpty {
                await catalog.refresh(provider: provider, endpoint: endpoint, apiKey: key)
            }
        }
        .onDisappear {
            testTask?.cancel()
            revealKey = false
        }
        .onChange(of: storageKey) {
            syncEndpointStateIfNeeded()
        }
        .onChange(of: apiKeyInput) {
            testTask?.cancel()
            if connectionState != .idle {
                connectionState = .idle
            }
        }
        .onChange(of: allModels.count) {
            if allModels.isEmpty {
                modelFilter = ""
            }
        }
    }

    @ViewBuilder
    private var keyRow: some View {
        if showKeyEditor {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    Group {
                        if revealKey {
                            TextField("", text: $apiKeyInput, prompt: Text(provider.apiKeyPlaceholder))
                        } else {
                            SecureField("", text: $apiKeyInput, prompt: Text(provider.apiKeyPlaceholder))
                        }
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($keyFieldFocused)
                    #if os(macOS)
                    .focusEffectDisabled()
                    .frame(maxWidth: 160)
                    #endif
                    .onSubmit {
                        if hasUnsavedChanges, !trimmedInput.isEmpty {
                            saveKey()
                        }
                    }

                    if !apiKeyInput.isEmpty {
                        AIRevealKeyButton(revealKey: $revealKey, hovering: $hoveringReveal)
                    }

                    #if os(macOS)
                    if let clipboardKey, clipboardKey != trimmedInput {
                        Button("粘贴") {
                            apiKeyInput = clipboardKey
                            saveKey()
                        }
                        .aiActionStyle()
                        .controlSize(.small)
                    }
                    #endif
                }
            }
        } else {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    Text(revealKey ? savedKey : AISettingsHelpers.maskedKey(savedKey))
                        .font(AISettingsTypography.itemMono)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)

                    AIRevealKeyButton(revealKey: $revealKey, hovering: $hoveringReveal)
                }
            }
        }
    }

    private var keyActionRow: some View {
        HStack(spacing: 8) {
            AIKeyStatusView(
                connectionState: connectionState,
                justSaved: justSaved,
                showKeyEditor: showKeyEditor,
                hasSavedKey: !savedKey.isEmpty,
                emptyPlaceholder: "未配置密钥"
            )

            Spacer(minLength: 8)

            if showKeyEditor {
                if !savedKey.isEmpty {
                    Button("移除密钥", role: .destructive, action: removeKey)
                        .aiActionStyle()
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif

                    Button("取消", action: cancelEditing)
                        .aiActionStyle()
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif
                }

                Button("保存", action: saveKey)
                    .aiActionStyle(prominent: true)
                    .disabled(!hasUnsavedChanges || trimmedInput.isEmpty)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            } else {
                Button("测试连接", action: runConnectionTest)
                    .aiActionStyle()
                    .disabled(connectionState == .testing)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif

                Button("修改", action: beginEditing)
                    .aiActionStyle()
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            }
        }
    }

    @ViewBuilder
    private var keyFooterText: some View {
        if let url = endpoint.apiKeyURL {
            let markdown = "前往 [\(endpoint.platformName)](\(url.absoluteString)) 获取密钥。"
            if let attributed = try? AttributedString(markdown: markdown) {
                Text(attributed)
            }
        }
    }

    private var modelsHeaderBar: some View {
        let visibleTotal = allModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let filteredVisible = filteredModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let allFilteredSelected = !filteredModels.isEmpty && filteredVisible == filteredModels.count
        let hasFilter = !modelFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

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

            let refreshDisabled = effectiveKey == nil || isRefreshing
            AIRefreshModelsButton(
                isRefreshing: isRefreshing,
                disabled: refreshDisabled,
                hovering: $hoveringRefresh
            ) {
                Task {
                    await catalog.refresh(provider: provider, endpoint: endpoint, apiKey: effectiveKey)
                }
            }
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var modelsSectionRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            modelsHeaderBar

            if showModelFilter {
                AIModelFilterField(text: $modelFilter)
            }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))

        if allModels.isEmpty {
            Group {
                if isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在获取模型…")
                            .font(AISettingsTypography.meta)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("暂无可用模型")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
        } else if filteredModels.isEmpty {
            Text("未找到匹配的模型")
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
        } else {
            ForEach(filteredModels) { model in
                AIModelToggleRow(
                    model: model,
                    isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint),
                    onToggle: { visible in
                        catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
                    }
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }

        if let error = lastError {
            Text(error)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.red)
        }
    }
    #else
    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            modelsHeaderBar

            if showModelFilter {
                AIModelFilterField(text: $modelFilter)
            }

            if allModels.isEmpty {
                if isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在获取模型…")
                            .font(AISettingsTypography.meta)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } else {
                    Text("暂无可用模型")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                }
            } else if filteredModels.isEmpty {
                Text("未找到匹配的模型")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 1)
                        }

                        AIModelToggleRow(
                            model: model,
                            isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint),
                            onToggle: { visible in
                                catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
                            }
                        )
                    }
                }
            }

            if let error = lastError {
                Text(error)
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
    }
    #endif

    private func syncEndpointStateIfNeeded() {
        let current = storageKey
        guard loadedStorageKey != current else { return }
        loadedStorageKey = current
        testTask?.cancel()
        connectionState = .idle
        justSaved = false
        modelFilter = ""
        loadKey()
        #if os(macOS)
        checkClipboard()
        #endif
        catalog.reconcileActiveSelectionIfNeeded()
    }

    private func loadKey() {
        let key = AIKeychain.apiKey(for: storageKey) ?? ""
        savedKey = key
        apiKeyInput = key
        isEditingKey = key.isEmpty
        revealKey = false
    }

    private func beginEditing() {
        testTask?.cancel()
        connectionState = .idle
        apiKeyInput = savedKey
        isEditingKey = true
        #if os(macOS)
        checkClipboard()
        #endif
        DispatchQueue.main.async {
            keyFieldFocused = true
        }
    }

    private func cancelEditing() {
        apiKeyInput = savedKey
        isEditingKey = false
        revealKey = false
        keyFieldFocused = false
    }

    private func saveKey() {
        let trimmed = trimmedInput
        guard !trimmed.isEmpty else { return }
        let keySlot = storageKey
        testTask?.cancel()
        guard AIKeychain.save(apiKey: trimmed, for: keySlot) else {
            justSaved = false
            connectionState = .failure("无法将密钥保存到钥匙串")
            return
        }
        catalog.markKeyUpdated(for: keySlot, hasKey: true)
        savedKey = trimmed
        apiKeyInput = trimmed
        #if os(macOS)
        clipboardKey = nil
        #endif
        isEditingKey = false
        revealKey = false
        keyFieldFocused = false
        connectionState = .idle
        justSaved = true
        let targetEndpoint = endpoint
        Task {
            await catalog.refresh(provider: provider, endpoint: targetEndpoint, apiKey: trimmed)
            try? await Task.sleep(for: .seconds(2))
            justSaved = false
        }
    }

    private func removeKey() {
        testTask?.cancel()
        let keySlot = storageKey
        AIKeychain.delete(for: keySlot)
        catalog.markKeyUpdated(for: keySlot, hasKey: false, clearModels: true)
        savedKey = ""
        apiKeyInput = ""
        #if os(macOS)
        clipboardKey = nil
        #endif
        isEditingKey = true
        revealKey = false
        keyFieldFocused = false
        connectionState = .idle
        justSaved = false
    }

    private func runConnectionTest() {
        guard let key = effectiveKey else { return }
        testTask?.cancel()
        testTask = AIConnectionState.test(provider: provider, endpoint: endpoint, key: key, state: $connectionState)
    }

    #if os(macOS)
    private func checkClipboard() {
        guard let candidate = AISettingsHelpers.clipboardString(),
              provider.matchesClipboardAPIKey(candidate) else {
            clipboardKey = nil
            return
        }
        clipboardKey = candidate
    }
    #endif
}

struct AICustomProviderDetailView: View {
    let initialProviderID: String?
    var onCreated: ((String) -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Bindable private var settings = Settings.shared
    @State private var activeProviderID: String?
    @State private var draft = AICustomProviderConfig()
    @State private var apiKeyInput = ""
    @State private var savedKey = ""
    @State private var confirmedKeyHost: String?
    @State private var pendingHostChangeKey: String?
    @State private var isEditingKey = false
    @State private var revealKey = false
    @State private var hoveringReveal = false
    @State private var hoveringRefresh = false
    @State private var justSaved = false
    @State private var modelFilter = ""
    @State private var loadedStorageKey = ""
    @State private var connectionState: AIConnectionState = .idle
    @State private var testTask: Task<Void, Never>?
    @FocusState private var keyFieldFocused: Bool

    init(
        initialProviderID: String?,
        onCreated: ((String) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.initialProviderID = initialProviderID
        self.onCreated = onCreated
        self.onDeleted = onDeleted
        _activeProviderID = State(initialValue: initialProviderID)
    }

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    private var config: AICustomProviderConfig {
        if let id = activeProviderID,
           let saved = settings.aiCustomProviders.first(where: { $0.id == id }) {
            return saved
        }
        return draft
    }

    private var provider: CustomAIProvider {
        CustomAIProvider(config: config)
    }

    private var endpoint: AIProviderEndpoint {
        provider.defaultEndpoint
    }

    private var storageKey: String {
        provider.storageKey(for: endpoint)
    }

    private var allModels: [AIModelOption] {
        guard activeProviderID != nil else { return [] }
        return catalog.allModels(for: provider, endpoint: endpoint)
    }

    private var filteredModels: [AIModelOption] {
        let query = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allModels }
        return allModels.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    private var showModelFilter: Bool {
        !allModels.isEmpty && (allModels.count > 8 || !modelFilter.isEmpty)
    }

    private var isRefreshing: Bool {
        activeProviderID != nil && catalog.isRefreshing(for: provider, endpoint: endpoint)
    }

    private var lastError: String? {
        activeProviderID == nil ? nil : catalog.lastError(for: provider, endpoint: endpoint)
    }

    private var isCreating: Bool {
        activeProviderID == nil
    }

    private var hasValidBaseURL: Bool {
        config.parsedBaseURL != nil
    }

    private var showKeyEditor: Bool {
        isEditingKey || savedKey.isEmpty
    }

    private var trimmedInput: String {
        apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedInput != savedKey
    }

    private var effectiveKey: String {
        showKeyEditor ? trimmedInput : savedKey
    }

    private var nameBinding: Binding<String> {
        Binding(
            get: { config.name },
            set: { newValue in
                mutateConfig { $0.name = newValue }
            }
        )
    }

    private var protocolBinding: Binding<AIWireProtocol> {
        Binding(
            get: { config.wireProtocol },
            set: { newValue in
                mutateConfig { $0.wireProtocol = newValue }
            }
        )
    }

    private var baseURLBinding: Binding<String> {
        Binding(
            get: { config.baseURL },
            set: { newValue in
                mutateConfig { $0.baseURL = newValue }
            }
        )
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { catalog.isProviderEnabled(provider) },
            set: { catalog.setProviderEnabled($0, for: provider) }
        )
    }

    var body: some View {
        Form {
            Section {
                if !isCreating && hasValidBaseURL {
                    Toggle("启用", isOn: enabledBinding)
                }

                #if os(iOS)
                LabeledContent("名称") {
                    TextField("", text: nameBinding, prompt: Text("自定义名称"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                }
                #else
                TextField("名称", text: nameBinding, prompt: Text("自定义名称"))
                    .focusEffectDisabled()
                #endif

                Picker("协议", selection: protocolBinding) {
                    ForEach(AIWireProtocol.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }

                #if os(iOS)
                LabeledContent("Base URL") {
                    TextField("", text: baseURLBinding, prompt: Text("接口地址"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                }
                #else
                TextField("Base URL", text: baseURLBinding, prompt: Text("接口地址"))
                    .focusEffectDisabled()
                    .autocorrectionDisabled()
                #endif

                keyRow
                if pendingHostChangeKey != nil {
                    hostChangeWarningBanner
                }
                keyActionRow

                if case .failure(let message) = connectionState {
                    AIErrorInlineBanner(message: message)
                }
            } header: {
                #if os(macOS)
                Text(config.displayName)
                #endif
            } footer: {
                baseURLFooter
            }

            Section {
                #if os(iOS)
                modelsSectionRows
                #else
                modelsSection
                #endif
            }

            if activeProviderID != nil {
                Section {
                    Button("删除提供商", role: .destructive, action: deleteProvider)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .navigationTitle(config.displayName)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            loadKey()
        }
        .onDisappear {
            testTask?.cancel()
            revealKey = false
        }
        .onChange(of: config.baseURL) {
            testTask?.cancel()
            connectionState = .idle
            catalog.reconcileActiveSelectionIfNeeded()
        }
        .onChange(of: config.serviceHostKey) { _, newHost in
            guard !isCreating,
                  !savedKey.isEmpty,
                  let confirmedKeyHost,
                  let newHost,
                  newHost != confirmedKeyHost else { return }
            AIKeychain.delete(for: storageKey)
            catalog.markKeyUpdated(for: storageKey, hasKey: false)
            pendingHostChangeKey = savedKey
            savedKey = ""
            apiKeyInput = ""
            isEditingKey = true
            revealKey = false
            justSaved = false
        }
        .onChange(of: config.wireProtocol) {
            testTask?.cancel()
            connectionState = .idle
        }
        .onChange(of: apiKeyInput) {
            testTask?.cancel()
            if connectionState != .idle {
                connectionState = .idle
            }
        }
        .onChange(of: allModels.count) {
            if allModels.isEmpty {
                modelFilter = ""
            }
        }
    }

    @ViewBuilder
    private var baseURLFooter: some View {
        let raw = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preview = config.resolvedEndpointPreview {
            Text(verbatim: "请求地址：POST \(preview)")
                .font(AISettingsTypography.metaMono)
        } else if !raw.isEmpty {
            Text("请输入以 http:// 或 https:// 开头的有效地址。")
                .foregroundStyle(.red)
        } else {
            #if os(iOS)
            Text(verbatim: "支持 OpenAI 兼容网关，例如 https://api.example.com/v1")
            #else
            Text(verbatim: "支持 OpenAI 兼容网关或本地服务，例如 https://api.example.com/v1")
            #endif
        }
    }

    @ViewBuilder
    private var keyRow: some View {
        if showKeyEditor {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    Group {
                        if revealKey {
                            TextField("", text: $apiKeyInput, prompt: Text(provider.apiKeyPlaceholder))
                        } else {
                            SecureField("", text: $apiKeyInput, prompt: Text(provider.apiKeyPlaceholder))
                        }
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($keyFieldFocused)
                    #if os(macOS)
                    .focusEffectDisabled()
                    .frame(maxWidth: 180)
                    #endif
                    .onSubmit {
                        if isCreating {
                            if hasValidBaseURL {
                                createProvider()
                            }
                        } else if hasUnsavedChanges, !trimmedInput.isEmpty {
                            saveKey()
                        }
                    }

                    if !apiKeyInput.isEmpty {
                        AIRevealKeyButton(revealKey: $revealKey, hovering: $hoveringReveal)
                    }
                }
            }
        } else {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    Text(revealKey ? savedKey : AISettingsHelpers.maskedKey(savedKey))
                        .font(AISettingsTypography.itemMono)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)

                    AIRevealKeyButton(revealKey: $revealKey, hovering: $hoveringReveal)
                }
            }
        }
    }

    private var hostChangeWarningBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.orange)
                Text("服务地址主机已变更，原密钥已停用。请重新输入新密钥，或确认继续使用原密钥。")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button("忽略", action: dismissHostChangeKey)
                    .aiActionStyle()
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif

                Button("继续使用原密钥", action: confirmReuseKey)
                    .aiActionStyle(prominent: true)
                    .disabled(!hasValidBaseURL)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            }
        }
        .padding(.vertical, 2)
    }

    private var keyActionRow: some View {
        HStack(spacing: 8) {
            if isCreating {
                Text(trimmedInput.isEmpty ? "未配置密钥" : "已输入密钥")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Button("添加提供商", action: createProvider)
                    .aiActionStyle(prominent: true)
                    .disabled(!hasValidBaseURL)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            } else {
                AIKeyStatusView(
                    connectionState: connectionState,
                    justSaved: justSaved,
                    showKeyEditor: showKeyEditor,
                    hasSavedKey: !savedKey.isEmpty,
                    emptyPlaceholder: "未配置密钥"
                )

                Spacer(minLength: 8)

                if showKeyEditor {
                    if !savedKey.isEmpty {
                        Button("移除密钥", role: .destructive, action: removeKey)
                            .aiActionStyle()
                            .controlSize(.small)
                            #if os(iOS)
                            .font(.footnote)
                            #endif

                        Button("取消", action: cancelEditing)
                            .aiActionStyle()
                            .controlSize(.small)
                            #if os(iOS)
                            .font(.footnote)
                            #endif

                        Button("保存", action: saveKey)
                            .aiActionStyle(prominent: true)
                            .disabled(!hasUnsavedChanges || trimmedInput.isEmpty)
                            .controlSize(.small)
                            #if os(iOS)
                            .font(.footnote)
                            #endif
                    } else if !trimmedInput.isEmpty {
                        Button("保存", action: saveKey)
                            .aiActionStyle(prominent: true)
                            .controlSize(.small)
                            #if os(iOS)
                            .font(.footnote)
                            #endif
                    } else {
                        Button("测试连接", action: runConnectionTest)
                            .aiActionStyle()
                            .disabled(!hasValidBaseURL || connectionState == .testing)
                            .controlSize(.small)
                            #if os(iOS)
                            .font(.footnote)
                            #endif
                    }
                } else {
                    Button("测试连接", action: runConnectionTest)
                        .aiActionStyle()
                        .disabled(!hasValidBaseURL || connectionState == .testing)
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif

                    Button("修改", action: beginEditing)
                        .aiActionStyle()
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif
                }
            }
        }
    }

    private var modelsHeaderBar: some View {
        let visibleTotal = allModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let filteredVisible = filteredModels.filter { !catalog.isModelHidden($0.id, for: provider, endpoint: endpoint) }.count
        let allFilteredSelected = !filteredModels.isEmpty && filteredVisible == filteredModels.count
        let hasFilter = !modelFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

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

            let refreshDisabled = isCreating || !hasValidBaseURL || isRefreshing
            AIRefreshModelsButton(
                isRefreshing: isRefreshing,
                disabled: refreshDisabled,
                hovering: $hoveringRefresh,
                action: refreshModels
            )
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var modelsSectionRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            modelsHeaderBar

            if showModelFilter {
                AIModelFilterField(text: $modelFilter)
            }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))

        if allModels.isEmpty {
            Group {
                if isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在获取模型…")
                            .font(AISettingsTypography.meta)
                            .foregroundStyle(.secondary)
                    }
                } else if let error = lastError {
                    modelsErrorRow(error)
                } else {
                    Text(emptyModelsHint)
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
        } else if filteredModels.isEmpty {
            Text("未找到匹配的模型")
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
        } else {
            ForEach(filteredModels) { model in
                AIModelToggleRow(
                    model: model,
                    isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint),
                    onToggle: { visible in
                        catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
                    }
                )
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }

        if !allModels.isEmpty, let error = lastError {
            modelsErrorRow(error)
        }
    }
    #else
    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            modelsHeaderBar

            if showModelFilter {
                AIModelFilterField(text: $modelFilter)
            }

            if allModels.isEmpty {
                if isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在获取模型…")
                            .font(AISettingsTypography.meta)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } else if let error = lastError {
                    modelsErrorRow(error)
                        .padding(.vertical, 2)
                } else {
                    Text(emptyModelsHint)
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                }
            } else if filteredModels.isEmpty {
                Text("未找到匹配的模型")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 1)
                        }

                        AIModelToggleRow(
                            model: model,
                            isVisible: !catalog.isModelHidden(model.id, for: provider, endpoint: endpoint),
                            onToggle: { visible in
                                catalog.setModelHidden(!visible, modelID: model.id, for: provider, endpoint: endpoint)
                            }
                        )
                    }
                }
            }

            if !allModels.isEmpty, let error = lastError {
                modelsErrorRow(error)
            }
        }
        .padding(.vertical, 2)
    }
    #endif

    private var emptyModelsHint: String {
        if !hasValidBaseURL {
            return "填写接口地址后可获取模型"
        }
        if isCreating {
            return "添加提供商后将自动获取模型列表"
        }
        return "刷新以获取模型"
    }

    private func modelsErrorRow(_ error: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(error)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !isCreating && hasValidBaseURL {
                Button("重试", action: refreshModels)
                    .aiActionStyle()
                    .disabled(isRefreshing)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            }
        }
    }

    private func refreshModels() {
        guard !isCreating, hasValidBaseURL, !isRefreshing else { return }
        let targetProvider = provider
        let targetEndpoint = endpoint
        let key = effectiveKey
        Task {
            await catalog.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: key)
        }
    }

    private func createProvider() {
        guard isCreating, hasValidBaseURL else { return }
        let created = draft
        let trimmedKey = trimmedInput
        settings.aiCustomProviders.append(created)
        activeProviderID = created.id
        onCreated?(created.id)
        let keySlot = storageKey
        if !trimmedKey.isEmpty {
            if AIKeychain.save(apiKey: trimmedKey, for: keySlot) {
                catalog.markKeyUpdated(for: keySlot, hasKey: true)
                savedKey = trimmedKey
                apiKeyInput = trimmedKey
                confirmedKeyHost = created.serviceHostKey
                isEditingKey = false
                revealKey = false
                keyFieldFocused = false
            } else {
                connectionState = .failure("无法将密钥保存到钥匙串")
            }
        }
        refreshModels()
    }

    private func mutateConfig(_ mutate: (inout AICustomProviderConfig) -> Void) {
        if let id = activeProviderID,
           let index = settings.aiCustomProviders.firstIndex(where: { $0.id == id }) {
            mutate(&settings.aiCustomProviders[index])
        } else {
            mutate(&draft)
        }
    }

    private func deleteProvider() {
        guard let id = activeProviderID else { return }
        testTask?.cancel()
        catalog.removeCustomProvider(id: id)
        if let onDeleted {
            onDeleted()
        } else {
            dismiss()
        }
    }

    private func loadKey() {
        guard activeProviderID != nil else {
            savedKey = ""
            apiKeyInput = ""
            confirmedKeyHost = nil
            pendingHostChangeKey = nil
            isEditingKey = true
            revealKey = false
            return
        }
        let key = AIKeychain.apiKey(for: storageKey) ?? ""
        savedKey = key
        apiKeyInput = key
        confirmedKeyHost = key.isEmpty ? nil : config.serviceHostKey
        pendingHostChangeKey = nil
        isEditingKey = key.isEmpty
        revealKey = false
    }

    private func beginEditing() {
        testTask?.cancel()
        connectionState = .idle
        apiKeyInput = savedKey
        isEditingKey = true
        DispatchQueue.main.async {
            keyFieldFocused = true
        }
    }

    private func cancelEditing() {
        apiKeyInput = savedKey
        isEditingKey = false
        revealKey = false
        keyFieldFocused = false
    }

    private func saveKey() {
        guard activeProviderID != nil else { return }
        let trimmed = trimmedInput
        guard !trimmed.isEmpty else { return }
        let keySlot = storageKey
        testTask?.cancel()
        guard AIKeychain.save(apiKey: trimmed, for: keySlot) else {
            justSaved = false
            connectionState = .failure("无法将密钥保存到钥匙串")
            return
        }
        catalog.markKeyUpdated(for: keySlot, hasKey: true)
        savedKey = trimmed
        apiKeyInput = trimmed
        confirmedKeyHost = config.serviceHostKey
        pendingHostChangeKey = nil
        isEditingKey = false
        revealKey = false
        keyFieldFocused = false
        connectionState = .idle
        justSaved = true
        let targetProvider = provider
        let targetEndpoint = endpoint
        Task {
            if hasValidBaseURL, allModels.isEmpty {
                await catalog.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: trimmed)
            }
            try? await Task.sleep(for: .seconds(2))
            justSaved = false
        }
    }

    private func confirmReuseKey() {
        guard activeProviderID != nil, let pending = pendingHostChangeKey, !pending.isEmpty else { return }
        apiKeyInput = pending
        saveKey()
    }

    private func dismissHostChangeKey() {
        pendingHostChangeKey = nil
        confirmedKeyHost = nil
    }

    private func removeKey() {
        guard activeProviderID != nil else { return }
        testTask?.cancel()
        let keySlot = storageKey
        AIKeychain.delete(for: keySlot)
        catalog.markKeyUpdated(for: keySlot, hasKey: false)
        savedKey = ""
        apiKeyInput = ""
        confirmedKeyHost = nil
        pendingHostChangeKey = nil
        isEditingKey = true
        revealKey = false
        keyFieldFocused = false
        connectionState = .idle
        justSaved = false
    }

    private func runConnectionTest() {
        guard hasValidBaseURL else { return }
        testTask?.cancel()
        testTask = AIConnectionState.test(provider: provider, endpoint: endpoint, key: effectiveKey, state: $connectionState)
    }
}

private extension View {
    @ViewBuilder
    func aiActionStyle(prominent: Bool = false) -> some View {
        #if os(macOS)
        buttonStyle(AIActionButtonStyle(prominent: prominent))
        #else
        if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
        #endif
    }
}

#if os(macOS)
private struct AIActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let foreground: Color = configuration.role == .destructive ? .red : (prominent ? .white : .primary)
        configuration.label
            .font(AISettingsTypography.meta)
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .frame(height: AISettingsTypography.inlineControlHeight)
            .background(
                prominent ? Color.accentColor : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(.rect)
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
    }
}
#endif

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

private struct AIRevealKeyButton: View {
    @Binding var revealKey: Bool
    @Binding var hovering: Bool

    var body: some View {
        Button {
            revealKey.toggle()
        } label: {
            Image(systemName: revealKey ? "eye.slash" : "eye")
                .font(AISettingsTypography.item)
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: AISettingsTypography.iconButtonSize, height: AISettingsTypography.iconButtonSize)
                .background(
                    hovering ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(revealKey ? "隐藏密钥" : "显示密钥")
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
    @Binding var hovering: Bool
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

private struct AIKeyStatusView: View {
    let connectionState: AIConnectionState
    let justSaved: Bool
    let showKeyEditor: Bool
    let hasSavedKey: Bool
    let emptyPlaceholder: String

    var body: some View {
        switch connectionState {
        case .testing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("测试中…")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }
        case .success:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.green)
                Text("连接正常")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }
        case .failure:
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
                Text("连接失败")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
            }
        case .idle:
            if justSaved {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                    Text("已保存")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                }
            } else if showKeyEditor {
                Text(hasSavedKey ? "编辑中" : emptyPlaceholder)
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.shield")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                    Text("已存入钥匙串")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AIErrorInlineBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "xmark.circle.fill")
                .font(AISettingsTypography.meta)
                .foregroundStyle(.red)
            Text(message)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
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

private enum AISettingsTypography {
    #if os(iOS)
    static let item: Font = .subheadline
    static let itemMono: Font = .subheadline.monospaced()
    static let itemIcon: Font = .body
    static let meta: Font = .footnote
    static let metaMedium: Font = .footnote.weight(.medium)
    static let metaMono: Font = .caption.monospaced()
    static let badge: Font = .caption2.weight(.medium)
    static let badgeIcon: Font = .caption2
    static let modelRowMinHeight: CGFloat = 28
    static let iconButtonSize: CGFloat = 30
    static let inlineControlHeight: CGFloat = 34
    #else
    static let item: Font = .system(size: 13)
    static let itemMono: Font = .system(size: 12.5, design: .monospaced)
    static let itemIcon: Font = .system(size: 13.5)
    static let meta: Font = .system(size: 12)
    static let metaMedium: Font = .system(size: 11.5, weight: .medium)
    static let metaMono: Font = .system(size: 11, design: .monospaced)
    static let badge: Font = .system(size: 10.5, weight: .medium)
    static let badgeIcon: Font = .system(size: 10)
    static let modelRowMinHeight: CGFloat = 28
    static let iconButtonSize: CGFloat = 24
    static let inlineControlHeight: CGFloat = 22
    #endif
}

private enum AISettingsHelpers {
    static func maskedKey(_ key: String) -> String {
        guard key.count > 10 else {
            return String(repeating: "•", count: max(key.count, 8))
        }
        let prefix = key.prefix(3)
        let suffix = key.suffix(4)
        return "\(prefix)••••••\(suffix)"
    }

    #if os(macOS)
    static func clipboardString() -> String? {
        NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif
}
