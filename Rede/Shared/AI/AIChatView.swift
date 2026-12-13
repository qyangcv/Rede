import CoreText
import SwiftUI
import Textual
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum AIIcon {
    static let systemImage = "sparkle"
}

enum AIFont {
    static let bodyWeight: CGFloat = 375
    static let boldWeight: CGFloat = 600

    static func ctFont(size: CGFloat, weight: CGFloat = bodyWeight) -> CTFont {
        #if os(macOS)
        let base = NSFont.systemFont(ofSize: size) as CTFont
        #else
        let base = UIFont.systemFont(ofSize: size) as CTFont
        #endif
        let wghtTag = 0x77676874 as CFNumber
        let zhBase = CTFontCreateForString(base, "中" as CFString, CFRange(location: 0, length: 1))
        let zhDesc = CTFontDescriptorCreateCopyWithVariation(
            CTFontCopyFontDescriptor(zhBase),
            wghtTag,
            weight
        )
        let baseDesc = CTFontDescriptorCreateCopyWithVariation(
            CTFontCopyFontDescriptor(base),
            wghtTag,
            weight
        )
        let cascadeDesc = CTFontDescriptorCreateCopyWithAttributes(
            baseDesc,
            [kCTFontCascadeListAttribute: [zhDesc]] as CFDictionary
        )
        return CTFontCreateWithFontDescriptor(cascadeDesc, size, nil)
    }

    static func swiftUI(size: CGFloat, weight: CGFloat = bodyWeight) -> Font {
        Font(ctFont(size: size, weight: weight))
    }

    #if os(macOS)
    static func nsFont(size: CGFloat, weight: CGFloat = bodyWeight) -> NSFont {
        ctFont(size: size, weight: weight) as NSFont
    }
    #endif
}

