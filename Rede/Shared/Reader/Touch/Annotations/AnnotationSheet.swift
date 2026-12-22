#if os(iOS)
import SwiftUI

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
            .frame(minHeight: UIDevice.current.userInterfaceIdiom == .pad ? 48 : nil)
            .padding(.vertical, UIDevice.current.userInterfaceIdiom == .pad ? 0 : 10)
            Divider()
        }
    }
}

struct AnnotationSheet: View {
    @Environment(ReaderSession.self) private var session
    @Binding var kind: Annotation.Kind
    let onSelect: (Annotation) -> Void
    @State private var colorFilter: HighlightColor?

    private var bookmarkButton: some View {
        Button(action: session.toggleBookmark) {
            Label(session.isBookmarked ? "移除书签" : "添加书签",
                  systemImage: session.isBookmarked ? "bookmark.fill" : "bookmark")
                .font(.subheadline)
                .frame(minWidth: 44)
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
        VStack(spacing: 0) {
            if UIDevice.current.userInterfaceIdiom == .pad {
                kindPicker
                    .padding(.horizontal, 8)
                    .frame(minHeight: 56)
            } else {
                PanelHeader(title: "标注") {
                    if kind == .bookmark { bookmarkButton }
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
                           onDelete: { session.deleteAnnotation(id: $0.id) })
        }
        .dropdownHost(background: ChromeStyle(background: Settings.shared.readerStyle.background, level: .card)) { (id: String) in
            if let annotation = content.annotations.first(where: { $0.id == id }) {
                let title = kind == .bookmark ? "移除书签" : annotation.note.isEmpty ? "移除高亮" : "移除高亮与笔记"
                DropdownRow(title: title, systemImage: "trash", role: .destructive) {
                    session.deleteAnnotation(id: annotation.id)
                }
            }
        }
        .onChange(of: session.highlights.isEmpty) { _, isEmpty in
            if isEmpty { colorFilter = nil }
        }
    }
}
#endif
