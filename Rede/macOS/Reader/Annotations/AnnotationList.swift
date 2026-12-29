import SwiftUI

struct AnnotationList: View {
    let kind: Annotation.Kind
    let sections: [AnnotationSections.Section]
    var isFiltered = false
    let progress: (Annotation) -> Double?
    var displayText: (String) -> String = { $0 }
    let onSelect: (Annotation) -> Void
    let onDelete: (Annotation) -> Void

    var body: some View {
        if sections.isEmpty {
            switch kind {
            case .bookmark:
                EmptyState(title: "没有书签", systemImage: "bookmark", description: "按 ⌘D 添加本页书签")
            case .highlight:
                if isFiltered {
                    EmptyState(title: "没有该颜色的高亮", systemImage: "highlighter", description: "切换其他颜色或选择「全部」查看")
                } else {
                    EmptyState(title: "没有高亮与笔记", systemImage: "highlighter", description: "选中文字后右键添加高亮或笔记")
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            Text(title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                                .padding(.top, section.id == sections.first?.id ? 8 : 16)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.annotations) { annotation in
                            AnnotationRow(annotation: annotation, isBookmark: kind == .bookmark,
                                          progress: progress(annotation), displayText: displayText) {
                                onSelect(annotation)
                            }
                            .contextMenu {
                                if kind == .highlight {
                                    let quote = AnnotationExport.quoteText(of: annotation, displayText: displayText)
                                    let hasNote = !AnnotationExport.noteText(of: annotation).isEmpty
                                    if !quote.isEmpty {
                                        Button("复制原文", systemImage: "doc.on.doc") {
                                            MacAnnotationExport.copy(quote)
                                        }
                                    }
                                    if hasNote {
                                        Button("复制原文和笔记", systemImage: "text.quote") {
                                            MacAnnotationExport.copy(
                                                AnnotationExport.singleMarkdown(
                                                    of: annotation,
                                                    displayText: displayText
                                                )
                                            )
                                        }
                                    }
                                    if !quote.isEmpty || hasNote {
                                        Divider()
                                    }
                                }
                                Button(kind == .bookmark ? "移除书签" : annotation.note.isEmpty ? "移除高亮" : "移除高亮与笔记",
                                       systemImage: "trash", role: .destructive) {
                                    onDelete(annotation)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }
}

private struct AnnotationRow: View {
    let annotation: Annotation
    let isBookmark: Bool
    let progress: Double?
    let displayText: (String) -> String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            AnnotationRowContent(annotation: annotation, isBookmark: isBookmark,
                                 progress: progress, displayText: displayText,
                                 spacing: 8, iconWidth: 14)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(isHovering ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { isHovering = $0 }
    }
}

private struct EmptyState: View {
    let title: String
    let systemImage: String
    let description: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            Text(title)
                .font(.title3.bold())
            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal)
        .padding(.vertical, 32)
    }
}
