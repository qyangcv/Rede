import SwiftUI
import UIKit
import os

enum AnnotationSheetMenu: Equatable {
    case export
    case annotation(String)
}

struct PanelHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                trailing
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            Divider()
        }
    }
}

struct AnnotationSheet: View {
    private static let log = Logger(subsystem: "Rede", category: "Annotation")

    @Environment(ReaderSession.self) private var session
    @Binding var kind: Annotation.Kind
    let onSelect: (Annotation) -> Void
    @State private var colorFilter: HighlightColor?
    @State private var sharedFile: SharedFile?
    @State private var copied = false
    @State private var copyTrigger = 0
    @State private var copyResetTask: Task<Void, Never>?

    private struct ListIdentity: Hashable {
        let kind: Annotation.Kind
        let colorFilter: HighlightColor?
    }

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private var bookmarkButton: some View {
        Button(action: session.toggleBookmark) {
            Label(session.isBookmarked ? "移除书签" : "添加书签",
                  systemImage: session.isBookmarked ? "bookmark.fill" : "bookmark")
                .font(.subheadline.weight(.medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(session.isBookmarked ? Color.red : Color.primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .disabled(!session.canBookmark)
    }

    private var kindPicker: some View {
        Picker("标注", selection: $kind) {
            Text("书签").tag(Annotation.Kind.bookmark)
            Text("高亮与笔记").tag(Annotation.Kind.highlight)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    var body: some View {
        let content = AnnotationSections(toc: session.toc, bookmarks: session.bookmarks,
                                         highlights: session.highlights,
                                         kind: kind, colorFilter: colorFilter)
        let document = kind == .highlight
            ? session.exportDocument(annotations: content.annotations, colorFilter: colorFilter)
            : nil
        let stack = VStack(spacing: 0) {
            if isPad {
                kindPicker
                    .padding(.horizontal, 8)
                    .frame(minHeight: 56)
            } else {
                PanelHeader(title: "标注") {
                    if kind == .bookmark {
                        bookmarkButton
                    } else if let document, !document.isEmpty {
                        phoneExportButton
                    }
                }
                kindPicker
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
            if content.showsColorFilter {
                HighlightColorFilterBar(selection: $colorFilter)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            AnnotationList(kind: kind,
                           sections: content.sections,
                           isFiltered: content.isFiltered,
                           progress: session.progress(of:),
                           displayText: session.displayText,
                           onSelect: onSelect,
                           onCopy: copyText,
                           onDelete: { session.deleteAnnotation(id: $0.id) })
                .id(ListIdentity(kind: kind, colorFilter: colorFilter))
            if isPad, content.showsColorFilter, let document {
                padExportFooter(document: document, isFiltered: content.isFiltered)
            }
        }
        .sensoryFeedback(.success, trigger: copyTrigger)
        .onChange(of: session.highlights.isEmpty) { _, isEmpty in
            if isEmpty { colorFilter = nil }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }

        if isPad {
            stack
        } else {
            stack
                .dropdownHost(background: ChromeStyle(background: Settings.shared.readerStyle.background, level: .card)) { (menu: AnnotationSheetMenu) in
                    switch menu {
                    case .export:
                        if let document, !document.isEmpty {
                            if content.isFiltered, let colorFilter {
                                DropdownHeading(title: "\(colorFilter.name) · \(document.count) 条")
                            }
                            DropdownRow(title: "复制为 Markdown", systemImage: "doc.on.doc") {
                                copy(document)
                            }
                            DropdownRow(title: "导出为 Markdown", systemImage: "square.and.arrow.up") {
                                share(document)
                            }
                        }
                    case .annotation(let id):
                        if let annotation = content.annotations.first(where: { $0.id == id }) {
                            if kind == .highlight {
                                let quote = AnnotationExport.quoteText(of: annotation, displayText: session.displayText)
                                let hasNote = !AnnotationExport.noteText(of: annotation).isEmpty
                                if !quote.isEmpty {
                                    DropdownRow(title: "复制原文", systemImage: "doc.on.doc") {
                                        copyText(quote)
                                    }
                                }
                                if hasNote {
                                    DropdownRow(title: "复制原文和笔记", systemImage: "text.quote") {
                                        copyText(
                                            AnnotationExport.singleMarkdown(
                                                of: annotation,
                                                displayText: session.displayText
                                            )
                                        )
                                    }
                                }
                                if !quote.isEmpty || hasNote {
                                    DropdownDivider()
                                }
                            }
                            let title = kind == .bookmark ? "移除书签" : annotation.note.isEmpty ? "移除高亮" : "移除高亮与笔记"
                            DropdownRow(title: title, systemImage: "trash", role: .destructive) {
                                session.deleteAnnotation(id: annotation.id)
                            }
                        }
                    }
                }
        }
    }

    private var phoneExportButton: some View {
        DropdownButton(item: AnnotationSheetMenu.export, alignment: .trailing, size: .standard(224)) { _ in
            Label(copied ? "已复制" : "导出", systemImage: copied ? "checkmark" : "square.and.arrow.up")
                .labelStyle(.iconOnly)
                .mobileIcon(.panelAction)
                .foregroundStyle(copied ? .primary : .secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .animation(.easeOut(duration: 0.14), value: copied)
        .fileSharePresenter(file: $sharedFile)
    }

    private func padExportFooter(document: AnnotationExport.Document, isFiltered: Bool) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Text(padFooterSummary(count: document.count, isFiltered: isFiltered))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
                Spacer(minLength: 0)
                Menu {
                    Button("复制为 Markdown", systemImage: "doc.on.doc") {
                        copy(document)
                    }
                    Button("导出为 Markdown", systemImage: "square.and.arrow.up") {
                        share(document)
                    }
                } label: {
                    Label(copied ? "已复制" : "导出", systemImage: copied ? "checkmark" : "square.and.arrow.up")
                        .mobileIcon(.panelAction)
                        .foregroundStyle(document.isEmpty ? .tertiary : (copied ? .primary : .secondary))
                        .frame(minHeight: PadReaderChrome.target)
                        .padding(.horizontal, 10)
                        .contentShape(.rect)
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
                .disabled(document.isEmpty)
                .animation(.easeOut(duration: 0.14), value: copied)
                .fileSharePresenter(file: $sharedFile)
            }
            .padding(.top, PadReaderChrome.spacing)
        }
    }

    private func padFooterSummary(count: Int, isFiltered: Bool) -> String {
        if isFiltered, let colorFilter {
            return "\(colorFilter.name) · \(count) 条"
        }
        return "共 \(count) 条"
    }

    private func copy(_ document: AnnotationExport.Document) {
        copyText(document.markdown())
    }

    private func copyText(_ text: String) {
        UIPasteboard.general.string = text
        copyTrigger += 1
        copied = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private func share(_ document: AnnotationExport.Document) {
        do {
            sharedFile = try SharedFile.temporary(
                data: document.data(),
                filename: document.filename
            )
        } catch {
            Self.log.error("导出标注失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
