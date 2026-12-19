import SwiftUI
#if os(macOS)
import AppKit
#endif

enum AIIcon {
    static let systemImage = "sparkle"
}

struct AIChatView: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    let onOpenSettings: (() -> Void)?

    @Environment(ReaderSession.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @State private var scroll = AIChatScroll()
    #if os(macOS)
    @State private var inputHeight: CGFloat = 36
    @State private var isInputFocused = false
    @State private var focusTrigger = 0
    #else
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showModelPicker = false
    @State private var modelSearch = ""
    @FocusState private var inputFocused: Bool
    #endif

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    private var hasConfiguredProvider: Bool {
        catalog.hasAnyActiveProvider()
    }

    private func triggerTitle(for selection: AIModelCatalog.Selection?, in modelGroups: [AIModelGroup]) -> String {
        guard let selection else { return "选择模型" }
        let duplicateCount = modelGroups.filter { group in
            group.models.contains { $0.id == selection.model.id }
        }.count
        if duplicateCount > 1 {
            return "\(selection.model.name) · \(selection.provider.name)"
        }
        return selection.model.name
    }

    private var canSubmit: Bool {
        !ai.draft.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func effortSelection(active: AIReasoningEffort) -> Binding<AIReasoningEffort> {
        Binding(
            get: { active },
            set: { settings.aiReasoningEffort = $0 }
        )
    }

    private var messageFontSize: CGFloat {
        settings.aiFontSize.resolvedSize(fontScale: settings.readerStyle.fontScale)
    }

    private var typography: AIChatTypography {
        AIChatTypography(body: messageFontSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            messageList
            composerArea
        }
        #if os(macOS)
        .onAppear {
            if ai.messages.isEmpty || ai.draft.quote != nil {
                focusTrigger += 1
            }
        }
        .onChange(of: ai.quoteRequest) {
            focusTrigger += 1
        }
        #endif
        .onChange(of: ObjectIdentifier(ai.draft)) {
            if ai.currentConversation == nil {
                #if os(macOS)
                focusTrigger += 1
                #else
                inputFocused = true
                #endif
            } else {
                dismissInputFocus()
            }
        }
    }

    private var chatEntries: [AIChatEntry] {
        var entries = ai.messages.map(AIChatEntry.persisted)
        if ai.draft.isStreaming {
            entries.append(.streaming(ai.draft))
        }
        return entries
    }

    private var messageList: some View {
        Group {
            if ai.messages.isEmpty && !ai.draft.isStreaming {
                Image(systemName: AIIcon.systemImage)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(chatEntries) { entry in
                                AIMessageRow(
                                    entry: entry,
                                    typography: typography,
                                    resolveChapterTitle: session.chapterTitle(chapter:offset:),
                                    onJumpToQuote: jumpToQuote
                                )
                                .id(entry.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("chat-bottom")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .contentShape(.rect)
                    .scrollDismissesKeyboard(.interactively)
                    .modifier(AIChatScrollTracking(scroll: $scroll, threshold: 28))
                    .onChange(of: ai.currentConversation?.id) {
                        scroll.isPinnedToBottom = true
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                    .onChange(of: ai.messages.count) {
                        if scroll.shouldFollow {
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: ai.draft.content.count) {
                        if ai.draft.isStreaming, scroll.shouldFollow {
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: ai.draft.reasoning.count) {
                        if ai.draft.isStreaming, scroll.shouldFollow {
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                dismissInputFocus()
            }
        )
    }

    private var composerArea: some View {
        @Bindable var draft = ai.draft
        return VStack(spacing: 8) {
            if let error = draft.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    if !hasConfiguredProvider, let onOpenSettings {
                        Button("打开设置", action: onOpenSettings)
                            .font(.system(size: typography.secondary, weight: .medium))
                    }
                    Button {
                        draft.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: typography.captionIcon, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(spacing: 0) {
                if let quote = draft.quote {
                    AIQuoteCard(quote: quote, typography: typography, onTap: { jumpToQuote(quote) }, onClear: { draft.quote = nil })
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                }

                #if os(macOS)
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
                #else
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
                #endif

                HStack(alignment: .center, spacing: 6) {
                    let modelGroups = catalog.configuredModelGroups()
                    let selection = catalog.activeSelection(in: modelGroups)
                    let currentModel = selection?.model
                    let activeEffort = currentModel?.resolvedEffort(settings.aiReasoningEffort)
                    let modelTriggerTitle = triggerTitle(for: selection, in: modelGroups)
                    #if os(macOS)
                    if !modelGroups.isEmpty {
                        AIMenuTrigger(
                            title: modelTriggerTitle,
                            chevron: "chevron.up.chevron.down"
                        ) {
                            modelMenuContent(groups: modelGroups, selection: selection)
                        }
                        .help(modelTriggerTitle)
                    }

                    if let currentModel, currentModel.supportsReasoningSelection, let effort = activeEffort {
                        AIMenuTrigger(
                            title: effort.label,
                            systemImage: "brain",
                            chevron: "chevron.up.chevron.down"
                        ) {
                            Picker("思考强度", selection: effortSelection(active: effort)) {
                                ForEach(currentModel.reasoningEfforts) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    }
                    #else
                    if !modelGroups.isEmpty {
                        Button {
                            dismissInputFocus()
                            showModelPicker = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(modelTriggerTitle)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .frame(minHeight: sendButtonSize)
                            .contentShape(.rect)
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
                    }

                    if let currentModel, currentModel.supportsReasoningSelection, let effort = activeEffort {
                        DropdownButton(item: AIDropdown.effort, alignment: .center, size: .compact) { _ in
                            HStack(spacing: 4) {
                                if !dynamicTypeSize.isAccessibilitySize {
                                    Image(systemName: "brain")
                                        .font(.footnote.weight(.medium))
                                }
                                Text(effort.label)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .frame(minHeight: sendButtonSize)
                            .contentShape(.rect)
                        }
                        .tint(.primary)
                        .accessibilityLabel("思考强度，\(effort.label)")
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    }
                    #endif

                    Spacer(minLength: 4)

                    sendButton
                        .fixedSize()
                        .layoutPriority(2)
                }
                #if os(macOS)
                .padding(.leading, 8)
                .padding(.trailing, 9)
                .padding(.bottom, 8)
                #else
                .padding(.leading, 3)
                .padding(.trailing, 12)
                .padding(.bottom, 10)
                #endif
            }
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05),
                in: RoundedRectangle(cornerRadius: composerCornerRadius)
            )
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        #if os(macOS)
        .padding(.bottom, 12)
        #else
        .padding(.bottom, 2)
        #endif
    }

    private var composerCornerRadius: CGFloat {
        #if os(macOS)
        14
        #else
        16
        #endif
    }

    private var sendButtonSize: CGFloat {
        #if os(macOS)
        26
        #else
        32
        #endif
    }

    private var sendButton: some View {
        Group {
            if ai.draft.isStreaming {
                Button {
                    ai.stopGenerating()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: sendButtonSize * 0.36, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: sendButtonSize, height: sendButtonSize)
                        .background(Color.primary.opacity(0.12), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("停止生成")
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: sendButtonSize * 0.46, weight: .semibold))
                        .foregroundStyle(canSubmit ? Color.white : Color.primary.opacity(0.3))
                        .frame(width: sendButtonSize, height: sendButtonSize)
                        .background(
                            canSubmit ? Color.accentColor : Color.primary.opacity(0.08),
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .help("发送（↩）")
                .animation(.easeOut(duration: 0.12), value: canSubmit)
            }
        }
    }

    #if os(macOS)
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
    #else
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
                                                    .font(.subheadline.weight(.semibold))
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
                                                        .font(.caption)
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
            .modifier(AIModelSearchModifier(text: $modelSearch, enabled: totalVisibleModels > 10))
        }
    }
    #endif

    private func jumpToQuote(_ quote: AIQuoteAnchor) {
        #if os(iOS)
        dismissInputFocus()
        #endif
        onJumpToQuote(quote)
    }

    private func dismissInputFocus() {
        #if os(macOS)
        if isInputFocused {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        #else
        if inputFocused {
            inputFocused = false
        }
        #endif
    }

    private func submit() {
        let trimmed = ai.draft.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ai.draft.isStreaming else { return }
        scroll.isPinnedToBottom = true
        #if os(iOS)
        inputFocused = false
        #endif
        onSend(trimmed)
    }
}

#if os(iOS)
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
#endif
