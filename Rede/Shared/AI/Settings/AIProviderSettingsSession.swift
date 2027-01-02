import Observation
import SwiftUI

@MainActor
@Observable
final class AIPresetProviderSession {
    let provider: any AIProvider
    var editor = AIKeyEditor()
    var modelFilter = ""
    @ObservationIgnored private var loadedStorageKey = ""

    init(provider: any AIProvider) {
        self.provider = provider
    }

    private var catalog: AIModelCatalog { .shared }

    var endpoint: AIProviderEndpoint {
        catalog.activeEndpoint(for: provider)
    }

    var storageKey: String {
        provider.storageKey(for: endpoint)
    }

    var allModels: [AIModelOption] {
        catalog.allModels(for: provider, endpoint: endpoint)
    }

    var isRefreshing: Bool {
        catalog.isRefreshing(for: provider, endpoint: endpoint)
    }

    var lastError: String? {
        catalog.lastError(for: provider, endpoint: endpoint)
    }

    var effectiveKey: String? {
        let candidate = editor.showKeyEditor ? editor.trimmedInput : editor.savedKey
        return candidate.isEmpty ? nil : candidate
    }

    var showsModelsSection: Bool {
        !editor.savedKey.isEmpty || !allModels.isEmpty || isRefreshing || lastError != nil
    }

    var keyFooterText: AttributedString? {
        guard let url = endpoint.apiKeyURL else { return nil }
        return try? AttributedString(markdown: "前往 [\(endpoint.platformName)](\(url.absoluteString)) 获取密钥。")
    }

    var enabledBinding: Binding<Bool> {
        Binding(
            get: { [weak self] in
                guard let self else { return false }
                return self.catalog.isProviderEnabled(self.provider)
            },
            set: { [weak self] enabled in
                guard let self else { return }
                self.catalog.setProviderEnabled(enabled, for: self.provider)
            }
        )
    }

    private var connectionStateBinding: Binding<AIConnectionState> {
        Binding(
            get: { [weak self] in self?.editor.connectionState ?? .idle },
            set: { [weak self] in self?.editor.connectionState = $0 }
        )
    }

    func selectEndpoint(_ newID: String) -> Bool {
        AIConfig.shared.setEndpoint(newID, for: provider.id)
        return syncEndpointStateIfNeeded()
    }

    func appear() {
        loadedStorageKey = storageKey
        loadKey()
    }

    func disappear() {
        editor.testTask?.cancel()
        editor.revealKey = false
        AIConfig.shared.flushPendingSaves()
    }

    func refreshInitialModelsIfNeeded() async {
        let key = KeychainStore.ai.string(for: storageKey) ?? ""
        if !key.isEmpty, allModels.isEmpty {
            await catalog.refresh(provider: provider, endpoint: endpoint, apiKey: key)
        }
    }

    @discardableResult
    func syncEndpointStateIfNeeded() -> Bool {
        let current = storageKey
        guard loadedStorageKey != current else { return false }
        loadedStorageKey = current
        editor.resetTest()
        editor.justSaved = false
        modelFilter = ""
        loadKey()
        return true
    }

    func loadKey() {
        editor.load(KeychainStore.ai.string(for: storageKey) ?? "")
    }

    func handleInputChanged() {
        editor.resetTest()
    }

    func handleModelCountChanged() {
        if allModels.isEmpty {
            modelFilter = ""
        }
    }

    func beginEditing() {
        editor.beginEditing()
    }

    func cancelEditing() {
        editor.cancelEditing()
    }

    @discardableResult
    func saveKey() -> Bool {
        guard let trimmed = editor.save(for: storageKey) else { return false }
        let targetProvider = provider
        let targetEndpoint = endpoint
        Task { [weak self] in
            await AIModelCatalog.shared.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: trimmed)
            try? await Task.sleep(for: .seconds(2))
            self?.editor.justSaved = false
        }
        return true
    }

    func removeKey() {
        editor.remove(for: storageKey, clearModels: true)
    }

    func refreshModels() {
        let targetProvider = provider
        let targetEndpoint = endpoint
        let key = effectiveKey
        Task {
            await AIModelCatalog.shared.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: key)
        }
    }

    func runConnectionTest() {
        guard let key = effectiveKey else { return }
        editor.testTask?.cancel()
        editor.testTask = AIConnectionState.test(
            provider: provider, endpoint: endpoint, key: key, state: connectionStateBinding
        )
    }
}

