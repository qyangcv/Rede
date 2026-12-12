import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct AISettingsPane: View {
    private enum ConnectionState: Equatable {
        case idle
        case testing
        case success
        case failure(String)
    }

    @Bindable private var settings = Settings.shared
    @State private var apiKeyInput = ""
    @State private var savedKey = ""
    @State private var clipboardKey: String?
    @State private var isEditingKey = false
    @State private var revealKey = false
    @State private var hoveringReveal = false
    @State private var hoveringRefresh = false
    @State private var justSaved = false
    @State private var connectionState: ConnectionState = .idle
    @State private var testTask: Task<Void, Never>?
    @FocusState private var keyFieldFocused: Bool

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    private var provider: AIProviderProfile {
        AIProviderProfile.profile(id: settings.aiProviderID)
    }

    private var availableModels: [AIModelOption] {
        catalog.models(for: provider)
    }

    private var showKeyEditor: Bool {
        isEditingKey || savedKey.isEmpty
    }

    private var hasUnsavedChanges: Bool {
        trimmedInput != savedKey
    }

    private var effectiveKey: String? {
        let candidate = showKeyEditor ? trimmedInput : savedKey
        return candidate.isEmpty ? nil : candidate
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.aiEnabled) {
                    Text("启用 AI 功能")
                    Text("在阅读器工具栏与划词菜单中使用 AI 伴读")
                }
            }

            if settings.aiEnabled {
                Section {
                    if AIProviderProfile.all.count > 1 {
                        Picker("服务商", selection: $settings.aiProviderID) {
                            ForEach(AIProviderProfile.all) { item in
                                Text(item.name).tag(item.id)
                            }
                        }
                    }

                    keyRow
                    keyActionRow

                    if case .failure(let message) = connectionState {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.red)
                            Text(message)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    if !savedKey.isEmpty || !availableModels.isEmpty || catalog.isRefreshing || catalog.lastError != nil {
                        modelsRow
                    }
                } header: {
                    Text(AIProviderProfile.all.count > 1 ? "服务商" : provider.name)
                } footer: {
                    keyFooterText
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loadKey()
            checkClipboard()
        }
        .task(id: settings.aiEnabled) {
            if settings.aiEnabled, availableModels.isEmpty, !savedKey.isEmpty {
                await catalog.refresh(provider: provider, apiKey: savedKey)
            }
        }
        .onDisappear {
            testTask?.cancel()
            revealKey = false
        }
        .onChange(of: settings.aiProviderID) {
            connectionState = .idle
            loadKey()
            Task {
                await catalog.refresh(provider: provider, apiKey: savedKey)
            }
        }
        .onChange(of: apiKeyInput) {
            if connectionState != .idle {
                connectionState = .idle
            }
        }
    }

    @ViewBuilder
    private var keyRow: some View {
        if showKeyEditor {
            HStack(spacing: 8) {
                Group {
                    if revealKey {
                        TextField("API Key", text: $apiKeyInput, prompt: Text("sk-..."))
                    } else {
                        SecureField("API Key", text: $apiKeyInput, prompt: Text("sk-..."))
                    }
                }
                .textContentType(.password)
                .focused($keyFieldFocused)
                .onSubmit {
                    if hasUnsavedChanges {
                        saveKey()
                    }
                }

                if !apiKeyInput.isEmpty {
                    revealKeyButton
                }

                if let clipboardKey, clipboardKey != trimmedInput {
                    Button("粘贴") {
                        apiKeyInput = clipboardKey
                        saveKey()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
                }
            }
        } else {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    Text(revealKey ? savedKey : maskedKey(savedKey))
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)

                    revealKeyButton
                }
            }
        }
    }

    private var revealKeyButton: some View {
        Button {
            revealKey.toggle()
        } label: {
            Image(systemName: revealKey ? "eye.slash" : "eye")
                .font(.system(size: 12.5))
                .foregroundStyle(hoveringReveal ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    hoveringReveal ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hoveringReveal = $0 }
        .animation(.easeOut(duration: 0.12), value: hoveringReveal)
        .help(revealKey ? "隐藏密钥" : "显示密钥")
    }

    private var keyActionRow: some View {
        HStack(spacing: 8) {
            keyStatusView

            Spacer(minLength: 8)

            if showKeyEditor {
                if !savedKey.isEmpty {
                    Button("取消", action: cancelEditing)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif
                }

                if trimmedInput.isEmpty, !savedKey.isEmpty {
                    Button("移除密钥", role: .destructive, action: saveKey)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif
                } else {
                    Button("保存", action: saveKey)
                        .buttonStyle(.borderedProminent)
                        .disabled(!hasUnsavedChanges || trimmedInput.isEmpty)
                        .controlSize(.small)
                        #if os(iOS)
                        .font(.footnote)
                        #endif
                }
            } else {
                Button("测试连接", action: runConnectionTest)
                    .buttonStyle(.bordered)
                    .disabled(connectionState == .testing)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif

                Button("修改", action: beginEditing)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #if os(iOS)
                    .font(.footnote)
                    #endif
            }
        }
    }

    @ViewBuilder
    private var keyStatusView: some View {
        switch connectionState {
        case .testing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("测试中…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        case .success:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
                Text("连接正常")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        case .failure:
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                Text("连接失败")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        case .idle:
            if justSaved {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("已保存")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            } else if showKeyEditor {
                Text(savedKey.isEmpty ? "未配置密钥" : "编辑中")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("已同步至钥匙串")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var keyFooterText: some View {
        let markdown = "前往 [\(provider.name) 开放平台](\(provider.apiKeyURL.absoluteString)) 获取密钥。"
        if let attributed = try? AttributedString(markdown: markdown) {
            Text(attributed)
        }
    }

    private var modelsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("可用模型")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                let refreshDisabled = effectiveKey == nil || catalog.isRefreshing
                Button {
                    Task {
                        await catalog.refresh(provider: provider, apiKey: effectiveKey)
                    }
                } label: {
                    HStack(spacing: 4) {
                        if catalog.isRefreshing {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        Text("刷新")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(refreshDisabled ? Color.primary.opacity(0.3) : (hoveringRefresh ? .primary : .secondary))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        !refreshDisabled && hoveringRefresh ? Color.primary.opacity(0.07) : .clear,
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(refreshDisabled)
                .onHover { hoveringRefresh = $0 }
                .animation(.easeOut(duration: 0.12), value: hoveringRefresh)
                .padding(.trailing, -6)
                .help("刷新可用模型")
            }

            if availableModels.isEmpty {
                if catalog.isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在获取…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } else {
                    Text("暂无可用模型")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(availableModels.enumerated()), id: \.element.id) { index, model in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 1)
                        }

                        HStack(spacing: 8) {
                            Text(model.name)
                                .font(.system(size: 13))
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            HStack(spacing: 5) {
                                if model.supportsReasoningSelection {
                                    HStack(spacing: 3) {
                                        Image(systemName: "brain")
                                            .font(.system(size: 10))
                                        Text("思考")
                                            .font(.system(size: 10.5, weight: .medium))
                                    }
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.055), in: Capsule())
                                }

                                if let window = model.contextWindowDisplay {
                                    Text(window)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.055), in: Capsule())
                                }
                            }
                        }
                        .frame(minHeight: 28)
                    }
                }
            }

            if let error = catalog.lastError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
    }

    private var trimmedInput: String {
        apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func maskedKey(_ key: String) -> String {
        guard key.count > 10 else {
            return String(repeating: "•", count: max(key.count, 8))
        }
        let prefix = key.prefix(3)
        let suffix = key.suffix(4)
        return "\(prefix)••••••\(suffix)"
    }

    private func loadKey() {
        let key = AIKeychain.apiKey(for: provider.id) ?? ""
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
        checkClipboard()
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
        saveKey(refreshModels: true)
    }

    private func saveKey(refreshModels: Bool) {
        let trimmed = trimmedInput
        AIKeychain.save(apiKey: trimmed, for: provider.id)
        savedKey = trimmed
        apiKeyInput = trimmed
        clipboardKey = nil
        isEditingKey = trimmed.isEmpty
        revealKey = false
        keyFieldFocused = false
        connectionState = .idle
        justSaved = !trimmed.isEmpty
        Task {
            if refreshModels, !trimmed.isEmpty {
                await catalog.refresh(provider: provider, apiKey: trimmed)
            }
            guard !trimmed.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2))
            justSaved = false
        }
    }

    private func runConnectionTest() {
        guard let key = effectiveKey else { return }
        testTask?.cancel()
        connectionState = .testing
        let targetProvider = provider
        testTask = Task {
            do {
                if catalog.models(for: targetProvider).isEmpty {
                    await catalog.refresh(provider: targetProvider, apiKey: key)
                }
                guard let targetModel = catalog.currentModel(for: targetProvider, selectedID: settings.aiModelID)?.id else {
                    throw AIClientError.invalidResponse
                }
                _ = try await ResponsesAPIClient.shared.testConnection(
                    provider: targetProvider,
                    apiKey: key,
                    model: targetModel
                )
                guard !Task.isCancelled else { return }
                connectionState = .success
            } catch is CancellationError {
                connectionState = .idle
            } catch {
                guard !Task.isCancelled else { return }
                connectionState = .failure(error.localizedDescription)
            }
        }
    }

    private func checkClipboard() {
        let raw: String?
        #if os(macOS)
        raw = NSPasteboard.general.string(forType: .string)
        #else
        raw = UIPasteboard.general.string
        #endif
        guard let candidate = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              candidate.hasPrefix("sk-"),
              candidate.count >= 20,
              !candidate.contains(where: \.isWhitespace) else {
            clipboardKey = nil
            return
        }
        clipboardKey = candidate
    }
}
