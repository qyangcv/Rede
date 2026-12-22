import SwiftUI

struct AnnotationPanel: View {
    let toc: [TOCItem]
    let bookmarks: [Annotation]
    let highlights: [Annotation]
    @Binding var kind: Annotation.Kind
    let progress: (Annotation) -> Double?
    var displayText: (String) -> String = { $0 }
    let onSelect: (Annotation) -> Void
    let onDelete: (Annotation) -> Void

    @State private var colorFilter: HighlightColor?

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
        }
        .onChange(of: highlights.isEmpty) { _, isEmpty in
            if isEmpty { colorFilter = nil }
        }
    }
}
