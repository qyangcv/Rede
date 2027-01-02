import SwiftUI

enum AIConnectionState: Equatable {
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
                    for: provider, selectedID: AIConfig.shared.modelID, endpoint: endpoint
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

@MainActor
struct AIKeyEditor {
    var apiKeyInput = ""
    private(set) var savedKey = ""
    private var isEditingKey = false
    var revealKey = false
    var justSaved = false
    var connectionState: AIConnectionState = .idle
    var testTask: Task<Void, Never>?

    var showKeyEditor: Bool { isEditingKey || savedKey.isEmpty }
    var trimmedInput: String { apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSave: Bool { !trimmedInput.isEmpty && trimmedInput != savedKey }

    var maskedKey: String {
        let key = savedKey
        guard key.count > 10 else {
            return String(repeating: "•", count: max(key.count, 8))
        }
        let prefix = key.prefix(3)
        let suffix = key.suffix(4)
        return "\(prefix)••••••\(suffix)"
    }

    mutating func load(_ key: String) {
        savedKey = key
        cancelEditing()
    }

    mutating func resetTest() {
        testTask?.cancel()
        connectionState = .idle
    }

    mutating func beginEditing() {
        resetTest()
        apiKeyInput = savedKey
        isEditingKey = true
    }

    mutating func cancelEditing() {
        apiKeyInput = savedKey
        isEditingKey = false
        revealKey = false
    }

    mutating func store(_ key: String, for slot: String) -> Bool {
        guard KeychainStore.ai.save(key, for: slot) else {
            connectionState = .failure("无法将密钥保存到钥匙串")
            return false
        }
        AIModelCatalog.shared.markKeyUpdated(for: slot, hasKey: true)
        load(key)
        return true
    }

    mutating func save(for slot: String) -> String? {
        let key = trimmedInput
        guard !key.isEmpty else { return nil }
        testTask?.cancel()
        guard store(key, for: slot) else {
            justSaved = false
            return nil
        }
        justSaved = true
        connectionState = .idle
        return key
    }

    mutating func remove(for slot: String, clearModels: Bool) {
        resetTest()
        KeychainStore.ai.delete(for: slot)
        AIModelCatalog.shared.markKeyUpdated(for: slot, hasKey: false, clearModels: clearModels)
        load("")
        justSaved = false
    }
}

struct AIKeyActions: View {
    let editor: AIKeyEditor
    let requiresKey: Bool
    let canTest: Bool
    let remove: () -> Void
    let cancel: () -> Void
    let save: () -> Void
    let test: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            AIKeyStatusView(
                connectionState: editor.connectionState,
                justSaved: editor.justSaved,
                showKeyEditor: editor.showKeyEditor,
                hasSavedKey: !editor.savedKey.isEmpty,
                emptyPlaceholder: "未配置密钥"
            )
            Spacer(minLength: 8)
            if editor.showKeyEditor && !editor.savedKey.isEmpty {
                Button("移除密钥", role: .destructive, action: remove).aiActionStyle()
                Button("取消", action: cancel).aiActionStyle()
            }
            if editor.showKeyEditor && (requiresKey || !editor.savedKey.isEmpty || !editor.trimmedInput.isEmpty) {
                Button("保存", action: save)
                    .aiActionStyle(prominent: true)
                    .disabled(!editor.canSave)
            } else {
                Button("测试连接", action: test)
                    .aiActionStyle()
                    .disabled(!canTest || editor.connectionState == .testing)
            }
            if !editor.showKeyEditor {
                Button("修改", action: edit).aiActionStyle()
            }
        }
        .controlSize(.small)
    }
}

struct AIRevealKeyButton: View {
    @Binding var revealKey: Bool
    #if os(macOS)
    @State private var hovering = false
    #endif

    var body: some View {
        Button {
            revealKey.toggle()
        } label: {
            #if os(macOS)
            Image(systemName: revealKey ? "eye.slash" : "eye")
                .macIcon(.compactAction)
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: AISettingsTypography.iconButtonSize, height: AISettingsTypography.iconButtonSize)
                .background(
                    hovering ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: MacIconRole.compactAction.cornerRadius)
                )
                .contentShape(.rect)
            #else
            Image(systemName: revealKey ? "eye.slash" : "eye")
                .mobileIcon(.compactAction)
                .foregroundStyle(.secondary)
                .frame(width: AISettingsTypography.iconButtonSize, height: AISettingsTypography.iconButtonSize)
                .contentShape(.rect)
                .hoverEffect(.highlight)
            #endif
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(revealKey ? "隐藏密钥" : "显示密钥")
        #endif
    }
}

struct AIErrorInlineBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            #if os(macOS)
            Image(systemName: "exclamationmark.circle.fill")
                .macIcon(.inlineMeta)
                .foregroundStyle(.red)
            #else
            Image(systemName: "exclamationmark.circle.fill")
                .mobileIcon(.inlineMeta)
                .foregroundStyle(.red)
            #endif
            Text(message)
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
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
                #if os(iOS)
                Image(systemName: "checkmark.circle.fill")
                    .mobileIcon(.inlineMeta)
                    .foregroundStyle(.green)
                #else
                Image(systemName: "checkmark.circle.fill")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.green)
                #endif
                Text("连接正常")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.secondary)
            }
        case .failure:
            HStack(spacing: 5) {
                #if os(iOS)
                Image(systemName: "exclamationmark.circle.fill")
                    .mobileIcon(.inlineMeta)
                    .foregroundStyle(.red)
                #else
                Image(systemName: "exclamationmark.circle.fill")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
                #endif
                Text("连接失败")
                    .font(AISettingsTypography.meta)
                    .foregroundStyle(.red)
            }
        case .idle:
            if justSaved {
                HStack(spacing: 5) {
                    #if os(iOS)
                    Image(systemName: "checkmark.circle.fill")
                        .mobileIcon(.inlineMeta)
                        .foregroundStyle(.secondary)
                    #else
                    Image(systemName: "checkmark.circle.fill")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                    #endif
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
                    #if os(iOS)
                    Image(systemName: "checkmark.shield")
                        .mobileIcon(.inlineMeta)
                        .foregroundStyle(.secondary)
                    #else
                    Image(systemName: "checkmark.shield")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                    #endif
                    Text("已存入钥匙串")
                        .font(AISettingsTypography.meta)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
