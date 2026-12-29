import SwiftUI

struct AnnotationPanel: View {
    let book: Book?
    let toc: [TOCItem]
    let bookmarks: [Annotation]
    let highlights: [Annotation]
    @Binding var kind: Annotation.Kind
    let progress: (Annotation) -> Double?
    var displayText: (String) -> String = { $0 }
    let onSelect: (Annotation) -> Void
    let onDelete: (Annotation) -> Void

    @State private var colorFilter: HighlightColor?
    @State private var copied = false
    @State private var hoveringExport = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        let content = AnnotationSections(toc: toc, bookmarks: bookmarks, highlights: highlights,
                                         kind: kind, colorFilter: colorFilter)
        VStack(spacing: 0) {
            Picker("标注", selection: $kind) {
                Text("书签").tag(Annotation.Kind.bookmark)
                Text("高亮与笔记").tag(Annotation.Kind.highlight)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            if content.showsColorFilter {
                HighlightColorFilterBar(selection: $colorFilter)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            Divider()

            AnnotationList(kind: kind,
                           sections: content.sections,
                           isFiltered: content.isFiltered,
                           progress: progress, displayText: displayText, onSelect: onSelect,
                           onDelete: onDelete)
                .id(kind)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if content.showsColorFilter, let book {
                let document = AnnotationExport.Document(
                    book: book,
                    toc: toc,
                    annotations: content.annotations,
                    colorFilter: colorFilter,
                    displayText: displayText
                )
                Divider()
                HStack(spacing: 8) {
                    Text(footerSummary(count: document.count, isFiltered: content.isFiltered))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    exportMenu(document: document, isFiltered: content.isFiltered)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 4)
            }
        }
        .onChange(of: highlights.isEmpty) { _, isEmpty in
            if isEmpty { colorFilter = nil }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    private func footerSummary(count: Int, isFiltered: Bool) -> String {
        if isFiltered, let colorFilter {
            return "\(colorFilter.name) · \(count) 条"
        }
        return "共 \(count) 条"
    }

    private func exportMenu(document: AnnotationExport.Document, isFiltered: Bool) -> some View {
        let disabled = document.isEmpty
        return Menu {
            if isFiltered, let colorFilter {
                Section("\(colorFilter.name)（\(document.count) 条）") {
                    exportMenuItems(for: document)
                }
            } else {
                exportMenuItems(for: document)
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "square.and.arrow.up")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(disabled ? Color.primary.opacity(0.25) : (hoveringExport || copied ? .primary : .secondary))
                .frame(width: 28, height: 28)
                .background(
                    !disabled && hoveringExport ? Color.primary.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(disabled)
        .onHover { hoveringExport = $0 }
        .animation(.easeOut(duration: 0.12), value: hoveringExport)
        .animation(.easeOut(duration: 0.12), value: copied)
        .help(copied ? "已复制" : "导出高亮与笔记")
        .accessibilityLabel("导出高亮与笔记")
    }

    @ViewBuilder
    private func exportMenuItems(for document: AnnotationExport.Document) -> some View {
        Button("复制为 Markdown", systemImage: "doc.on.doc") {
            copy(document)
        }
        Button("导出为 Markdown", systemImage: "square.and.arrow.up") {
            MacAnnotationExport.save(document)
        }
    }

    private func copy(_ document: AnnotationExport.Document) {
        MacAnnotationExport.copy(document)
        copied = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
