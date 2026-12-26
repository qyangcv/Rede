#if os(iOS)
import SwiftUI
import UIKit

@Observable
final class PageCurl: NSObject, PageTurner, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private var activeTurns = 0
    private var following: Task<Void, Never>?
    var turning: Bool { activeTurns > 0 || following != nil }
    fileprivate private(set) var hasSnapshot = false
    fileprivate private(set) var controllerID = 0

    @ObservationIgnored private weak var spread: PadPageCurl?
    @ObservationIgnored private weak var controller: UIPageViewController?
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let renderer: PageRenderer
    @ObservationIgnored private var gestures: [UIGestureRecognizer] = []
    @ObservationIgnored private var origin = CGPoint.zero
    @ObservationIgnored private var touchStart: CFTimeInterval = 0
    @ObservationIgnored private var animationDirection: PageDirection?
    @ObservationIgnored private var pendingTurn: PageDirection?

    init(reader: Reader) {
        self.reader = reader
        renderer = PageRenderer(main: reader)
        super.init()
        renderer.onCurrent = { [weak self] page in self?.receive(page) }
        renderer.onReset = { [weak self] in self?.reset() }
        renderer.onFill = { [weak self] direction in
            guard let self else { return }
            if let spread { spread.filled(direction) }
            else if pendingTurn == direction { performPendingTurn() }
        }
        reader.onSelectionChange = { [weak self] _ in
            self?.updateGestures()
        }
    }

    var pages: PageRenderer? { renderer }
    var layer: AnyView { AnyView(PageCurlLayer(curl: self)) }
    var coversDecor: Bool { true }

    private func reset() {
        spread?.reset()
        pendingTurn = nil
        if turning {
            disconnectController()
            controllerID += 1
        }
        if ReaderLayout.supportsPageLayout, renderer.anchor == nil { hasSnapshot = false }
    }

    private func updateGestures() {
        if let spread { return spread.updateGestures() }
        if reader.selecting { pendingTurn = nil }
        gestures.forEach { $0.isEnabled = !reader.selecting }
    }

    private func removeGestures() {
        gestures.forEach { reader.webView.removeGestureRecognizer($0) }
        gestures.removeAll()
    }

    private func disconnectController() {
        controller?.delegate = nil
        controller?.dataSource = nil
        following?.cancel()
        following = nil
        activeTurns = 0
        animationDirection = nil
        removeGestures()
        controller = nil
    }

    fileprivate func unmount(_ controller: UIPageViewController) {
        if self.controller === controller { disconnectController() }
    }

    private func disconnectSurface() {
        if let spread {
            spread.detach()
            self.spread = nil
        } else {
            disconnectController()
        }
    }

    func detach() {
        pendingTurn = nil
        disconnectSurface()
        reader.onSelectionChange = nil
    }

    func makeSpread() -> PadPageCurl {
        disconnectSurface()
        let spread = PadPageCurl(reader: reader, renderer: renderer)
        self.spread = spread
        if let direction = pendingTurn {
            pendingTurn = nil
            spread.turn(direction)
        }
        return spread
    }

    fileprivate func makeController() -> UIPageViewController {
        disconnectSurface()
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                              options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue])
        controller.isDoubleSided = true
        controller.dataSource = self
        controller.delegate = self
        let flick = UIPanGestureRecognizer(target: self, action: #selector(flicked))
        flick.maximumNumberOfTouches = 1
        flick.delegate = self
        flick.isEnabled = !reader.selecting
        reader.webView.addGestureRecognizer(flick)
        gestures.append(flick)
        for recognizer in controller.gestureRecognizers {
            if recognizer is UITapGestureRecognizer {
                recognizer.isEnabled = false
            } else {
                recognizer.isEnabled = !reader.selecting
                reader.webView.addGestureRecognizer(recognizer)
                recognizer.require(toFail: flick)
                gestures.append(recognizer)
            }
        }
        if let page = renderer.anchor {
            controller.setViewControllers([PageController(page)], direction: .forward, animated: false)
        }
        self.controller = controller
        if pendingTurn != nil {
            Task { [weak self] in self?.performPendingTurn() }
        }
        return controller
    }

    func turn(_ direction: PageDirection) {
        guard !turning, pendingTurn == nil, !renderer.isSuspended, !reader.selecting else { return }
        renderer.requestPages()
        if let spread { return spread.turn(direction) }
        pendingTurn = direction
        performPendingTurn()
    }

    private func performPendingTurn() {
        guard !turning, controller != nil, !reader.selecting, let direction = pendingTurn else { return }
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
        animationDirection = direction
        activeTurns += 1
        reader.onTurn?()
        controller.setViewControllers([PageController(page), PageController(back, isBack: true)],
                                      direction: direction == .next ? .forward : .reverse,
                                      animated: true) { [weak self, weak controller] _ in
            guard let controller else { return }
            self?.endTurn(in: controller)
        }
    }

    private func endTurn(in controller: UIPageViewController) {
        guard self.controller === controller, activeTurns > 0 else { return }
        activeTurns -= 1
        guard activeTurns == 0 else { return }
        animationDirection = nil
        followVisiblePage(in: controller)
        finishIfReady()
    }

    private func followVisiblePage(in controller: UIPageViewController) {
        guard let visible = controller.viewControllers?.first as? PageController,
              !visible.isBack, visible.page.position != renderer.anchor?.position else { return }
        renderer.move(to: visible.page)
        follow(visible.page)
    }

    private func follow(_ page: RenderedPage) {
        following?.cancel()
        following = Task { [weak self, reader] in
            guard !Task.isCancelled else { return }
            await reader.show(page.position)
            guard !Task.isCancelled, let self else { return }
            following = nil
            finishIfReady()
        }
    }

    private func finishIfReady() {
        guard !turning else { return }
        if let current = renderer.anchor { show(current) }
        performPendingTurn()
    }

    private func receive(_ page: RenderedPage) {
        if ReaderLayout.supportsPageLayout { hasSnapshot = true }
        if let spread { return spread.received(page) }
        guard !turning else { return }
        show(page)
        performPendingTurn()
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
        guard let page = renderer.neighbor(of: side.page, direction) else {
            renderer.requestPages()
            return nil
        }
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
        guard pageViewController === controller else { return }
        if activeTurns > 0 { followVisiblePage(in: pageViewController) }
        if let page = pendingViewControllers.first as? PageController, let anchor = renderer.anchor {
            animationDirection = renderer.neighbor(of: anchor, .next)?.position == page.page.position ? .next : .prev
        }
        activeTurns += 1
        reader.onTurn?()
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        endTurn(in: pageViewController)
    }
}

