import SwiftUI

enum AIIcon {
    static let systemImage = "sparkle"
}

struct AIComposerFocusEvents: Equatable {
    var tapDismiss = 0
    var quoteJump = 0
}

struct AIChatView: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    let onOpenSettings: (() -> Void)?
    var scrollPosition: Binding<ScrollPosition>?

    @Environment(ReaderSession.self) private var session
    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }
    @State private var scroll = AIChatScroll()
    @State private var focusEvents = AIComposerFocusEvents()

    private var messageFontSize: CGFloat {
        aiConfig.fontSize.resolvedSize(fontScale: settings.readerStyle.fontScale)
    }

    private var typography: AIChatTypography {
        AIChatTypography(body: messageFontSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            messageList
            AIChatComposer(
                ai: ai,
                typography: typography,
                messageFontSize: messageFontSize,
                focusEvents: focusEvents,
                onOpenSettings: onOpenSettings,
                onJumpToQuote: jumpToQuote,
                onSubmit: { trimmed in
                    scroll.isPinnedToBottom = true
                    onSend(trimmed)
                }
            )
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
                    .symbolRenderingMode(.hierarchical)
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
                    .modifier(AIChatScrollTracking(scroll: $scroll, threshold: 28, position: scrollPosition))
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
                .id(scrollPosition == nil ? nil : ai.currentConversation?.id)
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                focusEvents.tapDismiss += 1
            }
        )
    }

    private func jumpToQuote(_ quote: AIQuoteAnchor) {
        focusEvents.quoteJump += 1
        onJumpToQuote(quote)
    }
}

struct AIComposerFrame<InputContent: View, ModelControl: View, EffortControl: View>: View {
    let ai: AISession
    let typography: AIChatTypography
    let cornerRadius: CGFloat
    let bottomPadding: CGFloat
    let controlsPadding: EdgeInsets
    let sendButtonSize: CGFloat
    let onOpenSettings: (() -> Void)?
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    let onSubmit: () -> Void
    @ViewBuilder let input: () -> InputContent
    @ViewBuilder let modelControl: ([AIModelGroup], AIModelCatalog.Selection?) -> ModelControl
    @ViewBuilder let effortControl: (AIModelOption, AIReasoningEffort) -> EffortControl

    @Environment(\.colorScheme) private var colorScheme
    private var aiConfig: AIConfig { .shared }

    private var catalog: AIModelCatalog { .shared }

    private var canSubmit: Bool {
        !ai.draft.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        @Bindable var draft = ai.draft
        let groups = catalog.configuredModelGroups()
        let selection = catalog.activeSelection(in: groups)
        VStack(spacing: 8) {
            if let error = draft.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: typography.secondary))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        draft.errorMessage = nil
                    } label: {
                        #if os(iOS)
                        Image(systemName: "xmark")
                            .mobileIcon(.compactAction)
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                            .hoverEffect(.highlight)
                        #else
                        Image(systemName: "xmark")
                            .font(.system(size: typography.captionIcon, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                        #endif
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(spacing: 0) {
                if let quote = draft.quote {
                    AIQuoteCard(quote: quote, typography: typography, onTap: { onJumpToQuote(quote) }, onClear: { draft.quote = nil })
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                }

                input()

                HStack(alignment: .center, spacing: 6) {
                    if !groups.isEmpty {
                        modelControl(groups, selection)
                    } else if let onOpenSettings {
                        Button("配置模型", action: onOpenSettings)
                            .font(.system(size: typography.secondary, weight: .medium))
                    }

                    if let model = selection?.model, model.supportsReasoningSelection,
                       let effort = model.resolvedEffort(aiConfig.reasoningEffort) {
                        effortControl(model, effort)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                    }

                    Spacer(minLength: 4)

                    sendButton
                        .fixedSize()
                        .layoutPriority(2)
                }
                .onChange(of: selection != nil, initial: true) {
                    if selection != nil && ai.draft.needsModelConfiguration {
                        ai.draft.errorMessage = nil
                    }
                }
                .padding(controlsPadding)
            }
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05),
                in: RoundedRectangle(cornerRadius: cornerRadius)
            )
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, bottomPadding)
    }

    private var sendButton: some View {
        Group {
            if ai.draft.isStreaming {
                Button {
                    ai.stopGenerating()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: sendButtonSize * 0.36, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(.primary)
                        .frame(width: sendButtonSize, height: sendButtonSize)
                        .background(Color.primary.opacity(0.12), in: Circle())
                        .contentShape(Circle())
                        #if os(iOS)
                        .hoverEffect(.highlight)
                        #endif
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .help("停止生成")
                #endif
            } else {
                Button(action: onSubmit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: sendButtonSize * 0.46, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(canSubmit ? Color.white : Color.primary.opacity(0.3))
                        .frame(width: sendButtonSize, height: sendButtonSize)
                        .background(
                            canSubmit ? Color.accentColor : Color.primary.opacity(0.08),
                            in: Circle()
                        )
                        .contentShape(Circle())
                        #if os(iOS)
                        .hoverEffect(.highlight)
                        #endif
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                #if os(macOS)
                .help("发送（↩）")
                #endif
                .animation(.easeOut(duration: 0.12), value: canSubmit)
            }
        }
    }
}

extension AIModelCatalog {
    func triggerTitle(for selection: Selection?, in modelGroups: [AIModelGroup]) -> String {
        guard let selection else { return "选择模型" }
        let duplicateCount = modelGroups.filter { group in
            group.models.contains { $0.id == selection.model.id }
        }.count
        if duplicateCount > 1 {
            return "\(selection.model.name) · \(selection.provider.name)"
        }
        return selection.model.name
    }
}
