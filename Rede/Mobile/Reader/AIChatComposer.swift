import SwiftUI

struct AIChatComposer: View {
    let ai: AISession
    let typography: AIChatTypography
    let messageFontSize: CGFloat
    let focusEvents: AIComposerFocusEvents
    let onOpenSettings: (() -> Void)?
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    let onSubmit: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showModelPicker = false
    @State private var modelSearch = ""
    @FocusState private var inputFocused: Bool

    private var catalog: AIModelCatalog { .shared }
    private let sendButtonSize: CGFloat = 32

    var body: some View {
        @Bindable var draft = ai.draft
        AIComposerFrame(
            ai: ai,
            typography: typography,
            cornerRadius: 16,
            bottomPadding: 2,
            controlsPadding: EdgeInsets(top: 0, leading: 3, bottom: 10, trailing: 12),
            sendButtonSize: sendButtonSize,
            onOpenSettings: onOpenSettings,
            onJumpToQuote: onJumpToQuote,
            onSubmit: submit,
            input: {
                TextField("聊聊这本书…", text: $draft.inputText, axis: .vertical)
                    .id(ObjectIdentifier(draft))
                    .textFieldStyle(.plain)
                    .font(.system(size: messageFontSize))
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                    .contentShape(.rect)
                    .onTapGesture {
                        inputFocused = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
            },
            modelControl: { groups, selection in
                let title = catalog.triggerTitle(for: selection, in: groups)
                Button {
                    dismissInputFocus()
                    showModelPicker = true
                } label: {
                    composerLabel {
                        Text(title)
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showModelPicker) {
                    modelPickerSheet
                }
                .onChange(of: showModelPicker) { _, presented in
                    if !presented {
                        modelSearch = ""
                    }
                }
            },
            effortControl: { _, effort in
                DropdownButton(item: AIDropdown.effort, alignment: .center, size: .compact) { _ in
                    composerLabel {
                        if !dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: "brain")
                                .mobileIcon(.inlineBadge)
                        }
                        Text(effort.label)
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .tint(.primary)
                .accessibilityLabel("思考强度，\(effort.label)")
            }
        )
        .onChange(of: ObjectIdentifier(ai.draft)) {
            if ai.currentConversation == nil {
                inputFocused = true
            } else {
                dismissInputFocus()
            }
        }
        .onChange(of: focusEvents.tapDismiss) {
            dismissInputFocus()
        }
        .onChange(of: focusEvents.quoteJump) {
            dismissInputFocus()
        }
    }

    private func composerLabel(@ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 4) {
            content()
            Image(systemName: "chevron.up.chevron.down")
                .mobileIcon(.dropdownChevron)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .frame(minHeight: sendButtonSize)
        .contentShape(.rect)
    }

    private func filteredModelGroups(_ modelGroups: [AIModelGroup]) -> [AIModelGroup] {
        let query = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return modelGroups }
        return modelGroups.compactMap { group in
            let matchesProvider = group.provider.name.localizedCaseInsensitiveContains(query)
            let models = matchesProvider ? group.models : group.models.filter {
                $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
            }
            guard !models.isEmpty else { return nil }
            return AIModelGroup(provider: group.provider, endpoint: group.endpoint, models: models)
        }
    }

    private func modelRowID(providerID: String, modelID: String) -> String {
        "\(providerID)::\(modelID)"
    }

    private var modelPickerSheet: some View {
        let modelGroups = catalog.configuredModelGroups()
        let selection = catalog.activeSelection(in: modelGroups)
        let groups = filteredModelGroups(modelGroups)
        let totalVisibleModels = modelGroups.reduce(0) { $0 + $1.models.count }
        let showGroupHeaders = modelGroups.count > 1
        return NavigationStack {
            Group {
                if groups.isEmpty {
                    ContentUnavailableView.search(text: modelSearch)
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(groups) { group in
                                Section {
                                    ForEach(group.models) { model in
                                        let isSelected = selection?.provider.id == group.provider.id
                                            && selection?.model.id == model.id
                                        Button {
                                            catalog.select(providerID: group.provider.id, modelID: model.id)
                                            showModelPicker = false
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: "checkmark")
                                                    .mobileIcon(.panelAction, weight: .semibold)
                                                    .foregroundStyle(Color.accentColor)
                                                    .frame(width: 16)
                                                    .opacity(isSelected ? 1 : 0)

                                                Text(model.name)
                                                    .font(.body)
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)

                                                Spacer(minLength: 8)

                                                if model.supportsReasoningSelection {
                                                    Image(systemName: "brain")
                                                        .mobileIcon(.inlineBadge)
                                                        .foregroundStyle(.secondary)
                                                }

                                                if let window = model.contextWindowDisplay {
                                                    Text(window)
                                                        .font(.caption)
                                                        .monospacedDigit()
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .contentShape(.rect)
                                        }
                                        .buttonStyle(.plain)
                                        .id(modelRowID(providerID: group.provider.id, modelID: model.id))
                                    }
                                } header: {
                                    if showGroupHeaders {
                                        Text(group.provider.name)
                                    }
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                        .onAppear {
                            guard let selection else { return }
                            proxy.scrollTo(
                                modelRowID(providerID: selection.provider.id, modelID: selection.model.id),
                                anchor: .center
                            )
                        }
                    }
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarButton(title: "完成", confirmationColor: .primary) { showModelPicker = false }
            }
            .modifier(AIModelSearchModifier(text: $modelSearch, enabled: totalVisibleModels > 10 || !modelSearch.isEmpty))
        }
    }

    private func dismissInputFocus() {
        if inputFocused {
            inputFocused = false
        }
    }

    private func submit() {
        let trimmed = ai.draft.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ai.draft.isStreaming else { return }
        inputFocused = false
        onSubmit(trimmed)
    }
}

private struct AIModelSearchModifier: ViewModifier {
    @Binding var text: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(
                text: $text,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索模型…"
            )
        } else {
            content
        }
    }
}
