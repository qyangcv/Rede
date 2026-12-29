import SwiftUI

struct AIPanel: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    @Environment(\.openSettings) private var openSettings
    @Bindable private var aiConfig = AIConfig.shared
    @State private var hoveringMore = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 14)
            AIChatView(
                ai: ai,
                onSend: onSend,
                onJumpToQuote: onJumpToQuote,
                onOpenSettings: openAISettings
            )
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AIMenuTrigger(
                title: currentTitle,
                chevron: "chevron.down",
                font: .system(size: 13, weight: .semibold),
                height: 28,
                horizontalPadding: 7,
                emphasized: true
            ) {
                ForEach(ai.unsentDrafts, id: \.id) { draft in
                    Button("草稿 · \(draft.preview)") { ai.resumeDraft(draft) }
                }
                if ai.conversations.isEmpty && ai.unsentDrafts.isEmpty {
                    Button("暂无历史会话") {}
                        .disabled(true)
                } else {
                    ForEach(ai.conversations, id: \.id) { conversation in
                        let label = conversation.title.isEmpty ? "新对话" : conversation.title
                        let isSelected = ai.currentConversation?.id == conversation.id
                        Toggle(isOn: Binding(
                            get: { isSelected },
                            set: { _ in ai.selectConversation(conversation) }
                        )) {
                            Text(label)
                            Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            AIIconButton(
                systemImage: "square.and.pencil",
                help: "新建会话",
                disabled: ai.isFreshConversation
            ) {
                ai.startNewConversation()
            }

            Menu {
                Picker("字号", selection: $aiConfig.fontSize) {
                    ForEach(CompanionFontSize.allCases) { option in
                        Text(option.name).tag(option)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Button(role: .destructive) {
                    if let conversation = ai.currentConversation {
                        ai.deleteConversation(conversation)
                    }
                } label: {
                    Label("删除当前对话", systemImage: "trash")
                }
                .disabled(ai.currentConversation == nil)

                Divider()

                Button {
                    openAISettings()
                } label: {
                    Label("AI 设置", systemImage: "slider.horizontal.3")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(hoveringMore ? .primary : .secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        hoveringMore ? Color.primary.opacity(0.07) : .clear,
                        in: RoundedRectangle(cornerRadius: 7)
                    )
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { hoveringMore = $0 }
            .animation(.easeOut(duration: 0.12), value: hoveringMore)
            .help("更多选项")
        }
        .padding(.horizontal, 7)
        .padding(.top, 4)
        .padding(.bottom, 7)
    }

    private func openAISettings() {
        SettingsRouter.shared.selectedTab = .ai
        openSettings()
    }

    private var currentTitle: String {
        if let title = ai.currentConversation?.title, !title.isEmpty {
            return title
        }
        return "新对话"
    }
}
