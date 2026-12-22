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
    private struct Target {
        let position: ReadingPosition
        let page: PageInfo
        let chapter: TOCItem?
        let offscreen: Bool
    }

    private static let depth = 3

    let readers: [PageDirection: Reader]
    var onCurrent: ((RenderedPage) -> Void)?
    var onReset: (() -> Void)?
    var onFill: ((PageDirection) -> Void)?
    private var window: [RenderedPage] = []
    private var center = 0
    private let main: Reader
    private let followsMain: Bool
    private var size: CGSize = .zero
    private var ready: Set<PageDirection> = []
    private var target: Target?
    private var pendingAnchor: Task<Void, Never>?
    private var rendering: [PageDirection: Task<Void, Never>] = [:]

    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended {
                cancelRendering()
                if !followsMain { onReset?() }
            } else {
                requestPages()
            }
        }
    }

    var anchor: RenderedPage? {
        if window.indices.contains(center) { return window[center] }
        if followsMain { requestPages() }
        return nil
    }

    init(main: Reader, followsMain: Bool = false) {
        self.main = main
        self.followsMain = followsMain
        readers = Dictionary(uniqueKeysWithValues: PageDirection.allCases.map {
            ($0, Reader(replicaOf: main))
        })
        main.onContentTermination = { [weak self] in self?.invalidate() }
        for (direction, reader) in readers {
            reader.setAnnotations(main.annotations)
            reader.onContentTermination = { [weak self] in
                guard let self else { return }
                self.ready.remove(direction)
                self.cancelRendering()
                self.render()
            }
            reader.onProgress = { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.ready.insert(direction).inserted else { return }
                    self.render()
                }
            }
        }
    }

    func open(style: [String: String], size: CGSize) {
        let resized = self.size != .zero && self.size != size
        self.size = size
        let restyled = main.style != style
        if resized || restyled { invalidate() }
        main.open(style: style)
        for reader in readers.values { reader.open(style: style) }
        if resized && !restyled && !isSuspended { main.requestLayout() }
    }

    func setAnnotations(_ marks: [AnnotationMark]) {
        invalidate()
        for reader in readers.values { reader.setAnnotations(marks) }
    }

    func setConversion(_ conversion: ChineseConversion?) {
        invalidate()
        for reader in readers.values { reader.setConversion(conversion) }
    }

    private func cancelRendering() {
        pendingAnchor?.cancel()
        pendingAnchor = nil
        for task in rendering.values { task.cancel() }
        rendering.removeAll()
    }

    private func invalidate() {
        cancelRendering()
        target = nil
        window = []
        center = 0
        onReset?()
    }

    func prepare(_ position: ReadingPosition, page: PageInfo, chapter: TOCItem?, source: ProgressReport.Source) {
        if !followsMain && source == .turn && !window.isEmpty { return }
        if let index = index(of: position), window[index].page == page {
            if source == .jump { onReset?() }
            if index != center, followsMain || source == .jump {
                let current = window[index]
                move(to: current)
                onCurrent?(current)
            } else {
                render()
            }
            return
        }
        invalidate()
        target = Target(position: position, page: page, chapter: chapter, offscreen: main.reportedSearchHit)
        render()
    }

    func requestPages() {
        guard !isSuspended else { return }
        if window.isEmpty && target == nil {
            main.requestLayout()
        } else {
            render()
        }
    }

    private func render() {
        guard !isSuspended else { return }
        if let target, pendingAnchor == nil {
            let reader: Reader
            if target.offscreen {
                guard let direction = ready.first, let replica = readers[direction] else { return }
                reader = replica
            } else {
                reader = main
            }
            pendingAnchor = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let image = target.offscreen
                    ? await reader.peek(from: target.position, step: 0)?.image
                    : await reader.snapshot()
                guard !Task.isCancelled, let self else { return }
                pendingAnchor = nil
                guard let image else {
                    cancelRendering()
                    onReset?()
                    return
                }
                installAnchor(RenderedPage(image: image, position: target.position, page: target.page, chapter: target.chapter))
            }
        }
        for direction in PageDirection.allCases { fill(direction) }
    }

    private func canTurn(_ direction: PageDirection, from position: ReadingPosition, page: PageInfo) -> Bool {
        switch direction {
        case .prev: position.chapter > 0 || page.page > 0
        case .next: position.chapter + 1 < main.spineIndex.paths.count || page.page + 1 < page.pageCount
        }
    }

    func isPreparing(_ direction: PageDirection) -> Bool {
        guard !isSuspended else { return false }
        if let target {
            return canTurn(direction, from: target.position, page: target.page)
        }
        guard !window.isEmpty else { return false }
        let current = window[center]
        return canTurn(direction, from: current.position, page: current.page)
            && (rendering[direction] != nil || !ready.contains(direction))
    }

    func neighbor(of page: RenderedPage, _ direction: PageDirection) -> RenderedPage? {
        guard let i = index(of: page.position) else { return nil }
        let j = i + direction.step
        if window.indices.contains(j) { return window[j] }
        if followsMain { fill(direction) }
        return nil
    }

    func move(to page: RenderedPage) {
        guard let i = index(of: page.position) else { return }
        let lower = max(0, i - Self.depth)
        window = Array(window[lower..<min(window.count, i + Self.depth + 1)])
        center = i - lower
        render()
    }

    private func index(of position: ReadingPosition) -> Int? {
        window.firstIndex { $0.position == position }
    }

    private func installAnchor(_ current: RenderedPage) {
        target = nil
        window = [current]
        render()
        onCurrent?(current)
    }

    private func fill(_ direction: PageDirection) {
        guard !isSuspended, ready.contains(direction), rendering[direction] == nil,
              let reader = readers[direction] else { return }
        let count = direction == .next ? window.count - 1 - center : center
        guard count < Self.depth else { return }
        let edge = direction == .next ? window.last : window.first
        let anchorTask = pendingAnchor
        let from: ReadingPosition
        let info: PageInfo
        if let edge {
            from = edge.position
            info = edge.page
        } else if let target, !target.offscreen, !followsMain, anchorTask != nil {
            from = target.position
            info = target.page
        } else {
            return
        }
        guard canTurn(direction, from: from, page: info) else { return }
        rendering[direction] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let page = await reader.peek(from: from, step: direction.step)
            guard !Task.isCancelled else { return }
            await anchorTask?.value
            guard !Task.isCancelled, let self else { return }
            rendering[direction] = nil
            let end = direction == .next ? window.last : window.first
            guard end?.position == from else {
                fill(direction)
                return
            }
            if let page {
                if direction == .next {
                    window.append(page)
                } else {
                    window.insert(page, at: 0)
                    center += 1
                }
            }
            onFill?(direction)
            if page != nil { fill(direction) }
        }
    }
}