struct AIChatView: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    let onOpenSettings: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @State private var inputText = ""
    @State private var showModelPicker = false
    @State private var modelSearch = ""
    @State private var isPinnedToBottom = true
    @State private var isUserScrolling = false
    @State private var lastScrollMetrics = ScrollMetrics(offsetY: 0, maxOffsetY: 0)
    #if os(macOS)
    @State private var showEffortPicker = false
    @State private var inputHeight: CGFloat = 36
    @State private var isInputFocused = false
    @State private var focusTrigger = 0
    #else
    @FocusState private var inputFocused: Bool
    #endif

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    private var modelGroups: [AIModelGroup] {
        catalog.configuredModelGroups()
    }

    private var totalVisibleModels: Int {
        modelGroups.reduce(0) { $0 + $1.models.count }
    }

    private var activeSelection: (provider: any AIProvider, endpoint: AIProviderEndpoint, model: AIModelOption)? {
        catalog.activeSelection()
    }

    private var currentModel: AIModelOption? {
        activeSelection?.model
    }

    private var activeEffort: AIReasoningEffort? {
        currentModel?.resolvedEffort(settings.aiReasoningEffort)
    }

    private var hasConfiguredProvider: Bool {
        catalog.hasAnyActiveProvider()
    }

    private var modelTriggerTitle: String {
        guard let selection = activeSelection else { return "选择模型" }
        let duplicateCount = modelGroups.filter { group in
            group.models.contains { $0.id == selection.model.id }
        }.count
        if duplicateCount > 1 {
            return "\(selection.model.name) · \(selection.provider.name)"
        }
        return selection.model.name
    }

    private var canSubmit: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    #if os(iOS)
    private func effortSelection(active: AIReasoningEffort) -> Binding<AIReasoningEffort> {
        Binding(
            get: { active },
            set: { settings.aiReasoningEffort = $0 }
        )
    }
    #endif

    private var messageFontSize: CGFloat {
        settings.aiFontSize.resolvedSize(fontScale: settings.readerStyle.fontScale)
    }

    var body: some View {
        VStack(spacing: 0) {
            messageList
            composerArea
        }
        #if os(macOS)
        .onAppear {
            if ai.messages.isEmpty || ai.pendingQuote != nil {
                focusTrigger += 1
            }
        }
        .onChange(of: ai.pendingQuote != nil) { _, hasQuote in
            if hasQuote {
                focusTrigger += 1
            }
        }
        .onChange(of: ai.currentConversation?.id) {
            if !ai.messages.isEmpty {
                dismissInputFocus()
            }
        }
        #else
        .onAppear {
            if hasConfiguredProvider, ai.messages.isEmpty || ai.pendingQuote != nil {
                inputFocused = true
            }
        }
        .onChange(of: ai.pendingQuote != nil) { _, hasQuote in
            if hasQuote {
                inputFocused = true
            }
        }
        .onChange(of: ai.currentConversation?.id) {
            if !ai.messages.isEmpty {
                dismissInputFocus()
            }
        }
        #endif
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
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(chatEntries) { entry in
                                AIMessageRow(entry: entry, fontSize: messageFontSize, onJumpToQuote: onJumpToQuote)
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
                    .onScrollPhaseChange { _, phase in
                        isUserScrolling = phase == .interacting || phase == .decelerating
                    }
                    .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                        let maxOffset = max(0, geometry.contentSize.height - geometry.containerSize.height)
                        return ScrollMetrics(
                            offsetY: geometry.contentOffset.y + geometry.contentInsets.top,
                            maxOffsetY: maxOffset
                        )
                    } action: { _, metrics in
                        if metrics.distanceFromBottom <= 28 {
                            isPinnedToBottom = true
                        } else if isUserScrolling || metrics.offsetY < lastScrollMetrics.offsetY - 1 {
                            isPinnedToBottom = false
                        }
                        lastScrollMetrics = metrics
                    }
                    .onChange(of: ai.currentConversation?.id) {
                        isPinnedToBottom = true
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                    .onChange(of: ai.messages.count) {
                        if isPinnedToBottom, !isUserScrolling {
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: ai.draft.content.count) {
                        if ai.draft.isStreaming, isPinnedToBottom, !isUserScrolling {
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: ai.draft.reasoning.count) {
                        if ai.draft.isStreaming, isPinnedToBottom, !isUserScrolling {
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

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: AIIcon.systemImage)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text("聊聊这本书")
                .font(.system(size: messageFontSize, weight: .medium))
                .foregroundStyle(.secondary)
            if !hasConfiguredProvider, let onOpenSettings {
                Button("配置提供商", action: onOpenSettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
        }
        .offset(y: -24)
        .padding(.horizontal, 24)
    }

    private var composerArea: some View {
        VStack(spacing: 8) {
            if let error = ai.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    if !hasConfiguredProvider, let onOpenSettings {
                        Button("去设置", action: onOpenSettings)
                            .font(.system(size: 12, weight: .medium))
                    }
                    Button {
                        ai.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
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
                if let quote = ai.pendingQuote {
                    AIQuoteCard(quote: quote, onTap: { onJumpToQuote(quote) }, onClear: ai.clearPendingQuote)
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                }

                #if os(macOS)
                AIComposerTextView(
                    text: $inputText,
                    height: $inputHeight,
                    isFocused: $isInputFocused,
                    placeholder: "问这本书…",
                    fontSize: messageFontSize,
                    minHeight: 36,
                    maxHeight: 132,
                    focusTrigger: focusTrigger,
                    onSubmit: submit
                )
                .frame(height: inputHeight)
                .padding(.horizontal, 12)
                .padding(.top, 11)
                .padding(.bottom, 8)
                #else
                TextField("问这本书…", text: $inputText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(AIFont.swiftUI(size: messageFontSize))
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
                    #if os(macOS)
                    if !modelGroups.isEmpty {
                        AIPopoverTrigger(
                            title: modelTriggerTitle,
                            isPresented: showModelPicker,
                            openDirection: .top
                        ) {
                            showEffortPicker = false
                            showModelPicker.toggle()
                        }
                        .popover(isPresented: $showModelPicker, arrowEdge: .bottom) {
                            modelPopover
                        }
                        .onChange(of: showModelPicker) { _, presented in
                            if !presented {
                                modelSearch = ""
                            }
                        }
                    }

                    if let currentModel, currentModel.supportsReasoningSelection, let effort = activeEffort {
                        AIPopoverTrigger(
                            title: effort.label,
                            systemImage: "brain",
                            isPresented: showEffortPicker,
                            openDirection: .top
                        ) {
                            showModelPicker = false
                            showEffortPicker.toggle()
                        }
                        .popover(isPresented: $showEffortPicker, arrowEdge: .bottom) {
                            effortPopover(for: currentModel, active: effort)
                        }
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
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 11)
                            .frame(height: sendButtonSize)
                            .background(Color.primary.opacity(0.06), in: Capsule())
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
                        Menu {
                            Picker("思考强度", selection: effortSelection(active: effort)) {
                                ForEach(currentModel.reasoningEfforts) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsVisibility(.visible)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "brain")
                                    .font(.footnote.weight(.medium))
                                Text(effort.label)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 11)
                            .frame(height: sendButtonSize)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .tint(.primary)
                    }
                    #endif

                    Spacer(minLength: 8)

                    sendButton
                }
                #if os(macOS)
                .padding(.leading, 8)
                .padding(.trailing, 9)
                .padding(.bottom, 8)
                #else
                .padding(.leading, 12)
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
                    ai.cancel()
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

    private var filteredModelGroups: [AIModelGroup] {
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

    #if os(macOS)
    private var modelPopover: some View {
        let groups = filteredModelGroups
        let showGroupHeaders = modelGroups.count > 1
        return VStack(alignment: .leading, spacing: 6) {
            if totalVisibleModels > 10 {
                TextField("搜索模型…", text: $modelSearch)
                    .focusEffectDisabled()
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .padding(.horizontal, 2)
            }

            if groups.isEmpty {
                Text("未找到匹配的模型")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            if showGroupHeaders {
                                if index > 0 {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.07))
                                        .frame(height: 1)
                                        .padding(.vertical, 4)
                                        .padding(.horizontal, 6)
                                }
                                Text(group.provider.name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.top, index == 0 ? 2 : 0)
                                    .padding(.bottom, 2)
                            }

                            ForEach(group.models) { model in
                                let isSelected = activeSelection?.provider.id == group.provider.id
                                    && activeSelection?.model.id == model.id
                                AIPopoverOptionRow(
                                    title: model.name,
                                    subtitle: model.contextWindowDisplay,
                                    showReasoningIcon: model.supportsReasoningSelection,
                                    selected: isSelected,
                                    onSelect: {
                                        catalog.select(providerID: group.provider.id, modelID: model.id)
                                        showModelPicker = false
                                    }
                                )
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(6)
        .frame(minWidth: 230, maxWidth: 280)
    }

    private func effortPopover(for model: AIModelOption, active: AIReasoningEffort) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("思考强度")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 2)

            ForEach(model.reasoningEfforts) { option in
                AIPopoverOptionRow(
                    title: option.label,
                    selected: active == option,
                    onSelect: {
                        settings.aiReasoningEffort = option
                        showEffortPicker = false
                    }
                )
            }
        }
        .padding(6)
        .frame(minWidth: 128)
    }
    #else
    private var modelPickerSheet: some View {
        let groups = filteredModelGroups
        let showGroupHeaders = modelGroups.count > 1
        return NavigationStack {
            Group {
                if groups.isEmpty {
                    ContentUnavailableView.search(text: modelSearch)
                } else {
                    List {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.models) { model in
                                    let isSelected = activeSelection?.provider.id == group.provider.id
                                        && activeSelection?.model.id == model.id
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
                                                .lineLimit(1)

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
                                }
                            } header: {
                                if showGroupHeaders {
                                    Text(group.provider.name)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showModelPicker = false }
                }
            }
            .modifier(AIModelSearchModifier(text: $modelSearch, enabled: totalVisibleModels > 10))
        }
    }
    #endif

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
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ai.draft.isStreaming else { return }
        inputText = ""
        isPinnedToBottom = true
        #if os(iOS)
        inputFocused = false
        #endif
        onSend(trimmed)
    }
}

private struct ScrollMetrics: Equatable {
    let offsetY: CGFloat
    let maxOffsetY: CGFloat

    var distanceFromBottom: CGFloat {
        max(0, maxOffsetY - offsetY)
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

private enum AIChatEntry: Identifiable {
    case persisted(AIMessage)
    case streaming(AISession.Draft)

    var id: String {
        switch self {
        case .persisted(let message): message.id
        case .streaming(let draft): draft.id
        }
    }
}

private struct AIMessageRow: View {
    let entry: AIChatEntry
    let fontSize: CGFloat
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    var body: some View {
        switch entry {
        case .persisted(let message) where message.role == .user:
            AIUserMessageBubble(message: message, fontSize: fontSize, onJumpToQuote: onJumpToQuote)
        default:
            AIAssistantMessageBubble(entry: entry, fontSize: fontSize)
        }
    }
}

private struct AIUserMessageBubble: View {
    let message: AIMessage
    let fontSize: CGFloat
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let quote = message.quoteAnchor {
                AIQuoteCard(quote: quote, onTap: { onJumpToQuote(quote) }, onClear: nil)
            }
            Text(message.content)
                .font(AIFont.swiftUI(size: fontSize))
                .lineSpacing(fontSize * 0.3)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct AIAssistantMessageBubble: View {
    let entry: AIChatEntry
    let fontSize: CGFloat

    @State private var showReasoning = false
    @State private var hoveringReasoning = false

    private var isStreaming: Bool {
        if case .streaming = entry { return true }
        return false
    }

    private var reasoning: String? {
        switch entry {
        case .persisted(let message):
            guard let reasoning = message.reasoning, !reasoning.isEmpty else { return nil }
            return reasoning
        case .streaming(let draft):
            return draft.reasoning.isEmpty ? nil : draft.reasoning
        }
    }

    private var content: String {
        switch entry {
        case .persisted(let message): message.content
        case .streaming(let draft): draft.content
        }
    }

    private var isIncomplete: Bool {
        if case .persisted(let message) = entry {
            return message.status == .incomplete
        }
        return false
    }

    private var reasoningFontSize: CGFloat {
        max(12, fontSize - 2.5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isStreaming, reasoning != nil || content.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    AIThinkingLabel(fontSize: reasoningFontSize)
                    if let reasoning {
                        AIReasoningWindow(
                            text: reasoning,
                            fontSize: reasoningFontSize,
                            autoFollow: true
                        )
                    }
                }
            } else if let reasoning {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showReasoning.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: reasoningFontSize * 0.78, weight: .semibold))
                                .rotationEffect(.degrees(showReasoning ? 90 : 0))
                            Text("思考过程")
                                .font(.system(size: reasoningFontSize, weight: .medium))
                        }
                        .foregroundStyle(hoveringReasoning ? .primary : .secondary)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveringReasoning = $0 }

                    if showReasoning {
                        AIReasoningWindow(
                            text: reasoning,
                            fontSize: reasoningFontSize,
                            autoFollow: false
                        )
                        .transition(.opacity)
                    }
                }
            }

            if !content.isEmpty {
                AIMarkdownContent(markdown: content, fontSize: fontSize)
            }

            if isIncomplete {
                Text("已停止生成")
                    .font(.system(size: max(11, reasoningFontSize - 1)))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AIThinkingLabel: View {
    let fontSize: CGFloat

    @State private var startDate = Date.now

    var body: some View {
        TimelineView(.periodic(from: startDate, by: 0.4)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))
            let dotCount = (Int((elapsed / 0.4).rounded()) + 1) % 4
            HStack(spacing: 4) {
                Image(systemName: AIIcon.systemImage)
                    .font(.system(size: fontSize * 0.85, weight: .medium))
                    .symbolEffect(.pulse, isActive: true)
                HStack(spacing: 0) {
                    Text("思考中")
                    ForEach(0..<3, id: \.self) { index in
                        Text(".")
                            .opacity(index < dotCount ? 1 : 0)
                    }
                }
                .font(.system(size: fontSize, weight: .medium))
                .animation(.easeInOut(duration: 0.2), value: dotCount)
            }
            .foregroundStyle(.secondary)
        }
    }
}

private struct AIReasoningWindow: View {
    let text: String
    let fontSize: CGFloat
    let autoFollow: Bool

    @State private var contentHeight: CGFloat = 0
    @State private var isPinnedToBottom = true
    @State private var isUserScrolling = false
    @State private var lastScrollMetrics = ScrollMetrics(offsetY: 0, maxOffsetY: 0)

    private let maxWindowHeight: CGFloat = 180

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    AIReasoningParagraphs(text: text, fontSize: fontSize)
                    Color.clear
                        .frame(height: 1)
                        .id("reasoning-end")
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    contentHeight = height
                }
            }
            .frame(height: contentHeight > 0 ? min(contentHeight, maxWindowHeight) : nil)
            .frame(maxHeight: maxWindowHeight)
            .onScrollPhaseChange { _, phase in
                isUserScrolling = phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                let maxOffset = max(0, geometry.contentSize.height - geometry.containerSize.height)
                return ScrollMetrics(
                    offsetY: geometry.contentOffset.y + geometry.contentInsets.top,
                    maxOffsetY: maxOffset
                )
            } action: { _, metrics in
                if metrics.distanceFromBottom <= 24 {
                    isPinnedToBottom = true
                } else if isUserScrolling || metrics.offsetY < lastScrollMetrics.offsetY - 1 {
                    isPinnedToBottom = false
                }
                lastScrollMetrics = metrics
            }
            .onChange(of: text.count) {
                guard autoFollow, isPinnedToBottom, !isUserScrolling else { return }
                proxy.scrollTo("reasoning-end", anchor: .bottom)
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 2)
        }
    }
}

