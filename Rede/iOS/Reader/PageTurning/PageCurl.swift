import SwiftUI
import UIKit

@Observable
final class PageCurl: NSObject, PageTurner, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private enum Phase {
        case idle, interactive, invalidated, settling
    }

    private var phase = Phase.idle
    var turning: Bool { phase != .idle }

    @ObservationIgnored private weak var controller: UIPageViewController?
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let renderer: PageRenderer
    @ObservationIgnored private var gestures: [UIGestureRecognizer] = []
    @ObservationIgnored private var pendingTurn: PageDirection?
    @ObservationIgnored private var following: Task<Void, Never>?

    init(reader: Reader) {
        self.reader = reader
        renderer = PageRenderer(main: reader)
        super.init()
        renderer.onCurrent = { [weak self] page in self?.receive(page) }
        renderer.onReset = { [weak self] in self?.reset() }
        renderer.onFill = { [weak self] direction in
            guard let self, pendingTurn == direction else { return }
            performPendingTurn()
        }
        reader.onSelectionChange = { [weak self] _ in
            self?.updateGestures()
        }
    }

    var pages: PageRenderer? { renderer }
    var layer: AnyView { AnyView(PageCurlLayer(curl: self)) }

    private func reset() {
        pendingTurn = nil
        if phase == .interactive { phase = .invalidated }
    }

    private func updateGestures() {
        let enabled = !reader.selecting && phase != .settling
        gestures.forEach { $0.isEnabled = enabled }
    }

    func detach() {
        reset()
        gestures.forEach { reader.webView.removeGestureRecognizer($0) }
        gestures = []
        reader.onSelectionChange = nil
    }

    fileprivate func makeController() -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        controller.isDoubleSided = true
        controller.dataSource = self
        controller.delegate = self
        for recognizer in controller.gestureRecognizers {
            if recognizer is UITapGestureRecognizer {
                recognizer.isEnabled = false
            } else {
                recognizer.isEnabled = !reader.selecting && phase != .settling
                reader.webView.addGestureRecognizer(recognizer)
                gestures.append(recognizer)
            }
        }
        if let page = renderer.anchor {
            controller.setViewControllers([PageController(page)], direction: .forward, animated: false)
        }
        self.controller = controller
        return controller
    }

    func turn(_ direction: PageDirection) {
        pendingTurn = direction
        performPendingTurn()
    }

    private func performPendingTurn() {
        guard !turning, let direction = pendingTurn else { return }
        guard let anchor = renderer.anchor, let page = renderer.neighbor(of: anchor, direction) else {
            if !renderer.isPreparing(direction) { pendingTurn = nil }
            return
        }
        pendingTurn = nil
        turn(from: anchor, to: page, direction: direction)
    }

    private func turn(from anchor: RenderedPage, to page: RenderedPage, direction: PageDirection) {
        guard let controller else { return }
        let back = direction == .next ? anchor : page
        renderer.move(to: page)
        phase = .settling
        updateGestures()
        reader.onTurn?()
        follow(page)
        controller.setViewControllers([PageController(page), PageController(back, isBack: true)],
                                      direction: direction == .next ? .forward : .reverse,
                                      animated: true) { [weak self] _ in
            self?.end()
        }
    }

    private func follow(_ page: RenderedPage) {
        following = Task { await reader.show(page.position) }
    }

    private func end() {
        let following = following
        self.following = nil
        Task {
            await following?.value
            if let current = renderer.anchor { show(current) }
            phase = .idle
            updateGestures()
            performPendingTurn()
        }
    }

    private func receive(_ page: RenderedPage) {
        guard !turning else { return }
        show(page)
    }

    private func show(_ page: RenderedPage) {
        if let visible = controller?.viewControllers?.first as? PageController,
           !visible.isBack, visible.page.position == page.position, visible.page.image === page.image {
            return
        }
        controller?.setViewControllers([PageController(page)], direction: .forward, animated: false)
    }

    private func neighbor(of viewController: UIViewController,
                          _ direction: PageDirection) -> UIViewController? {
        guard let side = viewController as? PageController else { return nil }
        if direction == .prev, side.isBack { return PageController(side.page) }
        guard let page = renderer.neighbor(of: side.page, direction) else { return nil }
        return switch (direction, side.isBack) {
        case (.next, false): PageController(side.page, isBack: true)
        case (.next, true): PageController(page)
        case (.prev, _): PageController(page, isBack: true)
        }
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerBefore viewController: UIViewController) -> UIViewController? {
        neighbor(of: viewController, .prev)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerAfter viewController: UIViewController) -> UIViewController? {
        neighbor(of: viewController, .next)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            willTransitionTo pendingViewControllers: [UIViewController]) {
        guard !turning else { return }
        pendingTurn = nil
        phase = .interactive
        reader.onTurn?()
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard phase == .interactive || phase == .invalidated else { return }
        let commit = phase == .interactive && completed
        phase = .settling
        updateGestures()
        if commit, let page = (pageViewController.viewControllers?.first as? PageController)?.page {
            renderer.move(to: page)
            follow(page)
        }
        end()
    }
}

