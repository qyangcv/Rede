#if os(iOS)
import SwiftUI

struct NoteEditor: View {
    let annotation: Annotation

    @Environment(ReaderSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(annotation: Annotation) {
        self.annotation = annotation
        _text = State(initialValue: annotation.note)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(session.displayText(annotation.text))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Capsule().fill(annotation.highlightColor.accent).frame(width: 3)
                    }
                let pad = UIDevice.current.userInterfaceIdiom == .pad
                HighlightColorDots(selection: annotation.highlightColor, size: 18,
                                   spacing: pad ? 0 : 10, targetSize: pad ? 44 : nil) {
                    session.setColor($0, of: annotation)
                }
                .padding(.vertical, 2)
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("添加笔记")
                                .foregroundStyle(Color(.placeholderText))
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationTitle("笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarButton(title: "取消", cancel: true) { dismiss() }
                ToolbarButton(title: "保存", confirmationColor: .primary) {
                    session.setNote(text, of: annotation)
                    dismiss()
                }
            }
        }
    }
}
#endif
