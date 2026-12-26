#if os(iOS)
import QuartzCore
import SwiftUI
import UIKit

@Observable
final class SlideTurner: NSObject, PageTurner, UIGestureRecognizerDelegate {
    private var dragging = false {
        didSet { if dragging != oldValue { syncUpdateLink() } }
    }
    private var animating = false
    var isTransitioning: Bool { dragging || animating }

    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let renderer: PageRenderer
    @ObservationIgnored private let pageView = SlidePageView()
    @ObservationIgnored private let pan = UIPanGestureRecognizer()
    @ObservationIgnored private let updateLink: UIUpdateLink
    @ObservationIgnored private var pollingTurns = false {
        didSet { if pollingTurns != oldValue { syncUpdateLink() } }
    }
    @ObservationIgnored private var origin = CGPoint.zero
    @ObservationIgnored private var dragStart: CGFloat = 0
    @ObservationIgnored private var animationGeneration = 0
    @ObservationIgnored private var pendingTurns: [PageDirection] = []
    @ObservationIgnored private var pendingPosition: ReadingPosition?
    @ObservationIgnored private var navigation: Task<Void, Never>?

    init(reader: Reader) {
        self.reader = reader
        renderer = PageRenderer(main: reader, followsMain: false)
        updateLink = UIUpdateLink(view: pageView)
        super.init()
        updateLink.addAction { [weak self] _, _ in self?.performPendingTurns() }
        renderer.onReset = { [weak self] in self?.cancelTurn() }
        renderer.onCurrent = { [weak self] _ in self?.pagesChanged() }
        renderer.onFill = { [weak self] _ in self?.pagesChanged() }
        reader.onSelectionChange = { [weak self] selecting in
            guard let self else { return }
            if selecting { clearPendingTurns() }
            pan.isEnabled = !selecting
        }
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(handlePan))
        pan.delegate = self
        pan.isEnabled = !reader.selecting
        reader.webView.addGestureRecognizer(pan)
    }

    var pages: PageRenderer? { renderer }
    var layer: AnyView { AnyView(SlidePageLayer(view: pageView).id(ObjectIdentifier(pageView))) }

    isolated deinit {
        updateLink.isEnabled = false
    }

    func detach() {
        reader.webView.removeGestureRecognizer(pan)
        reader.onSelectionChange = nil
        cancelTurn()
    }

    func cancelTurn() {
        clearPendingTurns()
        dragging = false
        stopAnimation()
        navigation?.cancel()
        navigation = nil
        pendingPosition = nil
        pageView.clear()
    }

    private var frameRateRange: CAFrameRateRange {
        let maximum = Float(pageView.window?.windowScene?.screen.maximumFramesPerSecond ?? 120)
        return CAFrameRateRange(minimum: min(80, maximum), maximum: maximum, preferred: maximum)
    }

    private func syncUpdateLink() {
        let active = dragging || pollingTurns
        if active {
            updateLink.preferredFrameRateRange = frameRateRange
        }
        updateLink.requiresContinuousUpdates = !dragging && pollingTurns
        updateLink.wantsLowLatencyEventDispatch = dragging
        updateLink.isEnabled = active
    }

    private func clearPendingTurns() {
        pollingTurns = false
        pendingTurns.removeAll()
    }

    private func pagesChanged() {
        if !pageView.isHidden { pageView.display(renderer) }
        performPendingTurns()
    }

    private func neighbor(_ direction: PageDirection) -> RenderedPage? {
        renderer.anchor.flatMap { renderer.neighbor(of: $0, direction) }
    }

    func turn(_ direction: PageDirection) {
        guard !renderer.isSuspended, !reader.selecting else { return }
        renderer.requestPages()
        pendingTurns.append(direction)
        performPendingTurns()
    }

    private func performPendingTurns() {
        guard !dragging, !pendingTurns.isEmpty else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        while let direction = pendingTurns.first {
            guard let target = neighbor(direction) else {
                if renderer.isPreparing(direction) { break }
                pendingTurns.removeFirst()
                continue
            }
            if !reduceMotion && animating && pageView.visibleOffset * CGFloat(direction.step) > pageView.bounds.width {
                pollingTurns = true
                return
            }
            pendingTurns.removeFirst()
            reader.onTurn?()
            stopAnimation()
            commit(target, direction: direction)
            if reduceMotion {
                pageView.offset = 0
            } else {
                settle(stiffness: 320, velocity: 0)
                pollingTurns = !pendingTurns.isEmpty
                return
            }
        }
        pollingTurns = false
    }

    private func commit(_ target: RenderedPage, direction: PageDirection) {
        renderer.move(to: target)
        pageView.display(renderer)
        pageView.offset += CGFloat(direction.step) * pageView.bounds.width
        navigate(to: target.position)
    }

    private func navigate(to position: ReadingPosition) {
        pendingPosition = position
        guard navigation == nil else { return }
        navigation = Task { [weak self, reader] in
            guard !Task.isCancelled else { return }
            while let position = self?.pendingPosition {
                self?.pendingPosition = nil
                await reader.show(position)
                guard !Task.isCancelled else { return }
            }
            self?.navigation = nil
            self?.finishIfReady()
        }
    }

    private func finishIfReady() {
        guard !dragging, !animating, navigation == nil else { return }
        pageView.clear()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if pan.numberOfTouches == 0 { origin = touch.location(in: pan.view) }
        return !reader.selecting && !renderer.isSuspended
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = pan.location(in: pan.view)
        guard !renderer.isSuspended, !reader.selecting, pageView.bounds.width > 0,
              abs(point.x - origin.x) > abs(point.y - origin.y) else { return false }
        renderer.requestPages()
        return renderer.anchor != nil || !pageView.isHidden
    }

    @objc private func handlePan() {
        switch pan.state {
        case .began:
            beginDrag()
            updateDrag()
        case .changed:
            if dragging { updateDrag() }
        case .ended, .cancelled, .failed:
            guard dragging else { return }
            dragging = false
            let velocity = pan.state == .ended ? pan.velocity(in: pan.view).x : 0
            if pan.state == .ended {
                updateDrag()
                release(velocity: velocity)
            }
            settle(stiffness: 380, velocity: velocity)
            performPendingTurns()
        default:
            break
        }
    }

    private func beginDrag() {
        clearPendingTurns()
        reader.onTurn?()
        dragging = true
        if animating {
            origin = pan.location(in: pan.view)
            stopAnimation()
        }
        if abs(pageView.offset) > pageView.bounds.width {
            let direction: PageDirection = pageView.offset > 0 ? .prev : .next
            if let target = neighbor(direction) { commit(target, direction: direction) }
        } else {
            pageView.display(renderer)
        }
        dragStart = pageView.offset
        let limit = pageView.bounds.width * 0.5
        if abs(dragStart) < limit, atBoundary(dragStart) {
            dragStart /= 1 - abs(dragStart) / limit
        }
    }

    private func atBoundary(_ offset: CGFloat) -> Bool {
        let direction: PageDirection = offset < 0 ? .next : .prev
        return neighbor(direction) == nil && !renderer.isPreparing(direction)
    }

    private func updateDrag() {
        let width = pageView.bounds.width
        let raw = dragStart + pan.location(in: pan.view).x - origin.x
        if atBoundary(raw) {
            pageView.offset = raw / (1 + abs(raw) / (width * 0.5))
        } else {
            pageView.offset = min(width, max(-width, raw))
        }
    }

    private func release(velocity: CGFloat) {
        let offset = pageView.offset
        let width = pageView.bounds.width
        let projected = offset + velocity * 0.2
        let flick = abs(offset) >= width * 0.04 && abs(velocity) >= 500 && offset * velocity > 0
        guard abs(projected) >= width * 0.35 || flick, !atBoundary(offset) else { return }
        let direction: PageDirection = projected < 0 ? .next : .prev
        if let target = neighbor(direction) { commit(target, direction: direction) }
    }

    private func stopAnimation() {
        guard animating else { return }
        animationGeneration += 1
        pageView.stop()
        animating = false
    }

    private func settle(stiffness: CGFloat, velocity: CGFloat) {
        let distance = -pageView.offset
        guard distance != 0 else { return finishIfReady() }
        animating = true
        animationGeneration += 1
        let spring = CASpringAnimation(keyPath: "position.x")
        spring.mass = 1
        spring.stiffness = stiffness
        spring.damping = 2 * sqrt(stiffness)
        spring.initialVelocity = min(sqrt(stiffness), max(0, velocity / distance))
        spring.duration = spring.settlingDuration
        spring.fromValue = pageView.offset
        spring.toValue = 0
        spring.preferredFrameRateRange = frameRateRange
        spring.setValue(animationGeneration, forKey: "generation")
        spring.delegate = self
        pageView.animate(spring)
    }
}