private struct AIReasoningParagraphs: View {
    let text: String
    let fontSize: CGFloat

    private var paragraphs: [String] {
        text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font(.system(size: fontSize))
                    .lineSpacing(fontSize * 0.3)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct AIQuoteCard: View {
    let quote: AIQuoteAnchor
    let onTap: () -> Void
    let onClear: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(quote.chapterTitle ?? "第 \(quote.chapter + 1) 章")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "arrow.uturn.left")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                    Text(quote.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 2.5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if let onClear {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct AIMarkdownContent: View {
    let markdown: String
    let fontSize: CGFloat

    var body: some View {
        StructuredText(markdown: markdown)
            .font(AIFont.swiftUI(size: fontSize))
            .textual.inlineStyle(
                InlineStyle.default.strong(.font(AIFont.swiftUI(size: fontSize, weight: AIFont.boldWeight)))
            )
            .textual.headingStyle(AIHeadingStyle(fontSize: fontSize))
            .textual.paragraphStyle(AIParagraphStyle())
            .textual.tableStyle(.overflow)
            .textual.tableCellStyle(AITableCellStyle(fontSize: fontSize))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textual.textSelection(.enabled)
    }
}

private struct AIParagraphStyle: StructuredText.ParagraphStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textual.lineSpacing(.fontScaled(0.38))
            .textual.blockSpacing(.fontScaled(top: 0.75))
    }
}

private struct AIHeadingStyle: StructuredText.HeadingStyle {
    let fontSize: CGFloat

    private static let fontScales: [CGFloat] = [1.32, 1.20, 1.10, 1.04, 1.0, 1.0]
    private static let lineSpacings: [CGFloat] = [0.24, 0.26, 0.28, 0.3, 0.3, 0.3]
    private static let topSpacings: [CGFloat] = [1.1, 1.0, 0.9, 0.8, 0.7, 0.7]

    func makeBody(configuration: Configuration) -> some View {
        let level = min(max(configuration.headingLevel, 1), 6)
        let index = level - 1

        configuration.label
            .font(AIFont.swiftUI(size: fontSize * Self.fontScales[index], weight: AIFont.boldWeight))
            .textual.lineSpacing(.fontScaled(Self.lineSpacings[index]))
            .textual.blockSpacing(.fontScaled(top: Self.topSpacings[index], bottom: 0.4))
            .foregroundStyle(level == 6 ? .secondary : .primary)
    }
}

private struct AITableCellStyle: StructuredText.TableCellStyle {
    let fontSize: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AIFont.swiftUI(size: fontSize, weight: configuration.row == 0 ? AIFont.boldWeight : AIFont.bodyWeight))
            .textual.lineSpacing(.fontScaled(0.28))
            .textual.padding(.fontScaled(0.45))
    }
}
