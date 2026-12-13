import AppKit
import SwiftUI

struct AIPanel: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    @Environment(\.openSettings) private var openSettings
    @Bindable private var settings = Settings.shared
    @State private var showConversations = false
    @State private var hoveringMore = false

    private var isFreshConversation: Bool {
        ai.currentConversation == nil && ai.messages.isEmpty && !ai.draft.isStreaming
    }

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
                onOpenSettings: { openSettings() }
            )
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AIPopoverTrigger(
                title: currentTitle,
                isPresented: showConversations,
                openDirection: .bottom,
                font: .system(size: 13, weight: .semibold),
                height: 28,
                horizontalPadding: 7,
                emphasized: true
            ) {
                showConversations.toggle()
            }
            .popover(isPresented: $showConversations, arrowEdge: .top) {
                conversationPopover
            }

            Spacer(minLength: 8)

            AIIconButton(
                systemImage: "square.and.pencil",
                help: "新建对话",
                disabled: isFreshConversation
            ) {
                showConversations = false
                ai.startNewConversation()
            }

            Menu {
                Picker("字号", selection: $settings.aiFontSize) {
                    ForEach(AIFontSize.allCases) { option in
                        Text(option.name).tag(option)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Button {
                    openSettings()
                } label: {
                    Label("AI 设置…", systemImage: "slider.horizontal.3")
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
            .help("更多设置")
        }
        .padding(.horizontal, 7)
        .padding(.top, 4)
        .padding(.bottom, 7)
        .contentShape(.rect)
        .simultaneousGesture(
            TapGesture().onEnded {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        )
    }

    private var conversationPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            if ai.conversations.isEmpty {
                Text("暂无历史会话")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(ai.conversations, id: \.id) { conversation in
                            let label = conversation.title.isEmpty ? "新对话" : conversation.title
                            AIPopoverOptionRow(
                                title: label,
                                subtitle: conversation.updatedAt.formatted(.relative(presentation: .named)),
                                selected: ai.currentConversation?.id == conversation.id,
                                onSelect: {
                                    ai.selectConversation(conversation)
                                    showConversations = false
                                },
                                onDelete: {
                                    ai.deleteConversation(conversation)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(6)
        .frame(width: 260)
    }

    private var currentTitle: String {
        if let title = ai.currentConversation?.title, !title.isEmpty {
            return title
        }
        return "新对话"
    }
}