@MainActor
@Observable
final class AICustomProviderSession {
    let initialProviderID: String?
    private(set) var activeProviderID: String?
    private var draft = AICustomProviderConfig()
    var editor = AIKeyEditor()
    private var confirmedKeyHost: String?
    private(set) var pendingHostChangeKey: String?
    var modelFilter = ""

    init(initialProviderID: String?) {
        self.initialProviderID = initialProviderID
        self.activeProviderID = initialProviderID
    }

    private var catalog: AIModelCatalog { .shared }
    private var aiConfig: AIConfig { .shared }

    var config: AICustomProviderConfig {
        if let id = activeProviderID,
           let saved = aiConfig.customProviders.first(where: { $0.id == id }) {
            return saved
        }
        return draft
    }

    var provider: CustomAIProvider {
        CustomAIProvider(config: config)
    }

    var endpoint: AIProviderEndpoint {
        provider.defaultEndpoint
    }

    var storageKey: String {
        provider.storageKey(for: endpoint)
    }

    var allModels: [AIModelOption] {
        guard activeProviderID != nil else { return [] }
        return catalog.allModels(for: provider, endpoint: endpoint)
    }

    var isRefreshing: Bool {
        activeProviderID != nil && catalog.isRefreshing(for: provider, endpoint: endpoint)
    }

    var lastError: String? {
        activeProviderID == nil ? nil : catalog.lastError(for: provider, endpoint: endpoint)
    }

    var isCreating: Bool {
        activeProviderID == nil
    }

    var hasValidBaseURL: Bool {
        config.parsedBaseURL != nil
    }

    var effectiveKey: String {
        editor.showKeyEditor ? editor.trimmedInput : editor.savedKey
    }

    var emptyModelsHint: String {
        if !hasValidBaseURL {
            return "填写接口地址后可获取模型"
        }
        if isCreating {
            return "添加提供商后将自动获取模型列表"
        }
        return "刷新以获取模型"
    }

    var nameBinding: Binding<String> {
        Binding(
            get: { [weak self] in self?.config.name ?? "" },
            set: { [weak self] newValue in
                self?.mutateConfig { $0.name = newValue }
            }
        )
    }

    var protocolBinding: Binding<AIWireProtocol> {
        Binding(
            get: { [weak self] in self?.config.wireProtocol ?? .responses },
            set: { [weak self] newValue in
                guard let self else { return }
                self.mutateConfig { $0.wireProtocol = newValue }
                self.editor.resetTest()
            }
        )
    }

    var baseURLBinding: Binding<String> {
        Binding(
            get: { [weak self] in self?.config.baseURL ?? "" },
            set: { [weak self] newValue in
                guard let self else { return }
                self.mutateConfig { $0.baseURL = newValue }
                self.editor.resetTest()
            }
        )
    }

    var enabledBinding: Binding<Bool> {
        Binding(
            get: { [weak self] in
                guard let self else { return false }
                return self.catalog.isProviderEnabled(self.provider)
            },
            set: { [weak self] enabled in
                guard let self else { return }
                self.catalog.setProviderEnabled(enabled, for: self.provider)
            }
        )
    }

    private var connectionStateBinding: Binding<AIConnectionState> {
        Binding(
            get: { [weak self] in self?.editor.connectionState ?? .idle },
            set: { [weak self] in self?.editor.connectionState = $0 }
        )
    }

    func appear() {
        loadKey()
    }

    func disappear() {
        editor.testTask?.cancel()
        editor.revealKey = false
        aiConfig.flushPendingSaves()
    }

    func loadKey() {
        let key = activeProviderID == nil ? "" : (KeychainStore.ai.string(for: storageKey) ?? "")
        editor.load(key)
        confirmedKeyHost = key.isEmpty ? nil : config.serviceHostKey
        pendingHostChangeKey = nil
    }

