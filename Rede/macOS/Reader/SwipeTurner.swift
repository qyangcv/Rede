import SwiftUI

extension PageTransition {
    func makeTurner(reader: Reader) -> any PageTurner {
        switch self {
        case .none: SwipePageTurner(reader: reader)
        }
    }
}

@Observable
final class SwipePageTurner: PageTurner {
    private static let standardFrequency: CGFloat = 11.2

    #if DEBUG
    static let customReleaseKey = "CustomSwipeRelease"
    static let releaseSpeedKey = "SwipeReleaseSpeed"

    enum ReleaseSpeed: String {
        case slower, slow, fast
    }

    static var customRelease: Bool {
        UserDefaults.standard.object(forKey: customReleaseKey) as? Bool ?? true
    }

    fileprivate static var releaseFrequency: CGFloat {
        let speed = UserDefaults.standard.string(forKey: releaseSpeedKey).flatMap(ReleaseSpeed.init(rawValue:)) ?? .slow
        return switch speed {
        case .slower: standardFrequency * 0.8
        case .slow: standardFrequency
        case .fast: standardFrequency * 1.25
        }
    }
    #else
    static let customRelease = true
    fileprivate static let releaseFrequency = standardFrequency
    #endif

    final class Slide {
        let current: RenderedPage
        let target: RenderedPage
        let direction: PageDirection
        var landing: RenderedPage?
        var animationComplete = false
        var startProgress: CGFloat = 0
        var progressScale: CGFloat = 1

        init(current: RenderedPage, target: RenderedPage, direction: PageDirection) {
            self.current = current
            self.target = target
            self.direction = direction
        }
    }

    private(set) var slide: Slide? {
        didSet { pageView.display(slide, replacing: oldValue) }
    }
    @ObservationIgnored private let pageView = SwipePageView()
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let renderer: PageRenderer
    @ObservationIgnored private var navigation: Task<Void, Never>?
    @ObservationIgnored private var pendingPosition: ReadingPosition?
    @ObservationIgnored private var queuedTurns: [PageDirection] = []

    init(reader: Reader) {
        self.reader = reader
        renderer = PageRenderer(main: reader, followsMain: true)
        renderer.onReset = { [weak self] in
            guard let self, self.navigation == nil else { return }
            self.slide = nil
        }
        reader.onJump = { [weak self] jump in
            self?.cancelNavigation()
            self?.navigate(after: jump)
        }
        reader.webView.swipeTurner = self
    }

    var pages: PageRenderer? { renderer }
    var layer: AnyView { AnyView(SwipePageLayer(view: pageView).id(ObjectIdentifier(pageView))) }

    func beginSwipe(_ direction: PageDirection) -> Slide? {
        guard !reader.selecting, queuedTurns.isEmpty else { return nil }
        let current: RenderedPage
        if let slide {
            guard let landing = slide.landing else { return nil }
            current = landing
        } else {
            guard navigation == nil, let anchor = renderer.anchor,
                  anchor.position == reader.position else { return nil }
            current = anchor
        }
        guard let target = renderer.neighbor(of: current, direction) else { return nil }
        let next = Slide(current: current, target: target, direction: direction)
        slide = next
        return next
    }

    func updateSwipe(_ progress: CGFloat, phase: NSEvent.Phase, complete: Bool, velocity: CGFloat?) {
        guard let slide else { return }
        guard !reader.selecting, navigation != nil || reader.position == (slide.landing ?? slide.current).position else {
            self.slide = nil
            return
        }

        let displayed = slide.startProgress + slide.progressScale * progress
        pageView.move(to: displayed)
        if complete {
            if slide.landing == nil, progress == 1 {
                slide.landing = slide.target
                navigate(to: slide.target.position)
            }
            finishSwipe(slide)
            return
        }
        guard slide.landing == nil, phase == .ended || phase == .cancelled else { return }
        let committed = phase == .ended
        slide.landing = committed ? slide.target : slide.current
        if committed { navigate(to: slide.target.position) }

        guard let velocity else {
            if !committed, progress > 0 {
                slide.startProgress = 0
                slide.progressScale = displayed / progress
            }
            return
        }
        let destination: CGFloat = committed ? 1 : 0
        guard displayed != destination else {
            finishSwipe(slide)
            return
        }
        pageView.settle(to: destination, velocity: velocity * slide.progressScale) { [weak self, weak slide] in
            guard let self, let slide, self.slide === slide else { return }
            self.finishSwipe(slide)
        }
    }

    private func finishSwipe(_ slide: Slide) {
        slide.animationComplete = true
        if navigation == nil { self.slide = nil }
    }

