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
    @ObservationIgnored private var baseIndex: BookSearch?
    @ObservationIgnored private var conversion: ChineseConversion?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var conversionTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?

    func prepare(book: Book, reader: Reader, conversion: ChineseConversion?) {
        if queryKey == nil {
            let key = ReaderToolState.searchKey(book.id)
            queryKey = key
            query = UserDefaults.standard.string(forKey: key) ?? ""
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
        preparation = Task {
            defer { preparation = nil }
            do {
                let prepared = try await BookSearch.prepare(id: book.id, data: book.epubData(),
                                                            spine: reader.book.model.spine,
                                                            tocAnchors: reader.tocAnchors)
                try Task.checkCancellation()
                baseIndex = prepared
                applyConversion()
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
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
        length = query.utf16.count
        searching = false
        guard let index else { return }
        failure = nil
        guard !query.isEmpty else { return }
        searching = true
        task = Task { [query] in
            do {
                let result = try await index.search(query)
                try Task.checkCancellation()
                hits = result
                searching = false
            } catch is CancellationError {
            } catch {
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
        guard let index, hits.indices.contains(row) else { return nil }
        select(row)
        let hit = hits[row]
        return (hit.chapter, index.range(of: hit, length: length))
    }

    func select(_ row: Int) {
        selected = row
        scrollID = row
    }
}
