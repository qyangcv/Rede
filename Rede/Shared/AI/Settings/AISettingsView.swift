import SwiftUI
#if os(macOS)
import AppKit
#endif

struct AIPresetProviderDetailView: View {
    let provider: any AIProvider

    @Bindable private var settings = Settings.shared
    @State private var editor = AIKeyEditor()
    #if os(macOS)
    @State private var clipboardKey: String?
    #endif
    @State private var modelFilter = ""
    @State private var loadedStorageKey = ""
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

    private var isRefreshing: Bool {
        catalog.isRefreshing(for: provider, endpoint: endpoint)
    }

    private var lastError: String? {
        catalog.lastError(for: provider, endpoint: endpoint)
    }

    private var effectiveKey: String? {
        let candidate = editor.showKeyEditor ? editor.trimmedInput : editor.savedKey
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
                if !editor.savedKey.isEmpty {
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

                if case .failure(let message) = editor.connectionState {
                    AIErrorInlineBanner(message: message)
                }
            } header: {
                #if os(macOS)
                Text(provider.name)
                #endif
            } footer: {
                keyFooterText
            }

            if !editor.savedKey.isEmpty || !allModels.isEmpty || isRefreshing || lastError != nil {
                Section {
                    AIModelSection(
                        provider: provider, endpoint: endpoint, allModels: allModels,
                        isRefreshing: isRefreshing, lastError: lastError,
                        canRefresh: effectiveKey != nil, source: .preset, modelFilter: $modelFilter
                    ) {
                        Task {
                            await catalog.refresh(provider: provider, endpoint: endpoint, apiKey: effectiveKey)
                        }
                    }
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
            editor.testTask?.cancel()
            editor.revealKey = false
        }
        .onChange(of: storageKey) {
            syncEndpointStateIfNeeded()
        }
        .onChange(of: editor.apiKeyInput) {
            editor.resetTest()
        }
        .onChange(of: allModels.count) {
            if allModels.isEmpty {
                modelFilter = ""
            }
        }
    }

    private var keyRow: some View {
        AIKeyRow(
            editor: $editor,
            placeholder: provider.apiKeyPlaceholder, fieldWidth: 160,
            focus: $keyFieldFocused
        ) {
            if editor.canSave {
                saveKey()
            }
        } accessory: {
            #if os(macOS)
            if let clipboardKey, clipboardKey != editor.trimmedInput {
                Button("粘贴") {
                    editor.apiKeyInput = clipboardKey
                    saveKey()
                }
                .aiActionStyle()
                .controlSize(.small)
            }
            #endif
        }
    }

    private var keyActionRow: some View {
        AIKeyActions(
            editor: editor, requiresKey: true, canTest: true,
            remove: removeKey, cancel: cancelEditing, save: saveKey,
            test: runConnectionTest, edit: beginEditing
        )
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

    private func syncEndpointStateIfNeeded() {
        let current = storageKey
        guard loadedStorageKey != current else { return }
        loadedStorageKey = current
        editor.resetTest()
        editor.justSaved = false
        modelFilter = ""
        loadKey()
        #if os(macOS)
        checkClipboard()
        #endif
        catalog.reconcileActiveSelectionIfNeeded()
    }

    private func loadKey() {
        editor.load(AIKeychain.apiKey(for: storageKey) ?? "")
    }

    private func beginEditing() {
        editor.beginEditing()
        #if os(macOS)
        checkClipboard()
        #endif
        DispatchQueue.main.async {
            keyFieldFocused = true
        }
    }

    private func cancelEditing() {
        editor.cancelEditing()
        keyFieldFocused = false
    }

    private func saveKey() {
        guard let trimmed = editor.save(for: storageKey) else { return }
        #if os(macOS)
        clipboardKey = nil
        #endif
        keyFieldFocused = false
        let targetEndpoint = endpoint
        Task {
            await catalog.refresh(provider: provider, endpoint: targetEndpoint, apiKey: trimmed)
            try? await Task.sleep(for: .seconds(2))
            editor.justSaved = false
        }
    }

    private func removeKey() {
        editor.remove(for: storageKey, clearModels: true)
        #if os(macOS)
        clipboardKey = nil
        #endif
        keyFieldFocused = false
    }

    private func runConnectionTest() {
        guard let key = effectiveKey else { return }
        editor.testTask?.cancel()
        editor.testTask = AIConnectionState.test(provider: provider, endpoint: endpoint, key: key, state: $editor.connectionState)
    }

    #if os(macOS)
    private func checkClipboard() {
        guard let candidate = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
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
    @State private var editor = AIKeyEditor()
    @State private var confirmedKeyHost: String?
    @State private var pendingHostChangeKey: String?
    @State private var modelFilter = ""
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

    private var effectiveKey: String {
        editor.showKeyEditor ? editor.trimmedInput : editor.savedKey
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

                if case .failure(let message) = editor.connectionState {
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
                AIModelSection(
                    provider: provider, endpoint: endpoint, allModels: allModels,
                    isRefreshing: isRefreshing, lastError: lastError,
                    canRefresh: !isCreating && hasValidBaseURL, source: .custom(emptyHint: emptyModelsHint),
                    modelFilter: $modelFilter, refresh: refreshModels
                )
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
            editor.testTask?.cancel()
            editor.revealKey = false
        }
        .onChange(of: config.baseURL) {
            editor.resetTest()
            catalog.reconcileActiveSelectionIfNeeded()
        }
        .onChange(of: config.serviceHostKey) { _, newHost in
            guard !isCreating,
                  !editor.savedKey.isEmpty,
                  let confirmedKeyHost,
                  let newHost,
                  newHost != confirmedKeyHost else { return }
            AIKeychain.delete(for: storageKey)
            catalog.markKeyUpdated(for: storageKey, hasKey: false)
            pendingHostChangeKey = editor.savedKey
            editor.load("")
            editor.justSaved = false
        }
        .onChange(of: config.wireProtocol) {
            editor.resetTest()
        }
        .onChange(of: editor.apiKeyInput) {
            editor.resetTest()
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

    private var keyRow: some View {
        AIKeyRow(
            editor: $editor,
            placeholder: provider.apiKeyPlaceholder, fieldWidth: 180,
            focus: $keyFieldFocused
        ) {
            if isCreating {
                if hasValidBaseURL {
                    createProvider()
                }
            } else if editor.canSave {
                saveKey()
            }
        } accessory: {
            EmptyView()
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
                Text(editor.trimmedInput.isEmpty ? "未配置密钥" : "已输入密钥")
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
                AIKeyActions(
                    editor: editor, requiresKey: false, canTest: hasValidBaseURL,
                    remove: removeKey, cancel: cancelEditing, save: saveKey,
                    test: runConnectionTest, edit: beginEditing
                )
            }
        }
    }

    private var emptyModelsHint: String {
        if !hasValidBaseURL {
            return "填写接口地址后可获取模型"
        }
        if isCreating {
            return "添加提供商后将自动获取模型列表"
        }
        return "刷新以获取模型"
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
        let trimmedKey = editor.trimmedInput
        settings.aiCustomProviders.append(created)
        activeProviderID = created.id
        onCreated?(created.id)
        if !trimmedKey.isEmpty, editor.store(trimmedKey, for: storageKey) {
            confirmedKeyHost = created.serviceHostKey
            keyFieldFocused = false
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
        editor.testTask?.cancel()
        catalog.removeCustomProvider(id: id)
        if let onDeleted {
            onDeleted()
        } else {
            dismiss()
        }
    }

    private func loadKey() {
        let key = activeProviderID == nil ? "" : (AIKeychain.apiKey(for: storageKey) ?? "")
        editor.load(key)
        confirmedKeyHost = key.isEmpty ? nil : config.serviceHostKey
        pendingHostChangeKey = nil
    }

    private func beginEditing() {
        editor.beginEditing()
        DispatchQueue.main.async {
            keyFieldFocused = true
        }
    }

    private func cancelEditing() {
        editor.cancelEditing()
        keyFieldFocused = false
    }

    private func saveKey() {
        guard activeProviderID != nil else { return }
        guard let trimmed = editor.save(for: storageKey) else { return }
        confirmedKeyHost = config.serviceHostKey
        pendingHostChangeKey = nil
        keyFieldFocused = false
        let targetProvider = provider
        let targetEndpoint = endpoint
        Task {
            if hasValidBaseURL, allModels.isEmpty {
                await catalog.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: trimmed)
            }
            try? await Task.sleep(for: .seconds(2))
            editor.justSaved = false
        }
    }

    private func confirmReuseKey() {
        guard activeProviderID != nil, let pending = pendingHostChangeKey, !pending.isEmpty else { return }
        editor.apiKeyInput = pending
        saveKey()
    }

    private func dismissHostChangeKey() {
        pendingHostChangeKey = nil
        confirmedKeyHost = nil
    }

    private func removeKey() {
        guard activeProviderID != nil else { return }
        editor.remove(for: storageKey, clearModels: false)
        confirmedKeyHost = nil
        pendingHostChangeKey = nil
        keyFieldFocused = false
    }

    private func runConnectionTest() {
        guard hasValidBaseURL else { return }
        editor.testTask?.cancel()
        editor.testTask = AIConnectionState.test(provider: provider, endpoint: endpoint, key: effectiveKey, state: $editor.connectionState)
    }
}

extension View {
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

enum AISettingsTypography {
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
