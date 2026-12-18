import SwiftUI

struct AnnotationList: View {
    let kind: Annotation.Kind
    let sections: [AnnotationSections.Section]
    var isFiltered = false
    let progress: (Annotation) -> Double?
    var displayText: (String) -> String = { $0 }
    let onSelect: (Annotation) -> Void
    let onChangeColor: (Annotation, HighlightColor) -> Void
    let onDelete: (Annotation) -> Void

    var body: some View {
        if sections.isEmpty {
            switch kind {
            case .bookmark:
                ContentUnavailableView("没有书签", systemImage: "bookmark", description: Text("点击按钮添加当前页书签"))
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
                        ForEach(section.annotations) { annotation in
                            Button {
                                onSelect(annotation)
                            } label: {
                                AnnotationRow(annotation: annotation, isBookmark: kind == .bookmark,
                                              progress: progress(annotation), displayText: displayText)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(.vertical, 6)
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                if kind == .highlight {
                                    HighlightColorMenu(selection: annotation.highlightColor) { color in
                                        onChangeColor(annotation, color)
                                    }
                                    Divider()
                                }
                                Button(kind == .bookmark ? "移除书签" : annotation.note.isEmpty ? "移除高亮" : "移除高亮与笔记",
                                       systemImage: "trash", role: .destructive) {
                                    onDelete(annotation)
                                }
                            }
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
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListHeaderHeight, 0)
        }
    }
}

private struct AnnotationRow: View {
    let annotation: Annotation
    let isBookmark: Bool
    let progress: Double?
    let displayText: (String) -> String

    var body: some View {
        let accent = annotation.highlightColor.accent
        let quote = annotation.text.isEmpty ? (isBookmark ? "插图页" : "插图") : displayText(annotation.text)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: isBookmark ? "bookmark.fill" : "highlighter")
                .foregroundStyle(isBookmark ? Color.red : accent)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(quote)
                    .lineLimit(isBookmark ? 2 : 4)
                if !annotation.note.isEmpty {
                    Text(annotation.note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: 2)
                        }
                }
                HStack(spacing: 8) {
                    Text(annotation.created.formatted(date: .abbreviated, time: .omitted))
                    Text(annotation.created, format: .verbatim(
                        "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                        timeZone: .autoupdatingCurrent,
                        calendar: .autoupdatingCurrent
                    ))
                    if let progress {
                        Spacer(minLength: 0)
                        Text(progress.formatted(.percent.precision(.fractionLength(0))))
                            .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
