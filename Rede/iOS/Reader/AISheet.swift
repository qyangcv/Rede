import SwiftUI
import UIKit

struct AISheet: View {
    let ai: AISession
    let onSend: (String) -> Void
    let onJumpToQuote: (AIQuoteAnchor) -> Void

    @State private var showSettings = false

    private var isFreshConversation: Bool {
        ai.currentConversation == nil && ai.messages.isEmpty && !ai.draft.isStreaming
    }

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
                    Menu {
                        if ai.conversations.isEmpty {
                            Text("暂无历史会话")
                        } else {
                            Picker("历史会话", selection: conversationSelection) {
                                ForEach(ai.conversations, id: \.id) { conversation in
                                    Text(conversation.title.isEmpty ? "新对话" : conversation.title)
                                        .tag(conversation.id)
                                }
                            }
                            if let current = ai.currentConversation {
                                Divider()
                                Button("删除当前对话", role: .destructive) {
                                    dismissKeyboard()
                                    ai.deleteConversation(current)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismissKeyboard()
                        ai.startNewConversation()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .disabled(isFreshConversation)
                }
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    AISettingsPane()
                        .navigationTitle("AI")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showSettings = false }
                            }
                        }
                }
            }
        }
    }

    private var conversationSelection: Binding<String> {
        Binding(
            get: { ai.currentConversation?.id ?? "" },
            set: { id in
                dismissKeyboard()
                if let conversation = ai.conversations.first(where: { $0.id == id }) {
                    ai.selectConversation(conversation)
                }
            }
        )
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var currentTitle: String {
        if let title = ai.currentConversation?.title, !title.isEmpty {
            return title
        }
        return "AI 助手"
    }
}