    func handleHostChange(_ newHost: String?) {
        guard !isCreating,
              !editor.savedKey.isEmpty,
              let confirmedKeyHost,
              let newHost,
              newHost != confirmedKeyHost else { return }
        KeychainStore.ai.delete(for: storageKey)
        catalog.markKeyUpdated(for: storageKey, hasKey: false)
        pendingHostChangeKey = editor.savedKey
        editor.load("")
        editor.justSaved = false
    }

    func handleInputChanged() {
        editor.resetTest()
    }

    func handleModelCountChanged() {
        if allModels.isEmpty {
            modelFilter = ""
        }
    }

    func beginEditing() {
        editor.beginEditing()
    }

    func cancelEditing() {
        editor.cancelEditing()
    }

    @discardableResult
    func createProvider(onCreated: ((String) -> Void)?) -> Bool {
        guard isCreating, hasValidBaseURL else { return false }
        let created = draft
        let trimmedKey = editor.trimmedInput
        aiConfig.addCustomProvider(created)
        activeProviderID = created.id
        onCreated?(created.id)
        let savedKey = !trimmedKey.isEmpty && editor.store(trimmedKey, for: storageKey)
        if savedKey {
            confirmedKeyHost = created.serviceHostKey
        }
        refreshModels()
        return savedKey
    }

    @discardableResult
    func saveKey() -> Bool {
        guard activeProviderID != nil else { return false }
        guard let trimmed = editor.save(for: storageKey) else { return false }
        confirmedKeyHost = config.serviceHostKey
        pendingHostChangeKey = nil
        let targetProvider = provider
        let targetEndpoint = endpoint
        let shouldRefresh = hasValidBaseURL && allModels.isEmpty
        Task { [weak self] in
            if shouldRefresh {
                await AIModelCatalog.shared.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: trimmed)
            }
            try? await Task.sleep(for: .seconds(2))
            self?.editor.justSaved = false
        }
        return true
    }

    @discardableResult
    func confirmReuseKey() -> Bool {
        guard activeProviderID != nil, let pending = pendingHostChangeKey, !pending.isEmpty else { return false }
        editor.apiKeyInput = pending
        return saveKey()
    }

    func dismissHostChangeKey() {
        pendingHostChangeKey = nil
        confirmedKeyHost = nil
    }

    func removeKey() {
        guard activeProviderID != nil else { return }
        editor.remove(for: storageKey, clearModels: false)
        confirmedKeyHost = nil
        pendingHostChangeKey = nil
    }

    func deleteProvider(onDeleted: (() -> Void)?, dismiss: DismissAction) {
        guard let id = activeProviderID else { return }
        editor.testTask?.cancel()
        catalog.removeCustomProvider(id: id)
        if let onDeleted {
            onDeleted()
        } else {
            dismiss()
        }
    }

    func refreshModels() {
        guard !isCreating, hasValidBaseURL, !isRefreshing else { return }
        let targetProvider = provider
        let targetEndpoint = endpoint
        let key = effectiveKey
        Task {
            await AIModelCatalog.shared.refresh(provider: targetProvider, endpoint: targetEndpoint, apiKey: key)
        }
    }

    func runConnectionTest() {
        guard hasValidBaseURL else { return }
        editor.testTask?.cancel()
        editor.testTask = AIConnectionState.test(
            provider: provider, endpoint: endpoint, key: effectiveKey, state: connectionStateBinding
        )
    }

    private func mutateConfig(_ mutate: (inout AICustomProviderConfig) -> Void) {
        if let id = activeProviderID,
           aiConfig.customProviders.contains(where: { $0.id == id }) {
            aiConfig.updateCustomProvider(id: id, deferred: true, mutate)
        } else {
            mutate(&draft)
        }
    }
}

struct AIHostChangeWarningBanner: View {
    let canConfirm: Bool
    let onDismiss: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                #if os(iOS)
                Image(systemName: "exclamationmark.triangle.fill")
                    .mobileIcon(.inlineMeta)
                    .foregroundStyle(.orange)
                #else
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.orange)
                #endif
                Text("服务地址主机已变更，原密钥已停用。请重新输入新密钥，或确认继续使用原密钥。")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button("忽略", action: onDismiss)
                    .aiActionStyle()
                    .controlSize(.small)

                Button("继续使用原密钥", action: onConfirm)
                    .aiActionStyle(prominent: true)
                    .disabled(!canConfirm)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}
