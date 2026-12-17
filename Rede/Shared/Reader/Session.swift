import Foundation
import Observation
import SwiftData

@Observable
final class ReaderSession {
    private(set) var reader: Reader?
    private(set) var turner: (any PageTurner)?
    private(set) var book: Book?
    private(set) var position: ReadingPosition?
    private(set) var page: PageInfo?
    private(set) var pageViewport: PageViewport?
    private(set) var pageHighlights: [PageHighlightAnchor] = []
    private(set) var chapter: TOCItem?
    private(set) var progressRevision = 0
    private(set) var isTraditionalBook = false
    private(set) var chineseConversion: ChineseConversion?
    var publicationNote: PublicationNote?
    let history = JumpHistory()
    private(set) var jumpCount = 0
    private var store: ProgressStore?
    private var shownPosition: ReadingPosition?
    private var annotationStore: AnnotationStore?
    private var clock: ReadingClock?
    private var detectionTask: Task<Void, Never>?
    private var quoteHighlightTask: Task<Void, Never>?
    private var foreground = false
    private(set) var annotations: [Annotation] = []
    private var importObserver: NSObjectProtocol?

    var bookmarks: [Annotation] { annotations.filter { $0.kind == .bookmark } }
    var highlights: [Annotation] { annotations.filter { $0.kind == .highlight } }
    var isBookmarked: Bool { !(page?.bookmarks.isEmpty ?? true) }
    var canBookmark: Bool { page?.start != nil }
    var showsChineseConversion: Bool { isTraditionalBook || chineseConversion != nil }
    var toc: [TOCItem] { reader?.toc ?? [] }

    func displayText(_ text: String) -> String {
        chineseConversion?.convert(text) ?? text
    }