private struct PageCurlLayer: View {
    let curl: PageCurl

    var body: some View {
        PageCurlView(curl: curl)
            .opacity(curl.turning ? 1 : 0)
            .transaction { $0.animation = nil }
    }
}

private struct PageCurlView: UIViewControllerRepresentable {
    let curl: PageCurl

    func makeUIViewController(context: Context) -> UIPageViewController {
        curl.makeController()
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {}
}

private struct PageBookmark: View {
    let page: PageInfo?

    var body: some View {
        if let page, !page.bookmarks.isEmpty {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 14, y: 0))
                path.addLine(to: CGPoint(x: 14, y: 22))
                path.addLine(to: CGPoint(x: 7, y: 16.72))
                path.addLine(to: CGPoint(x: 0, y: 22))
                path.closeSubpath()
            }
            .fill(Color(red: 217 / 255, green: 71 / 255, blue: 60 / 255))
            .frame(width: 14, height: 22)
            .padding(.trailing, CGFloat(ReaderLayout.gutter))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

struct PageDecor: View {
    @Environment(\.colorScheme) private var colorScheme

    let chapter: TOCItem?
    let page: PageInfo?

    var body: some View {
        ZStack {
            PageBookmark(page: page)
            if let chapter {
                Text(chapter.path.map(\.title).joined(separator: " › "))
                    .font(.caption)
                    .foregroundStyle(Settings.shared.readerStyle.pageLabel(.header, for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.horizontal, CGFloat(ReaderLayout.gutter))
                    .padding(.top, ReaderLayout.chapterTitleTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            ZStack {
                if Settings.shared.showsStatus {
                    HStack {
                        TimelineView(.everyMinute) { Text($0.date, format: .dateTime.hour().minute()) }
                        Spacer()
                        BatteryLabel()
                    }
                }
                if let page {
                    Text("\(page.page + 1) / \(page.pageCount)")
                        .accessibilityIdentifier("reader.progress")
                        #if REDE_TESTING
                        .accessibilityLabel(TestEnvironment.progress(chapter: chapter?.entry.title, page: page))
                        #endif
                }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(Settings.shared.readerStyle.pageLabel(.footer, for: colorScheme))
            .padding(.horizontal, CGFloat(ReaderLayout.gutter))
            .padding(.bottom, ReaderLayout.pageNumberBottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }
}

private struct PageView: View {
    let page: RenderedPage
    let isBack: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Image(uiImage: page.image)
                .resizable()
                .ignoresSafeArea()
            PageDecor(chapter: page.chapter, page: page.page)
        }
        .scaleEffect(x: isBack ? -1 : 1)
        .overlay {
            if isBack {
                Settings.shared.readerStyle.background.swatch(for: colorScheme)
                    .opacity(0.60)
                    .ignoresSafeArea()
            }
        }
    }
}

private final class PageController: UIHostingController<PageView> {
    var page: RenderedPage { rootView.page }
    var isBack: Bool { rootView.isBack }

    init(_ page: RenderedPage, isBack: Bool = false) {
        super.init(rootView: PageView(page: page, isBack: isBack))
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
