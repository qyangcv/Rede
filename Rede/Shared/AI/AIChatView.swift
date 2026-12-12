import SwiftUI
import Textual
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

    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @State private var inputText = ""
    @State private var showModelPicker = false
    @State private var showEffortPicker = false
    @State private var isPinnedToBottom = true
    @State private var isUserScrolling = false
    @State private var lastScrollMetrics = ScrollMetrics(offsetY: 0, maxOffsetY: 0)
    #if os(macOS)
    @State private var inputHeight: CGFloat = 36
    @State private var isInputFocused = false
    @State private var focusTrigger = 0
    #else
    @FocusState private var inputFocused: Bool
    #endif

    private var catalog: AIModelCatalog { AIModelCatalog.shared }

    private var provider: AIProviderProfile {
        AIProviderProfile.profile(id: settings.aiProviderID)
    }

    private var availableModels: [AIModelOption] {
        catalog.models(for: provider)
    }

    private var currentModel: AIModelOption? {
        catalog.currentModel(for: provider, selectedID: settings.aiModelID)
    }

    private var activeEffort: AIReasoningEffort? {
        currentModel?.resolvedEffort(settings.aiReasoningEffort)
    }

    private var hasAPIKey: Bool {
        !(AIKeychain.apiKey(for: provider.id)?.isEmpty ?? true)
    }

    private var canSubmit: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    #if os(iOS)
    private var modelSelection: Binding<String> {
        Binding(
            get: { currentModel?.id ?? settings.aiModelID },
            set: { id in
                settings.aiModelID = id
                if let model = availableModels.first(where: { $0.id == id }),
                   let resolved = model.resolvedEffort(settings.aiReasoningEffort) {
                    settings.aiReasoningEffort = resolved
                }
            }
        )
    }

    private func effortSelection(active: AIReasoningEffort) -> Binding<AIReasoningEffort> {
        Binding(
            get: { active },
            set: { settings.aiReasoningEffort = $0 }
        )
    }
    #endif

    private var messageFontSize: CGFloat {
        let bookSize = 16 * CGFloat(settings.readerStyle.fontScale) / 100
        #if os(macOS)
        return min(max((bookSize * 0.78).rounded(), 14), 18)
        #else
        return min(max((bookSize * 0.85).rounded(), 15), 19)
        #endif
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
        .onChange(of: ai.currentConversation?.id) {
            dismissInputFocus()
        }
        #endif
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
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(ai.messages, id: \.id) { message in
                                AIMessageRow(message: message, fontSize: messageFontSize, onJumpToQuote: onJumpToQuote)
                                    .id(message.id)
                            }
                            if ai.draft.isStreaming {
                                AIDraftBubble(draft: ai.draft, fontSize: messageFontSize)
                                    .id("ai-draft")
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
            if !hasAPIKey, let onOpenSettings {
                Button("配置 API Key", action: onOpenSettings)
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
                    if !hasAPIKey, let onOpenSettings {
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
                    #if os(macOS)
                    if !availableModels.isEmpty {
                        AIPopoverTrigger(
                            title: currentModel?.name ?? "选择模型",
                            isPresented: showModelPicker,
                            openDirection: .top
                        ) {
                            showEffortPicker = false
                            showModelPicker.toggle()
                        }
                        .popover(isPresented: $showModelPicker, arrowEdge: .bottom) {
                            modelPopover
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
                    if !availableModels.isEmpty {
                        Menu {
                            Picker("模型", selection: modelSelection) {
                                ForEach(availableModels) { model in
                                    Text(model.name).tag(model.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(currentModel?.name ?? "选择模型")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .tint(.primary)
                    }

                    if let currentModel, currentModel.supportsReasoningSelection, let effort = activeEffort {
                        Menu {
                            Picker("思考强度", selection: effortSelection(active: effort)) {
                                ForEach(currentModel.reasoningEfforts) { option in
                                    Text(option.label).tag(option)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "brain")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(effort.label)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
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

    private var modelPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(availableModels) { model in
                AIPopoverOptionRow(
                    title: model.name,
                    subtitle: model.contextWindowDisplay,
                    selected: settings.aiModelID == model.id,
                    onSelect: {
                        settings.aiModelID = model.id
                        if let resolved = model.resolvedEffort(settings.aiReasoningEffort) {
                            settings.aiReasoningEffort = resolved
                        }
                        showModelPicker = false
                    }
                )
            }
        }
        .padding(6)
        .frame(minWidth: 210)
    }

    private func effortPopover(for model: AIModelOption, active: AIReasoningEffort) -> some View {
        VStack(alignment: .leading, spacing: 2) {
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

private struct AIMessageRow: View {
    let message: AIMessage
    let fontSize: CGFloat
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    @State private var showReasoning = false
    @State private var hoveringReasoning = false

    private var reasoningFontSize: CGFloat {
        max(12, fontSize - 2.5)
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if let quote = message.quoteAnchor {
                    AIQuoteCard(quote: quote, onTap: { onJumpToQuote(quote) }, onClear: nil)
                }
                Text(message.content)
                    .font(.system(size: fontSize))
                    .lineSpacing(fontSize * 0.3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if let reasoning = message.reasoning, !reasoning.isEmpty {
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

                if !message.content.isEmpty {
                    AIMarkdownContent(markdown: message.content, fontSize: fontSize, selectable: true)
                }

                if message.status == .incomplete {
                    Text("已停止生成")
                        .font(.system(size: max(11, reasoningFontSize - 1)))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AIDraftBubble: View {
    let draft: AISession.Draft
    let fontSize: CGFloat

    private var reasoningFontSize: CGFloat {
        max(12, fontSize - 2.5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status = draft.toolStatus {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(status)
                        .font(.system(size: reasoningFontSize))
                        .foregroundStyle(.secondary)
                }
            }

            if !draft.reasoning.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("思考中…")
                        .font(.system(size: reasoningFontSize, weight: .medium))
                        .foregroundStyle(.secondary)
                    AIReasoningWindow(
                        text: draft.reasoning,
                        fontSize: reasoningFontSize,
                        autoFollow: true
                    )
                }
            }

            if !draft.content.isEmpty {
                AIMarkdownContent(markdown: draft.content, fontSize: fontSize, selectable: false)
            } else if draft.reasoning.isEmpty && draft.toolStatus == nil {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    let selectable: Bool

    var body: some View {
        let base = StructuredText(markdown: markdown)
            .font(.system(size: fontSize))
            .textual.headingStyle(AIHeadingStyle())
            .textual.paragraphStyle(AIParagraphStyle())
            .textual.tableStyle(.overflow)
            .textual.tableCellStyle(AITableCellStyle())
            .frame(maxWidth: .infinity, alignment: .leading)

        if selectable {
            base.textual.textSelection(.enabled)
        } else {
            base
        }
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
    private static let fontScales: [CGFloat] = [1.32, 1.20, 1.10, 1.04, 1.0, 1.0]
    private static let lineSpacings: [CGFloat] = [0.24, 0.26, 0.28, 0.3, 0.3, 0.3]
    private static let topSpacings: [CGFloat] = [1.1, 1.0, 0.9, 0.8, 0.7, 0.7]

    func makeBody(configuration: Configuration) -> some View {
        let level = min(max(configuration.headingLevel, 1), 6)
        let index = level - 1

        configuration.label
            .textual.fontScale(Self.fontScales[index])
            .textual.lineSpacing(.fontScaled(Self.lineSpacings[index]))
            .textual.blockSpacing(.fontScaled(top: Self.topSpacings[index], bottom: 0.4))
            .fontWeight(.semibold)
            .foregroundStyle(level == 6 ? .secondary : .primary)
    }
}

private struct AITableCellStyle: StructuredText.TableCellStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(configuration.row == 0 ? .semibold : .regular)
            .textual.lineSpacing(.fontScaled(0.28))
            .textual.padding(.fontScaled(0.45))
    }
}
