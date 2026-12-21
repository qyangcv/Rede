struct AnnotationSections {
    struct Section: Identifiable {
        let id: String
        let chapter: EpubTocEntry?
        var annotations: [Annotation]

        var title: String? { chapter?.title }
    }

    let annotations: [Annotation]
    let sections: [Section]
    let showsColorFilter: Bool
    let isFiltered: Bool

    init(toc: [TOCItem], bookmarks: [Annotation], highlights: [Annotation],
         kind: Annotation.Kind, colorFilter: HighlightColor?) {
        showsColorFilter = kind == .highlight && !highlights.isEmpty
        isFiltered = showsColorFilter && colorFilter != nil
        if kind == .bookmark {
            annotations = bookmarks
        } else if let colorFilter {
            annotations = highlights.filter { $0.highlightColor == colorFilter }
        } else {
            annotations = highlights
        }

        let chapters = Dictionary(uniqueKeysWithValues: toc.compactMap { item in
            item.path.first.map { (item.id, $0) }
        })
        var sections: [Section] = []
        for annotation in annotations {
            let chapter = annotation.tocID.flatMap { chapters[$0] }.flatMap { $0.title.isEmpty ? nil : $0 }
            if sections.isEmpty || sections[sections.count - 1].chapter?.id != chapter?.id {
                sections.append(Section(id: annotation.id, chapter: chapter, annotations: []))
            }
            sections[sections.count - 1].annotations.append(annotation)
        }
        self.sections = sections
    }
}
