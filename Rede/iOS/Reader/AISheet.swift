import SwiftUI
import UIKit

enum AIDropdown {
    case options, effort
}

struct AISheet: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    @Bindable private var settings = Settings.shared
    @State private var showConversations = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            AIChatView(
                ai: ai,
                onSend: onSend,
                onJumpToQuote: onJumpToQuote,
                onOpenSettings: { showSettings = true }
            )
            .navigationTitle(currentTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismissKeyboard()
                        showConversations = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        ai.startNewConversation()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .disabled(ai.isFreshConversation)

                    DropdownButton(item: AIDropdown.options, alignment: .trailing, size: .standard(196)) { _ in
                        Label("更多", systemImage: "ellipsis")
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .sheet(isPresented: $showConversations) {
                conversationHistorySheet
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    AISettingsPane()
                        .navigationTitle("AI")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarButton(title: "完成", confirmationColor: .primary) { showSettings = false }
                        }
                }
            }
        }
        .dropdownHost(background: ChromeStyle(background: settings.readerStyle.background, level: .card)) { (menu: AIDropdown) in
            switch menu {
            case .options:
                DropdownHeading(title: "字号")
                ForEach(AIFontSize.allCases) { option in
                    DropdownRow(title: option.name, selected: settings.aiFontSize == option) {
                        settings.aiFontSize = option
                    }
                }
                DropdownDivider()
                DropdownRow(title: "AI 设置…", systemImage: "slider.horizontal.3") {
                    dismissKeyboard()
                    showSettings = true
                }
            case .effort:
                if let model = AIModelCatalog.shared.activeSelection()?.model {
                    let effort = model.resolvedEffort(settings.aiReasoningEffort)
                    DropdownHeading(title: "思考强度")
                    ForEach(model.reasoningEfforts) { option in
                        DropdownRow(title: option.label, selected: option == effort) {
                            settings.aiReasoningEffort = option
                        }
                    }
                }
            }
        }
    }

    private var conversationHistorySheet: some View {
        NavigationStack {
            Group {
                if ai.conversations.isEmpty && ai.unsentDrafts.isEmpty {
                    ContentUnavailableView("暂无历史会话", systemImage: "clock.arrow.circlepath")
                } else {
                    List {
                        ForEach(ai.unsentDrafts, id: \.id) { draft in
                            Button {
                                ai.resumeDraft(draft)
                                showConversations = false
                            } label: {
                                Label("草稿 · \(draft.preview)", systemImage: "square.and.pencil")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(ai.conversations, id: \.id) { conversation in
                            let isSelected = ai.currentConversation?.id == conversation.id
                            Button {
                                ai.selectConversation(conversation)
                                showConversations = false
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 16)
                                        .opacity(isSelected ? 1 : 0)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(conversation.title.isEmpty ? "新对话" : conversation.title)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)

                                        Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer(minLength: 8)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("删除", role: .destructive) {
                                    ai.deleteConversation(conversation)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("历史会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarButton(title: "完成", confirmationColor: .primary) { showConversations = false }
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var currentTitle: String {
        if let title = ai.currentConversation?.title, !title.isEmpty {
            return title
        }
        return "新对话"
    }
}