extension SlideTurner: @MainActor CAAnimationDelegate {
    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag, anim.value(forKey: "generation") as? Int == animationGeneration else { return }
        animating = false
        finishIfReady()
    }
}

private struct SlidePageLayer: UIViewRepresentable {
    let view: SlidePageView
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> SlidePageView { view }

    func updateUIView(_ view: SlidePageView, context: Context) {
        view.backgroundColor = UIColor(Settings.shared.readerStyle.background.swatch(for: colorScheme))
    }
}

private final class SlidePageView: UIView {
    private nonisolated final class PageLayer: CALayer {
        override func action(forKey event: String) -> CAAction? { nil }
    }

    private let strip = PageLayer()
    private let slots = (-2...2).map { (index: $0, layer: PageLayer()) }

    var visibleOffset: CGFloat { strip.presentation()?.position.x ?? strip.position.x }
    var offset: CGFloat {
        get { strip.position.x }
        set { strip.position.x = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        clipsToBounds = true
        strip.anchorPoint = .zero
        layer.addSublayer(strip)
        for slot in slots { strip.addSublayer(slot.layer) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        strip.bounds = bounds
        for slot in slots {
            slot.layer.frame = bounds.offsetBy(dx: CGFloat(slot.index) * bounds.width, dy: 0)
        }
    }

    func display(_ renderer: PageRenderer) {
        guard let anchor = renderer.anchor else { return }
        for slot in slots {
            let direction: PageDirection = slot.index < 0 ? .prev : .next
            var page: RenderedPage? = anchor
            for _ in 0..<abs(slot.index) {
                page = page.flatMap { renderer.neighbor(of: $0, direction) }
            }
            slot.layer.contents = page?.image.cgImage
        }
        isHidden = false
    }

    func stop() {
        let x = visibleOffset
        strip.removeAllAnimations()
        offset = x
    }

    func animate(_ spring: CASpringAnimation) {
        offset = 0
        strip.add(spring, forKey: spring.keyPath)
    }

    func clear() {
        isHidden = true
        offset = 0
        for slot in slots { slot.layer.contents = nil }
    }
}
#endif