    init() {
        importObserver = NotificationCenter.default.addObserver(
            forName: SyncMonitor.didImport, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followRemoteProgress()
                self?.followRemoteChineseConversion()
                self?.pushAnnotations()
            }
        }
    }

    isolated deinit {
        quoteHighlightTask?.cancel()
        if let importObserver {
            NotificationCenter.default.removeObserver(importObserver)
        }
    }

    func open(_ book: Book, context: ModelContext) throws {
        if self.book?.id == book.id, reader != nil { return }
        flush()

        let epub = try book.epub()
        book.lastRead = .now
        ChapterLengthIndexer.shared.ensure(book, in: context)
        let store = ProgressStore(book: book, context: context)
        let annotationStore = AnnotationStore(bookID: book.id, context: context)
        let clock = ReadingClock(bookID: book.id, context: context)
        let reader = Reader(book: epub, start: book.position, conversion: book.chineseConversion)
        let turner = Settings.shared.pageTransition.makeTurner(reader: reader)
        reader.onProgress = { [weak self, weak reader] report, chapter in
            MainActor.assumeIsolated {
                guard let self, let reader, reader === self.reader else { return }
                let position = report.position
                if report.source == .turn || report.source == .jump {
                    self.shownPosition = position
                    store.record(position, immediately: !self.foreground)
                    clock.record(position)
                }
                let source: ProgressReport.Source = report.source == .remote ? .jump : report.source
                self.turner?.pages?.prepare(position, page: report.page, chapter: chapter, source: source)
                self.position = position
                self.page = report.page
                self.chapter = chapter
                self.progressRevision += 1
            }
        }
        reader.onPageLayout = { [weak self] viewport, highlights in
            MainActor.assumeIsolated {
                self?.pageViewport = viewport
                self?.pageHighlights = highlights
            }
        }
        reader.onPublicationNote = { [weak self] note in
            self?.publicationNote = note
        }
        reader.onLink = { [weak self] chapter, anchor in
            self?.jump(chapter: chapter, anchor: anchor)
        }

        self.store = store
        self.annotationStore = annotationStore
        self.clock = clock
        self.reader = reader
        self.turner = turner
        self.book = book
        self.position = book.position
        self.page = nil
        self.pageViewport = nil
        self.pageHighlights = []
        self.chapter = nil
        self.progressRevision = 0
        self.shownPosition = book.position
        self.chineseConversion = book.chineseConversion
        cancelQuoteHighlight()
        self.detectionTask?.cancel()
        if let cached = TraditionalBookDetector.cachedResult(bookID: book.id) {
            self.isTraditionalBook = cached
            self.detectionTask = nil
        } else {
            self.isTraditionalBook = false
            let id = book.id
            let data = try? book.epubData()
            self.detectionTask = data.map { epubData in
                Task { [weak self] in
                    let detected = await TraditionalBookDetector.detect(bookID: id, epubData: epubData)
                    guard !Task.isCancelled, let self, self.book?.id == id else { return }
                    self.isTraditionalBook = detected
                }
            }
        }
        history.clear()
        pushAnnotations()
        clock.setForeground(foreground)
    }

    func flush() {
        store?.flush()
        clock?.stop()
    }

    func close() {
        flush()
        cancelQuoteHighlight()
        detectionTask?.cancel()
        detectionTask = nil
        clock = nil
        foreground = false
        store = nil
        annotationStore = nil
        annotations = []
        publicationNote = nil
        reader = nil
        turner = nil
        book = nil
        position = nil
        page = nil
        pageViewport = nil
        pageHighlights = []
        chapter = nil
        progressRevision = 0
        isTraditionalBook = false
        chineseConversion = nil
        shownPosition = nil
        history.clear()
    }

    func setTransition(_ transition: PageTransition) {
        guard let reader else { return }
        turner?.detach()
        let turner = transition.makeTurner(reader: reader)
        if let position = reader.position, let page {
            turner.pages?.prepare(position, page: page, chapter: chapter, source: .layout)
        }
        self.turner = turner
    }

    func setForeground(_ foreground: Bool) {
        self.foreground = foreground
        if foreground {
            followRemoteProgress()
        } else {
            store?.flush()
        }
        clock?.setForeground(foreground)
    }

    private func followRemoteProgress() {
        guard let reader, store?.pending == nil, let book, book.modelContext != nil,
              let position = book.position, position != shownPosition else { return }
        shownPosition = position
        reader.restore(position)
    }

    private func followRemoteChineseConversion() {
        guard let book, book.modelContext != nil else { return }
        let remote = book.chineseConversion
        guard remote != chineseConversion else { return }
        applyChineseConversion(remote)
    }

    func setChineseConversion(_ conversion: ChineseConversion?, context: ModelContext) {
        guard let book, chineseConversion != conversion else { return }
        book.chineseConversion = conversion
        try? context.save()
        applyChineseConversion(conversion)
    }

    private func applyChineseConversion(_ conversion: ChineseConversion?) {
        reader?.setConversion(conversion)
        turner?.pages?.setConversion(conversion)
        chineseConversion = conversion
        if let position {
            chapter = reader?.tocItem(at: position.offset) ?? chapter
        }
    }

    func toggleBookmark() {
        guard let annotationStore, let page, let reader, let position = reader.position else { return }
        if page.bookmarks.isEmpty {
            guard let start = page.start else { return }
            annotationStore.addBookmark(chapter: position.chapter, offset: start, text: page.excerpt,
                                        tocID: reader.tocItem(at: start)?.id)
        } else {
            annotationStore.delete(ids: page.bookmarks)
        }
        pushAnnotations()
    }

    func perform(_ action: AnnotationAction, editNote: @escaping (String, CGRect) -> Void) {
        switch action {
        case .highlightSelection(let color):
            Settings.shared.highlightColor = color
            highlightSelection(color: color)
        case .noteSelection(let color):
            Settings.shared.highlightColor = color
            highlightSelection(color: color, then: editNote)
        case .setColor(let id, let color):
            if let annotation = annotation(id: id) {
                setColor(color, of: annotation)
            }
        case .editNote(let hit):
            editNote(hit.id, hit.rect.cgRect)
        case .delete(let id):
            deleteAnnotation(id: id)
        }
    }

    private func highlightSelection(color: HighlightColor, then created: ((String, CGRect) -> Void)? = nil) {
        guard let reader, let annotationStore else { return }
        Task {
            guard let selection = await reader.takeSelection(), self.reader === reader else { return }
            let tocID = reader.tocItem(chapter: selection.chapter, offset: selection.start, anchors: selection.anchors)?.id
            let annotation = annotationStore.addHighlight(selection, color: color, tocID: tocID)
            pushAnnotations()
            created?(annotation.id, selection.rect.cgRect)
        }
    }

    func annotation(id: String) -> Annotation? {
        annotations.first { $0.id == id }
    }

    func setColor(_ color: HighlightColor, of annotation: Annotation) {
        Settings.shared.highlightColor = color
        annotationStore?.setColor(color, of: annotation)
        pushAnnotations()
    }

    func setNote(_ note: String, of annotation: Annotation) {
        annotationStore?.setNote(note.trimmingCharacters(in: .whitespacesAndNewlines), of: annotation)
        pushAnnotations()
    }

    func deleteAnnotation(id: String) {
        annotationStore?.delete(ids: [id])
        pushAnnotations()
    }

    func go(to annotation: Annotation) {
        jump(to: annotation)
    }

    private func cancelQuoteHighlight() {
        quoteHighlightTask?.cancel()
        quoteHighlightTask = nil
    }

    func chapterTitle(chapter: Int, offset: Int) -> String? {
        _ = chineseConversion
        guard let reader else { return nil }
        let item = if reader.position?.chapter == chapter {
            reader.tocItem(at: offset)
        } else {
            reader.tocItem(chapter: chapter, offset: offset, anchors: [:])
        }
        guard let title = item?.entry.title, !title.isEmpty else { return nil }
        return title
    }

    func jump(to entry: EpubTocEntry) {
        guard let reader else { return }
        cancelQuoteHighlight()
        recordJump()
        reader.go(to: entry)
    }

    func jump(to position: ReadingPosition) {
        guard let reader else { return }
        cancelQuoteHighlight()
        if reader.position?.chapter != position.chapter || reader.position?.offset != position.offset {
            recordJump()
        }
        reader.go(to: position)
    }

    func jump(to annotation: Annotation) {
        guard let reader else { return }
        cancelQuoteHighlight()
        if reader.position?.chapter != annotation.chapter || reader.position?.offset != annotation.start {
            recordJump()
        }
        reader.go(to: ReadingPosition(chapter: annotation.chapter, offset: annotation.start, total: 0, ratio: 0))
    }

    func jump(to quote: AIQuoteAnchor) {
        guard let reader else { return }
        cancelQuoteHighlight()
        if reader.position?.chapter != quote.chapter || reader.position?.offset != quote.start {
            recordJump()
        }
        guard quote.end > quote.start else {
            reader.go(to: ReadingPosition(chapter: quote.chapter, offset: quote.start, total: 0, ratio: 0))
            return
        }
        reader.showSearchHit(chapter: quote.chapter, start: quote.start, end: quote.end)
        quoteHighlightTask = Task { [weak self, weak reader] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self, self.reader === reader else { return }
            reader?.clearSearchHit()
            self.quoteHighlightTask = nil
        }
    }

    func quoteFromSelection() async -> AIQuoteAnchor? {
        guard let reader else { return nil }
        guard let selection = await reader.takeSelection(), self.reader === reader else { return nil }
        let title = reader.tocItem(chapter: selection.chapter, offset: selection.start, anchors: selection.anchors)?.entry.title
        return AIQuoteAnchor(
            text: displayText(selection.text),
            chapter: selection.chapter,
            start: selection.start,
            end: selection.end,
            chapterTitle: title
        )
    }

    func quoteFromHighlight(id: String) -> AIQuoteAnchor? {
        guard let annotation = annotation(id: id) else { return nil }
        let title = toc.first { $0.id == annotation.tocID }?.entry.title
            ?? chapterTitle(chapter: annotation.chapter, offset: annotation.start)
        return AIQuoteAnchor(
            text: displayText(annotation.text),
            chapter: annotation.chapter,
            start: annotation.start,
            end: annotation.end,
            chapterTitle: title
        )
    }

    func aiBookSnapshot() -> AIBookSnapshot? {
        guard let book, let reader, let data = try? book.epubData() else { return nil }
        let spine = reader.book.model.spine
        let spineByPath = Dictionary(uniqueKeysWithValues: spine.enumerated().map { ($1.path, $0) })
        var anchorsByPath: [String: [String]] = [:]
        let tocEntries: [AIBookSnapshot.TOCEntry] = toc.map { item in
            if let fragment = item.entry.fragment {
                anchorsByPath[item.entry.path, default: []].append(fragment)
            }
            return AIBookSnapshot.TOCEntry(
                title: item.entry.title,
                depth: item.depth,
                chapterIndex: spineByPath[item.entry.path],
                fragment: item.entry.fragment
            )
        }
        let tocAnchors = spine.map { anchorsByPath[$0.path] ?? [] }
        let breadcrumb = chapter?.path.map(\.title).joined(separator: " > ")
        let annotationItems = annotations.compactMap { item -> AIBookSnapshot.AnnotationItem? in
            guard let kind = item.kind else { return nil }
            return AIBookSnapshot.AnnotationItem(
                kind: kind.rawValue,
                chapter: item.chapter,
                start: item.start,
                end: item.end,
                text: displayText(item.text),
                note: item.note
            )
        }
        return AIBookSnapshot(
            bookID: book.id,
            title: displayText(book.name),
            author: displayText(book.author),
            chapterLengths: book.chapterLengths,
            toc: tocEntries,
            currentBreadcrumb: breadcrumb,
            currentChapter: position?.chapter,
            currentOffset: position?.offset,
            progressText: book.progressText,
            epubData: data,
            spine: spine,
            tocAnchors: tocAnchors,
            conversion: chineseConversion,
            annotations: annotationItems
        )
    }

    func openPublicationNote(_ note: PublicationNote) {
        guard let chapter = note.chapter else { return }
        publicationNote = nil
        jump(chapter: chapter, anchor: note.anchor)
    }

    func jump(chapter: Int, anchor: String?) {
        guard let reader else { return }
        cancelQuoteHighlight()
        recordJump()
        reader.jump(chapter: chapter, anchor: anchor)
    }

    func jump(toSearchHit chapter: Int, start: Int, end: Int) {
        guard let reader else { return }
        cancelQuoteHighlight()
        if reader.position?.chapter != chapter || reader.position?.offset != start {
            recordJump()
        }
        reader.showSearchHit(chapter: chapter, start: start, end: end)
    }

    func goBack() {
        guard let reader, let target = history.goBack(from: currentJumpEntry()) else { return }
        cancelQuoteHighlight()
        reader.go(to: target.position)
    }

    func goForward() {
        guard let reader, let target = history.goForward(from: currentJumpEntry()) else { return }
        cancelQuoteHighlight()
        reader.go(to: target.position)
    }

    func goBack(to id: JumpEntry.ID) {
        guard let reader, let target = history.goBack(to: id, from: currentJumpEntry()) else { return }
        reader.go(to: target.position)
    }

    func goForward(to id: JumpEntry.ID) {
        guard let reader, let target = history.goForward(to: id, from: currentJumpEntry()) else { return }
        reader.go(to: target.position)
    }

    private func currentJumpEntry() -> JumpEntry? {
        guard let position = reader?.position else { return nil }
        return JumpEntry(
            position: position,
            chapterTitle: chapter?.entry.title,
            page: page?.page,
            pageCount: page?.pageCount
        )
    }

    private func recordJump() {
        guard let entry = currentJumpEntry() else { return }
        history.record(entry)
        jumpCount += 1
    }

    func progress(of annotation: Annotation) -> Double? {
        book?.progress(chapter: annotation.chapter, offset: annotation.start)
    }

    private func pushAnnotations() {
        guard let reader, let annotationStore else { return }
        let all = annotationStore.annotations().filter { $0.kind != nil }
        annotations = all
        let marks = all.compactMap { AnnotationMark($0) }
        guard marks != reader.annotations else { return }
        reader.setAnnotations(marks)
        turner?.pages?.setAnnotations(marks)
    }
}

