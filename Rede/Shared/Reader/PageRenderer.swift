import Foundation
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

struct RenderedPage {
    let image: PlatformImage
    let position: ReadingPosition
    let page: PageInfo
    let chapter: TOCItem?
}

final class PageRenderer {
    private static let depth = 3

    let readers: [PageDirection: Reader]
    var onCurrent: ((RenderedPage) -> Void)?
    var onReset: (() -> Void)?
    var onFill: ((PageDirection) -> Void)?
    private var window: [RenderedPage] = []
    private var center = 0
    private var rendering: Set<PageDirection> = []
    private let main: Reader
    private let followsMain: Bool
    private var ready: Set<PageDirection> = []
    private var generation = 0
    private var pendingAnchor: (position: ReadingPosition, task: Task<Void, Never>)?
    private var offscreenAnchor: (ReadingPosition, PageInfo, TOCItem?)?
    private var deferredPreparation: (ReadingPosition, PageInfo, TOCItem?, ProgressReport.Source)?
    var isSuspended = false {
        didSet {
            guard !isSuspended, let (position, page, chapter, source) = deferredPreparation else { return }
            deferredPreparation = nil
            prepare(position, page: page, chapter: chapter, source: source)
        }
    }

    var anchor: RenderedPage? {
        window.indices.contains(center) ? window[center] : nil
    }

    init(main: Reader, followsMain: Bool = false) {
        self.main = main
        self.followsMain = followsMain
        readers = Dictionary(uniqueKeysWithValues: PageDirection.allCases.map {
            ($0, Reader(book: main.book, start: main.position, conversion: main.conversion))
        })
        for (direction, reader) in readers {
            reader.setAnnotations(main.annotations)
            reader.onProgress = { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.ready.insert(direction).inserted else { return }
                    self.fill(direction)
                }
            }
        }
    }

    func open(style: [String: String]) {
        for reader in readers.values { reader.open(style: style) }
    }

    func apply(_ style: [String: String]) {
        invalidate()
        for reader in readers.values { reader.apply(style) }
    }

    func setAnnotations(_ marks: [AnnotationMark]) {
        invalidate()
        for reader in readers.values { reader.setAnnotations(marks) }
    }

    func setConversion(_ conversion: ChineseConversion?) {
        invalidate()
        for reader in readers.values { reader.setConversion(conversion) }
    }

    func invalidate() {
        generation += 1
        pendingAnchor?.task.cancel()
        pendingAnchor = nil
        deferredPreparation = nil
        offscreenAnchor = nil
        window = []
        center = 0
        onReset?()
    }

    func prepare(_ position: ReadingPosition, page: PageInfo, chapter: TOCItem?, source: ProgressReport.Source) {
        if !followsMain && source == .turn { return }
        if isSuspended {
            deferredPreparation = (position, page, chapter, source)
            return
        }
        if let index = index(of: position), window[index].page == page {
            if source == .jump { onReset?() }
            guard index != center, followsMain || source == .jump else { return }
            let current = window[index]
            move(to: current)
            onCurrent?(current)
            return
        }
        invalidate()
        if main.reportedSearchHit {
            offscreenAnchor = (position, page, chapter)
            for direction in PageDirection.allCases { fill(direction) }
            return
        }
        let generation = generation
        let task = Task { [weak self, main] in
            guard !Task.isCancelled else { return }
            let image = await main.snapshot()
            guard let self, generation == self.generation else { return }
            pendingAnchor = nil
            guard let image else { return }
            installAnchor(RenderedPage(image: image, position: position, page: page, chapter: chapter))
        }
        if !followsMain {
            pendingAnchor = (position, task)
            for direction in PageDirection.allCases { fill(direction) }
        }
    }

    func isPreparing(_ direction: PageDirection) -> Bool {
        window.isEmpty || !ready.contains(direction) || rendering.contains(direction)
    }

    func neighbor(of page: RenderedPage, _ direction: PageDirection) -> RenderedPage? {
        guard let i = index(of: page.position) else { return nil }
        let j = i + direction.step
        return window.indices.contains(j) ? window[j] : nil
    }

    func move(to page: RenderedPage) {
        guard let i = index(of: page.position) else { return }
        let lower = max(0, i - Self.depth)
        window = Array(window[lower..<min(window.count, i + Self.depth + 1)])
        center = i - lower
        for direction in PageDirection.allCases { fill(direction) }
    }

    private func index(of position: ReadingPosition) -> Int? {
        window.firstIndex { $0.position == position }
    }

    private func installAnchor(_ current: RenderedPage) {
        window = [current]
        onCurrent?(current)
        for direction in PageDirection.allCases { fill(direction) }
    }

    private func fill(_ direction: PageDirection) {
        guard ready.contains(direction), !rendering.contains(direction),
              let reader = readers[direction] else { return }
        if let (position, page, chapter) = offscreenAnchor {
            offscreenAnchor = nil
            let generation = generation
            rendering.insert(direction)
            Task {
                let anchor = await reader.peek(from: position, step: 0)
                rendering.remove(direction)
                guard generation == self.generation else {
                    fill(direction)
                    return
                }
                guard let image = anchor?.image else { return }
                installAnchor(RenderedPage(image: image, position: position, page: page, chapter: chapter))
            }
            return
        }
        let count = direction == .next ? window.count - 1 - center : center
        let edge = direction == .next ? window.last : window.first
        guard count < Self.depth, let from = edge?.position ?? pendingAnchor?.position else { return }
        let anchorTask = pendingAnchor?.task
        let generation = generation
        rendering.insert(direction)
        Task {
            let page = generation == self.generation ? await reader.peek(from: from, step: direction.step) : nil
            if generation == self.generation { await anchorTask?.value }
            rendering.remove(direction)
            let end = direction == .next ? window.last : window.first
            let valid = generation == self.generation && end?.position == from
            if valid, let page {
                if direction == .next {
                    window.append(page)
                } else {
                    window.insert(page, at: 0)
                    center += 1
                }
            }
            if valid { onFill?(direction) }
            if !valid || page != nil { fill(direction) }
        }
    }
}
