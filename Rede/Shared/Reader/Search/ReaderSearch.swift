import Foundation
import Observation

@Observable
final class ReaderSearch {
    private(set) var query = ""
    private(set) var index: BookSearch?
    private(set) var hits: [BookSearch.Hit] = []
    private(set) var titles: [String] = []
    private(set) var failure: String?
    private(set) var searching = false
    private(set) var length = 0
    private(set) var selected: Int?
    var scrollID: Int?
    #if os(macOS)
    var focusRequest = 0
    #endif
    @ObservationIgnored private var queryKey: String?
    @ObservationIgnored private weak var preparedReader: Reader?
    @ObservationIgnored private var loadedContentKey: String?
    @ObservationIgnored private var loadedReaderID: ObjectIdentifier?
    @ObservationIgnored private var resultsContentKey: String?
    @ObservationIgnored private var resultsReaderID: ObjectIdentifier?
    @ObservationIgnored private var baseIndex: BookSearch?
    @ObservationIgnored private var conversion: ChineseConversion?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var conversionTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?

    func prepare(book: Book, reader: Reader, conversion: ChineseConversion?) {
        let contentKey = book.contentKey
        let readerID = ObjectIdentifier(reader)
        let key = ReaderToolState.searchKey(book.id)
        if queryKey != key {
            queryKey = key
            query = UserDefaults.standard.string(forKey: key) ?? ""
        }
        if loadedContentKey != contentKey || loadedReaderID != readerID || preparedReader !== reader {
            invalidateIndex()
            loadedContentKey = contentKey
            loadedReaderID = readerID
            preparedReader = reader
        }
        if baseIndex != nil {
            setConversion(conversion, reader: reader)
            if index == nil && conversionTask == nil { applyConversion() }
            return
        }
        self.conversion = conversion
        guard preparation == nil else { return }
        failure = nil
        updateTitles(reader: reader, conversion: conversion)
        let expectedKey = contentKey
        let expectedReaderID = readerID
        preparation = Task {
            defer {
                if loadedContentKey == expectedKey, loadedReaderID == expectedReaderID {
                    preparation = nil
                }
            }
            do {
                let data = try book.epubData()
                let prepared = try await BookSearch.prepare(id: book.id, cacheKey: expectedKey, data: data,
                                                            spine: reader.book.model.spine,
                                                            tocAnchors: reader.tocAnchors)
                try Task.checkCancellation()
                guard loadedContentKey == expectedKey, loadedReaderID == expectedReaderID else { return }
                baseIndex = prepared
                applyConversion()
            } catch {
                guard !Task.isCancelled,
                      loadedContentKey == expectedKey,
                      loadedReaderID == expectedReaderID else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func invalidateIndex() {
        preparation?.cancel()
        preparation = nil
        conversionTask?.cancel()
        conversionTask = nil
        task?.cancel()
        task = nil
        baseIndex = nil
        index = nil
        hits = []
        preparedReader = nil
        resultsContentKey = nil
        resultsReaderID = nil
        selected = nil
        scrollID = nil
        searching = false
        failure = nil
    }

    func setConversion(_ conversion: ChineseConversion?, reader: Reader) {
        guard self.conversion != conversion else { return }
        self.conversion = conversion
        guard preparation != nil || baseIndex != nil else { return }
        updateTitles(reader: reader, conversion: conversion)
        applyConversion()
    }

    private func applyConversion() {
        guard let baseIndex else { return }
        conversionTask?.cancel()
        index = nil
        failure = nil
        runQuery()
        conversionTask = Task { [conversion] in
            defer { if !Task.isCancelled { conversionTask = nil } }
            do {
                let active = try await baseIndex.applying(conversion)
                try Task.checkCancellation()
                index = active
                runQuery()
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func updateTitles(reader: Reader, conversion: ChineseConversion?) {
        let names = Dictionary(reader.toc.map { ($0.entry.path, $0.entry.title) },
                               uniquingKeysWith: { first, _ in first })
        let spine = reader.book.model.spine
        titles = spine.enumerated().map { i, item in
            if let title = names[item.path], !title.isEmpty { return title }
            let fallback = "第 \(i + 1) 节"
            return conversion?.convert(fallback) ?? fallback
        }
    }

    func update(_ text: String, reader: Reader) {
        guard !text.utf16.elementsEqual(query.utf16) else { return }
        query = text
        if let queryKey {
            UserDefaults.standard.set(text.isEmpty ? nil : text, forKey: queryKey)
        }
        reader.clearSearchHit()
        runQuery()
    }

    private func runQuery() {
        task?.cancel()
        selected = nil
        scrollID = nil
        hits = []
        resultsContentKey = nil
        resultsReaderID = nil
        length = query.utf16.count
        searching = false
        guard let index else { return }
        failure = nil
        guard !query.isEmpty else { return }
        searching = true
        let expectedKey = loadedContentKey
        let expectedReaderID = loadedReaderID
        task = Task { [query] in
            do {
                let result = try await index.search(query)
                try Task.checkCancellation()
                guard loadedContentKey == expectedKey, loadedReaderID == expectedReaderID else { return }
                hits = result
                resultsContentKey = expectedKey
                resultsReaderID = expectedReaderID
                searching = false
            } catch is CancellationError {
            } catch {
                guard loadedContentKey == expectedKey, loadedReaderID == expectedReaderID else { return }
                failure = error.localizedDescription
                searching = false
            }
        }
    }

    func cancel() {
        preparation?.cancel()
        conversionTask?.cancel()
        task?.cancel()
    }

    func adjacent(_ step: Int) -> Int? {
        guard !hits.isEmpty else { return nil }
        guard let selected else { return step > 0 ? 0 : hits.count - 1 }
        return (selected + step + hits.count) % hits.count
    }

    func chooseHit(_ row: Int) -> (chapter: Int, range: Range<Int>)? {
        guard let index,
              let preparedReader,
              ObjectIdentifier(preparedReader) == loadedReaderID,
              hits.indices.contains(row),
              resultsContentKey == loadedContentKey,
              resultsReaderID == loadedReaderID else { return nil }
        select(row)
        let hit = hits[row]
        return (hit.chapter, index.range(of: hit, length: length))
    }

    func select(_ row: Int) {
        selected = row
        scrollID = row
    }
}
