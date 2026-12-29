import SwiftData
import SwiftUI

struct AnnotationList: View {
    let kind: Annotation.Kind
    let sections: [AnnotationSections.Section]
    var isFiltered = false
    let progress: (Annotation) -> Double?
    var displayText: (String) -> String = { $0 }
    let onSelect: (Annotation) -> Void
    let onCopy: (String) -> Void
    let onDelete: (Annotation) -> Void

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        if sections.isEmpty {
            switch kind {
            case .bookmark:
                ContentUnavailableView("没有书签", systemImage: "bookmark",
                                       description: isPad
                                           ? Text("在阅读工具栏中添加书签")
                                           : Text("点击按钮添加当前页书签"))
            case .highlight:
                if isFiltered {
                    ContentUnavailableView("没有该颜色的高亮", systemImage: "highlighter",
                                           description: Text("切换其他颜色或选择「全部」查看"))
                } else {
                    ContentUnavailableView("没有高亮与笔记", systemImage: "highlighter",
                                           description: Text("选中文字后添加高亮或笔记"))
                }
            }
        } else {
            List {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.annotations, id: \.id) { annotation in
                            row(for: annotation)
                                .listRowInsets(.vertical, 6)
                                .listRowBackground(Color.clear)
                                .swipeActions {
                                    Button("移除", systemImage: "trash", role: .destructive) {
                                        onDelete(annotation)
                                    }
                                }
                        }
                    } header: {
                        if let title = section.title {
                            Text(title)
                                .listRowInsets(.bottom, 0)
                        }
                    }
                    .listSectionMargins(.top, section.id == sections.first?.id ? 4 : nil)
                }
            }
            .listStyle(.plain)
            .dropdownViewport()
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListHeaderHeight, 0)
        }
    }

    @ViewBuilder
    private func row(for annotation: Annotation) -> some View {
        let content = AnnotationRowContent(annotation: annotation, isBookmark: kind == .bookmark,
                                           progress: progress(annotation), displayText: displayText,
                                           spacing: 10, iconWidth: 16)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        if isPad {
            let button = Button { onSelect(annotation) } label: { content }
                .buttonStyle(.plain)
                .contextMenu { padContextMenu(for: annotation) }
            if kind == .highlight {
                button.draggable(
                    AnnotationExport.singleMarkdown(
                        of: annotation,
                        displayText: displayText
                    )
                )
            } else {
                button
            }
        } else {
            DropdownButton(item: AnnotationSheetMenu.annotation(annotation.id), alignment: .center,
                           size: .atTouch(matchAnchorWidth: false),
                           trigger: .longPress { onSelect(annotation) }) { _ in
                content
            }
        }
    }

    @ViewBuilder
    private func padContextMenu(for annotation: Annotation) -> some View {
        if kind == .highlight {
            let quote = AnnotationExport.quoteText(of: annotation, displayText: displayText)
            let hasNote = !AnnotationExport.noteText(of: annotation).isEmpty
            if !quote.isEmpty {
                Button("复制原文", systemImage: "doc.on.doc") {
                    onCopy(quote)
                }
            }
            if hasNote {
                Button("复制原文和笔记", systemImage: "text.quote") {
                    onCopy(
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
        let title = kind == .bookmark ? "移除书签" : annotation.note.isEmpty ? "移除高亮" : "移除高亮与笔记"
        Button(title, systemImage: "trash", role: .destructive) {
            onDelete(annotation)
        }
    }
}
