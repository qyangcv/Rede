import AppKit
import SwiftUI

struct PDFSettingsPane: View {
    @Bindable private var settings = Settings.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.pdfConversionEnabled) {
                    Text("PDF 功能")
                    Text("开启后可以导入 PDF，通过 MinerU API 解析")
                }
            }

            if settings.pdfConversionEnabled {
                MinerUAPISection()
            }
        }
        .formStyle(.grouped)
    }
}

private struct MinerUAPISection: View {
    @State private var editor = AIKeyEditor()
    @State private var keychainError: String?
    @FocusState private var tokenFocused: Bool

    var body: some View {
        Section {
            tokenRow
            actions
            if let keychainError {
                errorBanner(keychainError)
            } else if case .failure(let message) = editor.connectionState {
                errorBanner(message)
            }
        } header: {
            Text("MinerU API")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("MinerU 由 [上海人工智能实验室](https://www.shlab.org.cn) 开源并免费提供 API 服务。")
                Text("前往 [mineru.net](https://mineru.net/apiManage/token) 获取 API Token。")
                Text("免费额度与限流规则详见 [API 限流说明](https://mineru.net/apiManage/limit)（每个账号每天享有 1000 页的高速解析额度，超过 1000 页的部分可能会被降速）。")
            }
        }
    }

    private var tokenRow: some View {
        LabeledContent("API Token") {
            HStack(spacing: 8) {
                if editor.showKeyEditor {
                    Group {
                        if editor.revealKey {
                            TextField("API Token", text: $editor.apiKeyInput, prompt: Text("输入 MinerU API Token"))
                        } else {
                            SecureField("API Token", text: $editor.apiKeyInput, prompt: Text("输入 MinerU API Token"))
                        }
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .focusEffectDisabled()
                    .focused($tokenFocused)
                    .frame(maxWidth: 240)
                    .onSubmit(save)
                } else {
                    Text(editor.revealKey ? editor.savedKey : editor.maskedKey)
                        .font(AISettingsTypography.itemMono)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if !editor.apiKeyInput.isEmpty {
                    Button {
                        editor.revealKey.toggle()
                    } label: {
                        Image(systemName: editor.revealKey ? "eye.slash" : "eye")
                            .frame(width: 24, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(editor.revealKey ? "隐藏 Token" : "显示 Token")
                }
                if editor.showKeyEditor {
                    Button("粘贴") {
                        guard let text = NSPasteboard.general.string(forType: .string) else { return }
                        editor.apiKeyInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .aiActionStyle()
                }
            }
        }
        .onAppear {
            editor.load(KeychainStore.mineruToken.string() ?? "")
        }
        .onDisappear {
            editor = AIKeyEditor()
            keychainError = nil
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            status
                .font(AISettingsTypography.meta)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if editor.showKeyEditor {
                if !editor.savedKey.isEmpty {
                    Button("移除", role: .destructive, action: remove).aiActionStyle()
                }
                if !editor.savedKey.isEmpty || !editor.apiKeyInput.isEmpty {
                    Button("取消") {
                        editor.cancelEditing()
                        keychainError = nil
                        tokenFocused = false
                    }
                    .aiActionStyle()
                }
                Button("保存", action: save)
                    .aiActionStyle(prominent: true)
                    .disabled(!editor.canSave)
            } else {
                Button("测试连接") {
                    editor.connectionState = .testing
                }
                .aiActionStyle()
                .disabled(editor.connectionState == .testing)
                Button("修改") {
                    editor.justSaved = false
                    editor.revealKey = false
                    editor.beginEditing()
                    tokenFocused = true
                }
                .aiActionStyle()
            }
        }
        .controlSize(.small)
        .task(id: editor.justSaved) {
            guard editor.justSaved else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { editor.justSaved = false }
        }
        .task(id: editor.connectionState) {
            guard editor.connectionState == .testing else { return }
            do {
                try await MinerUClient().validateToken(editor.savedKey)
                if !Task.isCancelled { editor.connectionState = .success }
            } catch {
                if !Task.isCancelled { editor.connectionState = .failure(error.localizedDescription) }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch editor.connectionState {
        case .idle:
            if editor.justSaved {
                Label("已保存", systemImage: "checkmark.circle.fill")
            } else if editor.savedKey.isEmpty {
                EmptyView()
            } else if editor.showKeyEditor {
                Text("编辑中")
            } else {
                Label("已存入钥匙串", systemImage: "checkmark.shield")
            }
        case .testing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("测试中…")
            }
        case .success:
            Label("连接正常", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure:
            Label("连接失败", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .font(AISettingsTypography.meta)
    }

    private func save() {
        guard editor.canSave else { return }
        let token = editor.trimmedInput
        guard KeychainStore.mineruToken.save(token) else {
            keychainError = "无法将 Token 保存到钥匙串"
            return
        }
        keychainError = nil
        editor.load(token)
        editor.justSaved = true
        tokenFocused = false
    }

    private func remove() {
        guard KeychainStore.mineruToken.delete() else {
            keychainError = "无法从钥匙串移除 Token"
            return
        }
        keychainError = nil
        editor.load("")
        tokenFocused = false
    }
}
