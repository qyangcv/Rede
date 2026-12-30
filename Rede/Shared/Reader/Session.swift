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
    var collapsedTOC: Set<TOCItem.ID> = []
    private(set) var progressRevision = 0
    private(set) var isTraditionalBook = false
    private(set) var chineseConversion: ChineseConversion?
    var publicationNote: PublicationNote?
    let history = JumpHistory()
    private var loadedContentKey: String?
    private var activeCoordinateVersion: String?
    private var modelContext: ModelContext?
    private var store: ProgressStore?
    private var shownPosition: ReadingPosition?
    private var annotationStore: AnnotationStore?
    private var clock: ReadingClock?
    private var detectionTask: Task<Void, Never>?
    private var quoteHighlightTask: Task<Void, Never>?
    private var foreground = false
    private(set) var annotations: [Annotation] = []
    private(set) var mismatchedAnnotations: [Annotation] = []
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
                self?.handleRemoteImport()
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
        let contentKey = book.contentKey
        let coordinateVersion = book.file?.coordinateVersion
        book.lastRead = .now
        let startPosition = validatedStartPosition(
            book.position,
            positionVersion: book.positionCoordinateVersion,
            coordinateVersion: coordinateVersion,
            spineCount: epub.model.spine.count
        )
        installRuntime(for: book, epub: epub, contentKey: contentKey,
                       coordinateVersion: coordinateVersion, startPosition: startPosition,
                       context: context)
    }

    func replaceContentRevision(
        for book: Book,
        context: ModelContext,
        position overridePosition: ReadingPosition? = nil,
        preparsedEpub: EpubBook? = nil
    ) throws {
        let epub = try preparsedEpub ?? book.epub()
        let contentKey = book.contentKey
        let coordinateVersion = book.file?.coordinateVersion

        reader?.onProgress = nil
        reader?.onPageLayout = nil
        reader?.onPublicationNote = nil
        reader?.onLink = nil
        turner?.detach()

        if activeCoordinateVersion == coordinateVersion {
            store?.flush()
        } else {
            store?.discardPending()
        }
        clock?.stop()

        let candidate = overridePosition ?? book.position ?? position
        let candidateVersion = overridePosition != nil ? coordinateVersion : book.positionCoordinateVersion
        let startPosition = validatedStartPosition(
            candidate,
            positionVersion: candidateVersion,
            coordinateVersion: coordinateVersion,
            spineCount: epub.model.spine.count
        )
        installRuntime(for: book, epub: epub, contentKey: contentKey,
                       coordinateVersion: coordinateVersion, startPosition: startPosition,
                       context: context)
    }

    private func installRuntime(for book: Book, epub: EpubBook, contentKey: String,
                                coordinateVersion: String?, startPosition: ReadingPosition?,
                                context: ModelContext) {
        BookSearch.registerCacheKey(contentKey, for: book.id)
        ChapterLengthIndexer.shared.ensure(book, in: context, preparsedEpub: epub)
        let store = ProgressStore(book: book, context: context, coordinateVersion: coordinateVersion)
        let annotationStore = AnnotationStore(bookID: book.id, coordinateVersion: coordinateVersion, context: context)
        let clock = ReadingClock(bookID: book.id, context: context)
        let reader = Reader(book: epub, start: startPosition, conversion: book.chineseConversion)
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
                if self.progressRevision == 1 {
                    BookSearch.prewarm(id: book.id, cacheKey: contentKey, data: try? book.epubData(),
                                       spine: reader.book.model.spine, tocAnchors: reader.tocAnchors)
                }
            }
        }
        reader.onPageLayout = { [weak self, weak reader] viewport, highlights in
            MainActor.assumeIsolated {
                guard let self, let reader, reader === self.reader else { return }
                self.pageViewport = viewport
                self.pageHighlights = highlights
            }
        }
        reader.onPublicationNote = { [weak self, weak reader] note in
            guard let self, let reader, reader === self.reader else { return }
            self.publicationNote = note
        }
        reader.onLink = { [weak self, weak reader] chapter, anchor in
            guard let self, let reader, reader === self.reader else { return }
            self.jump(chapter: chapter, anchor: anchor)
        }

        self.store = store
        self.annotationStore = annotationStore
        self.clock = clock
        self.reader = reader
        self.turner = turner
        self.book = book
        self.modelContext = context
        self.loadedContentKey = contentKey
        self.activeCoordinateVersion = coordinateVersion
        self.position = startPosition
        self.page = nil
        self.pageViewport = nil
        self.pageHighlights = []
        self.chapter = nil
        self.collapsedTOC = []
        self.progressRevision = 0
        self.shownPosition = startPosition
        self.chineseConversion = book.chineseConversion
        self.publicationNote = nil
        cancelQuoteHighlight()
        self.detectionTask?.cancel()
        if let cached = TraditionalBookDetector.cachedResult(bookID: contentKey) {
            self.isTraditionalBook = cached
            self.detectionTask = nil
        } else {
            self.isTraditionalBook = false
            let id = book.id
            let expectedKey = contentKey
            let data = try? book.epubData()
            self.detectionTask = data.map { epubData in
                Task { [weak self] in
                    let detected = await TraditionalBookDetector.detect(bookID: expectedKey, epubData: epubData)
                    guard !Task.isCancelled, let self,
                          self.book?.id == id,
                          self.loadedContentKey == expectedKey else { return }
                    self.isTraditionalBook = detected
                }
            }
        }
        history.clear()
        pushAnnotations()
        clock.setForeground(foreground)
    }

    private func validatedStartPosition(_ position: ReadingPosition?, positionVersion: String?,
                                        coordinateVersion: String?, spineCount: Int) -> ReadingPosition? {
        guard spineCount > 0, let position else { return nil }
        let clampedChapter = min(max(0, position.chapter), spineCount - 1)
        if positionVersion == coordinateVersion, position.chapter == clampedChapter {
            return position
        }
        return ReadingPosition(chapter: clampedChapter, offset: 0, total: 0, ratio: 0)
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
        mismatchedAnnotations = []
        modelContext = nil
        loadedContentKey = nil
        activeCoordinateVersion = nil
        publicationNote = nil
        reader = nil
        turner = nil
        book = nil
        position = nil
        page = nil
        pageViewport = nil
        pageHighlights = []
        chapter = nil
        collapsedTOC = []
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
            if !rebindDeletedBookIfNeeded() {
                followRemoteProgress()
            }
        } else {
            store?.flush()
        }
        clock?.setForeground(foreground)
    }

    @discardableResult
    private func rebindDeletedBookIfNeeded() -> Bool {
        guard let book, book.isDeleted || book.modelContext == nil else { return false }
        guard let context = book.modelContext ?? modelContext else { return true }
        let id = book.id
        if let matches = try? context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })) {
            let survivors = matches.filter { !$0.isDeleted && $0.file != nil }
            if survivors.count == 1, let survivor = survivors.first {
                try? replaceContentRevision(for: survivor, context: context)
            }
        }
        return true
    }

    private func handleRemoteImport() {
        if rebindDeletedBookIfNeeded() { return }
        guard let book, let context = book.modelContext else { return }
        if book.contentKey != loadedContentKey || book.file?.coordinateVersion != activeCoordinateVersion {
            try? replaceContentRevision(for: book, context: context)
            return
        }
        followRemoteProgress()
        followRemoteChineseConversion()
        pushAnnotations()
    }

    private func followRemoteProgress() {
        guard let reader, store?.pending == nil, let book, book.modelContext != nil,
              book.positionCoordinateVersion == activeCoordinateVersion,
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
        annotations.first { $0.id == id } ?? mismatchedAnnotations.first { $0.id == id }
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

    private func prepareJump(chapter: Int, offset: Int) -> Reader? {
        guard let reader else { return nil }
        cancelQuoteHighlight()
        if reader.position?.chapter != chapter || reader.position?.offset != offset {
            recordJump()
        }
        return reader
    }

    func jump(to position: ReadingPosition) {
        prepareJump(chapter: position.chapter, offset: position.offset)?.go(to: position)
    }

    func jump(to annotation: Annotation) {
        guard reader != nil, annotation.coordinateVersion == activeCoordinateVersion else { return }
        jump(to: ReadingPosition(chapter: annotation.chapter, offset: annotation.start, total: 0, ratio: 0))
    }

    func jump(to quote: AIQuoteAnchor) {
        guard let reader = prepareJump(chapter: quote.chapter, offset: quote.start) else { return }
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
        prepareJump(chapter: chapter, offset: start)?.showSearchHit(chapter: chapter, start: start, end: end)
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
    }

    func progress(of annotation: Annotation) -> Double? {
        book?.progress(chapter: annotation.chapter, offset: annotation.start)
    }

    private func pushAnnotations() {
        guard let reader, let annotationStore else { return }
        let all = annotationStore.annotations().filter { $0.kind != nil }
        let version = activeCoordinateVersion
        let matched = all.filter { $0.coordinateVersion == version }
        let mismatched = all.filter { $0.coordinateVersion != version }
        annotations = matched
        mismatchedAnnotations = mismatched
        let marks = matched.compactMap { AnnotationMark($0) }
        guard marks != reader.annotations else { return }
        reader.setAnnotations(marks)
        turner?.pages?.setAnnotations(marks)
    }
}