extension PageCurl: UIGestureRecognizerDelegate {
    private static let minimumFlickDistance: CGFloat = 0.05
    private static let flickThreshold: CGFloat = 0.30

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        origin = touch.location(in: gestureRecognizer.view)
        touchStart = CACurrentMediaTime()
        return !reader.selecting && !renderer.isSuspended
    }

    private func flickTravel(for direction: PageDirection) -> CGFloat {
        let width = reader.webView.bounds.width
        let remaining = direction == .next ? origin.x : width - origin.x
        return max(width / 2, remaining)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let point = pan.location(in: pan.view)
        let dx = point.x - origin.x
        let width = reader.webView.bounds.width
        guard width > 0, abs(dx) > abs(point.y - origin.y) else { return false }
        let direction: PageDirection = dx < 0 ? .next : .prev
        if pendingTurn != nil { return true }
        if let animationDirection, animationDirection != direction { return true }
        let speed = abs(pan.velocity(in: pan.view).x)
        if abs(dx) >= width * Self.minimumFlickDistance || speed >= width * 3 { return true }
        let travel = flickTravel(for: direction)
        guard travel < width * 0.7 else { return false }
        return abs(dx) + speed * 0.25 >= travel * Self.flickThreshold
    }

    @objc private func flicked(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .ended else { return }
        let dx = pan.location(in: pan.view).x - origin.x
        let width = reader.webView.bounds.width
        let direction: PageDirection = dx < 0 ? .next : .prev
        let velocity = -pan.velocity(in: pan.view).x * CGFloat(direction.step)
        let elapsed = CACurrentMediaTime() - touchStart
        let speed = velocity > 0 && elapsed > 0 ? max(velocity, abs(dx) / elapsed) : velocity
        let projected = abs(dx) + speed * 0.2
        guard abs(dx) >= width * Self.minimumFlickDistance,
              projected > flickTravel(for: direction) * Self.flickThreshold else { return }
        turn(direction)
    }
}

private struct PageCurlLayer: View {
    static let spineInset: CGFloat = ReaderLayout.supportsPageLayout ? 96 : 0
    let curl: PageCurl

    var body: some View {
        if !ReaderLayout.supportsPageLayout || curl.hasSnapshot || curl.turning {
            PageCurlView(curl: curl)
                .id(curl.controllerID)
                .padding(.leading, -Self.spineInset)
                .clipped()
                .opacity(curl.turning ? 1 : 0)
                .transaction { $0.animation = nil }
        }
    }
}

private struct PageCurlView: UIViewControllerRepresentable {
    let curl: PageCurl

    func makeCoordinator() -> PageCurl { curl }

    func makeUIViewController(context: Context) -> UIPageViewController {
        curl.makeController()
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: PageCurl) {
        coordinator.unmount(controller)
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
        .padding(.leading, PageCurlLayer.spineInset)
        .background {
            if ReaderLayout.supportsPageLayout {
                Settings.shared.readerStyle.background.swatch(for: colorScheme)
                    .ignoresSafeArea()
            }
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

    override func viewDidLoad() {
        super.viewDidLoad()
        view.clipsToBounds = true
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
#endif
