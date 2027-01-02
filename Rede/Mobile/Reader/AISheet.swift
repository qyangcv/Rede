import SwiftUI
import UIKit

enum AIDropdown {
    case options, effort
}

struct AISheet: View {
    let ai: AISession
    let onJumpToQuote: (AIQuoteAnchor) -> Void
    var onClose: (() -> Void)? = nil
    var scrollPosition: Binding<ScrollPosition>?

    @Environment(ReaderSession.self) private var session
    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }
    @State private var showConversations = false
    @State private var showSettings = false

    var body: some View {
        content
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
            .dropdownHost(background: ChromeStyle(background: settings.readerStyle.background, level: .card)) { (menu: AIDropdown) in
                switch menu {
                case .options:
                    DropdownHeading(title: "字号")
                    ForEach(CompanionFontSize.allCases) { option in
                        DropdownRow(title: option.name, selected: aiConfig.fontSize == option) {
                            aiConfig.fontSize = option
                        }
                    }
                    DropdownDivider()
                    DropdownRow(title: "AI 设置", systemImage: "slider.horizontal.3") {
                        dismissKeyboard()
                        showSettings = true
                    }
                case .effort:
                    if let model = AIModelCatalog.shared.activeSelection()?.model {
                        let effort = model.resolvedEffort(aiConfig.reasoningEffort)
                        DropdownHeading(title: "思考强度")
                        ForEach(model.reasoningEfforts) { option in
                            DropdownRow(title: option.label, selected: option == effort) {
                                aiConfig.reasoningEffort = option
                            }
                        }
                    }
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let onClose {
            GeometryReader { geometry in
                let inset = geometry.size.width * 0.06
                VStack(spacing: 0) {
                    padToolbar(width: geometry.size.width - 2 * inset, onClose: onClose)
                    chat
                        .scrollEdgeEffectHidden(for: .top)
                }
                .padding(.horizontal, inset)
            }
            .background(ChromeStyle(background: settings.readerStyle.background, level: .panel))
            .accessibilityAction(.escape, onClose)
        } else {
            NavigationStack {
                chat
                    .navigationTitle(currentTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarLeading) {
                            historyButton
                        }
                        .sharedBackgroundVisibility(.hidden)

                        ToolbarItemGroup(placement: .topBarTrailing) {
                            newConversationButton
                            optionsButton
                                .labelStyle(.iconOnly)
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
            }
        }
    }

    private var chat: some View {
        AIChatView(
            ai: ai,
            onSend: { text in
                guard let snapshot = session.aiBookSnapshot() else { return }
                ai.send(text, snapshot: snapshot)
            },
            onJumpToQuote: onJumpToQuote,
            onOpenSettings: { showSettings = true },
            scrollPosition: scrollPosition
        )
        .frame(maxWidth: .infinity)
    }

    private func padToolbar(width: CGFloat, onClose: @escaping () -> Void) -> some View {
        let target = PadReaderChrome.target
        let sideWidth = 3 * target
        let title = Text(currentTitle)
            .font(.headline)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity)
        let controls = HStack(spacing: 0) {
            Button("返回阅读", systemImage: "chevron.backward", action: onClose)
            Spacer(minLength: 0)
            historyButton
            newConversationButton
            optionsButton
        }

        return Group {
            if width >= 2 * sideWidth + 2 * target {
                controls.overlay {
                    title.padding(.horizontal, sideWidth)
                }
            } else {
                VStack(spacing: 0) {
                    title
                    controls
                }
            }
        }
        .labelStyle(PadToolbarLabel())
        .buttonStyle(.plain)
        .mobileIcon(.toolbarAction)
        .padding(.vertical, 4)
    }

    private struct PadToolbarLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(configuration)
                .labelStyle(.iconOnly)
                .frame(width: PadReaderChrome.target, height: PadReaderChrome.target)
                .contentShape(.rect)
                .hoverEffect(.highlight)
        }
    }

    private var historyButton: some View {
        Button("历史会话", systemImage: "clock.arrow.circlepath") {
            dismissKeyboard()
            showConversations = true
        }
    }

    private var newConversationButton: some View {
        Button("新对话", systemImage: "square.and.pencil") {
            ai.startNewConversation()
        }
        .disabled(ai.isFreshConversation)
    }

    private var optionsButton: some View {
        DropdownButton(item: AIDropdown.options, alignment: .trailing, size: .standard(196)) { _ in
            Label("更多", systemImage: "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(.rect)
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
                                Label("草稿 · \(draft.preview)", systemImage: "pencil.line")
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
                                        .mobileIcon(.panelAction, weight: .semibold)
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
                                Button("删除", systemImage: "trash", role: .destructive) {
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
