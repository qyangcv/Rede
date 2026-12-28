import AppKit
import SwiftUI

struct AIChatComposer: View {
    let ai: AISession
    let typography: AIChatTypography
    let messageFontSize: CGFloat
    let focusEvents: AIComposerFocusEvents
    let onOpenSettings: (() -> Void)?
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    let onSubmit: (String) -> Void

    @Bindable private var settings = Settings.shared
    @State private var inputHeight: CGFloat = 36
    @State private var isInputFocused = false
    @State private var focusTrigger = 0

    private var catalog: AIModelCatalog { .shared }

    var body: some View {
        @Bindable var draft = ai.draft
        AIComposerFrame(
            ai: ai,
            typography: typography,
            cornerRadius: 14,
            bottomPadding: 12,
            controlsPadding: EdgeInsets(top: 0, leading: 8, bottom: 8, trailing: 9),
            sendButtonSize: 26,
            onOpenSettings: onOpenSettings,
            onJumpToQuote: onJumpToQuote,
            onSubmit: submit,
            input: {
                AIComposerTextView(
                    text: $draft.inputText,
                    height: $inputHeight,
                    isFocused: $isInputFocused,
                    placeholder: "聊聊这本书…",
                    fontSize: messageFontSize,
                    minHeight: 36,
                    maxHeight: 132,
                    focusTrigger: focusTrigger,
                    onSubmit: submit
                )
                .id(ObjectIdentifier(draft))
                .frame(height: inputHeight)
                .padding(.horizontal, 10)
                .padding(.top, 11)
                .padding(.bottom, 8)
            },
            modelControl: { groups, selection in
                let title = catalog.triggerTitle(for: selection, in: groups)
                AIMenuTrigger(title: title, chevron: "chevron.up.chevron.down") {
                    modelMenuContent(groups: groups, selection: selection)
                }
                .help(title)
            },
            effortControl: { model, effort in
                AIMenuTrigger(
                    title: effort.label,
                    systemImage: "brain",
                    chevron: "chevron.up.chevron.down"
                ) {
                    Picker("思考强度", selection: effortSelection(active: effort)) {
                        ForEach(model.reasoningEfforts) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        )
        .onAppear {
            if ai.messages.isEmpty || ai.draft.quote != nil {
                focusTrigger += 1
            }
        }
        .onChange(of: ai.quoteRequest) {
            focusTrigger += 1
        }
        .onChange(of: ObjectIdentifier(ai.draft)) {
            if ai.currentConversation == nil {
                focusTrigger += 1
            } else {
                dismissInputFocus()
            }
        }
        .onChange(of: focusEvents.tapDismiss) {
            dismissInputFocus()
        }
    }

    private func effortSelection(active: AIReasoningEffort) -> Binding<AIReasoningEffort> {
        Binding(
            get: { active },
            set: { settings.aiReasoningEffort = $0 }
        )
    }

    @ViewBuilder
    private func modelMenuContent(groups: [AIModelGroup], selection: AIModelCatalog.Selection?) -> some View {
        let showGroupHeaders = groups.count > 1
        ForEach(groups) { group in
            if showGroupHeaders {
                Section(group.provider.name) {
                    modelMenuItems(for: group, selection: selection)
                }
            } else {
                modelMenuItems(for: group, selection: selection)
            }
        }
    }

    @ViewBuilder
    private func modelMenuItems(for group: AIModelGroup, selection: AIModelCatalog.Selection?) -> some View {
        ForEach(group.models) { model in
            let isSelected = selection?.provider.id == group.provider.id
                && selection?.model.id == model.id
            Toggle(isOn: Binding(
                get: { isSelected },
                set: { _ in catalog.select(providerID: group.provider.id, modelID: model.id) }
            )) {
                Text(model.name)
                if let subtitle = modelMenuSubtitle(for: model) {
                    Text(subtitle)
                }
            }
        }
    }

    private func modelMenuSubtitle(for model: AIModelOption) -> String? {
        var parts: [String] = []
        if let window = model.contextWindowDisplay {
            parts.append(window)
        }
        if model.supportsReasoningSelection {
            parts.append("思考")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func dismissInputFocus() {
        if isInputFocused {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private func submit() {
        let trimmed = ai.draft.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ai.draft.isStreaming else { return }
        onSubmit(trimmed)
    }
}