    func turn(_ direction: PageDirection) {
        queuedTurns.append(direction)
        guard navigation == nil else { return }
        slide = nil
        navigate()
    }

    func turnIfIdle(_ direction: PageDirection) {
        guard navigation == nil else { return }
        slide = nil
        queuedTurns.append(direction)
        navigate()
    }

    func detach() {
        cancelNavigation()
        if reader.webView.swipeTurner === self {
            reader.webView.swipeTurner = nil
            reader.onJump = nil
        }
    }

    private func cancelNavigation() {
        navigation?.cancel()
        navigation = nil
        pendingPosition = nil
        queuedTurns.removeAll()
        slide = nil
    }

    private func navigate(to position: ReadingPosition? = nil, after jump: Task<Void, Never>? = nil) {
        if let position { pendingPosition = position }
        guard navigation == nil else { return }
        let reader = reader
        navigation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            if let jump { await jump.value }
            guard !Task.isCancelled else { return }
            while let position = self?.pendingPosition {
                self?.pendingPosition = nil
                await reader.show(position)
                guard !Task.isCancelled else { return }
            }
            if self?.slide?.animationComplete == true || self?.queuedTurns.isEmpty == false {
                self?.slide = nil
            }
            while let direction = self?.queuedTurns.first {
                self?.queuedTurns.removeFirst()
                await reader.turn(direction.step).value
                guard !Task.isCancelled else { return }
            }
            self?.navigation = nil
        }
    }
}

private struct SwipePageLayer: NSViewRepresentable {
    let view: SwipePageView

    func makeNSView(context: Context) -> SwipePageView { view }
    func updateNSView(_ nsView: SwipePageView, context: Context) {}
}

private final class SwipePageView: NSView {
    private nonisolated final class PageLayer: CALayer {
        override func action(forKey event: String) -> CAAction? { nil }
    }

    private let strip = PageLayer()
    private let outgoing = PageLayer()
    private let current = PageLayer()
    private let target = PageLayer()
    private var step: CGFloat = 0
    private var progress: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(strip)
        strip.anchorPoint = .zero
        strip.addSublayer(outgoing)
        strip.addSublayer(current)
        strip.addSublayer(target)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func display(_ slide: SwipePageTurner.Slide?, replacing previous: SwipePageTurner.Slide?) {
        let visible = strip.presentation()
        strip.removeAllAnimations()
        outgoing.contents = nil
        if let slide, let previous, let visible, bounds.width > 0 {
            let committed = previous.landing?.position == previous.target.position
            let offset = visible.position.x + visible.transform.m41 + (committed ? step * bounds.width : 0)
            let remaining = offset * CGFloat(slide.direction.step) / bounds.width
            if remaining > 0 {
                outgoing.contents = committed ? current.contents : target.contents
                let carry = CABasicAnimation(keyPath: "transform.translation.x")
                carry.fromValue = offset
                carry.toValue = 0
                carry.duration = 0.15
                carry.timingFunction = CAMediaTimingFunction(name: .easeOut)
                strip.add(carry, forKey: carry.keyPath)
            } else {
                slide.startProgress = -remaining
                slide.progressScale = 1 + remaining
            }
        }
        current.contents = slide?.current.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        target.contents = slide?.target.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        step = CGFloat(slide?.direction.step ?? 0)
        progress = slide?.startProgress ?? 0
        layoutPages()
    }

    override func layout() {
        super.layout()
        layoutPages()
    }

    private func layoutPages() {
        strip.bounds = bounds
        current.frame = bounds
        outgoing.frame = bounds.offsetBy(dx: -step * bounds.width, dy: 0)
        target.frame = bounds.offsetBy(dx: step * bounds.width, dy: 0)
        move(to: progress)
    }

    func move(to progress: CGFloat) {
        self.progress = progress
        strip.position = CGPoint(x: -progress * step * bounds.width, y: 0)
    }

    func settle(to destination: CGFloat, velocity: CGFloat, completion: @escaping () -> Void) {
        let frequency = SwipePageTurner.releaseFrequency
        let spring = CASpringAnimation(keyPath: "position.x")
        spring.mass = 1
        spring.stiffness = frequency * frequency
        spring.damping = 2 * frequency
        spring.initialVelocity = min(frequency, max(0, velocity / (destination - progress)))
        spring.duration = spring.settlingDuration
        spring.fromValue = strip.position.x
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        move(to: destination)
        spring.toValue = strip.position.x
        strip.add(spring, forKey: spring.keyPath)
        CATransaction.commit()
    }
}
