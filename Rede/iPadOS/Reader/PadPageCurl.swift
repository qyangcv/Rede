import QuartzCore
import SwiftUI
import UIKit

struct PadCurlView: UIViewRepresentable {
    let curl: PageCurl

    func makeCoordinator() -> PadPageCurl {
        curl.makeSpread()
    }

    func makeUIView(context: Context) -> PadCurlSurface {
        context.coordinator.surface
    }

    func updateUIView(_ view: PadCurlSurface, context: Context) {}

    static func dismantleUIView(_ view: PadCurlSurface, coordinator: PadPageCurl) {
        coordinator.detach()
    }
}

@MainActor
final class PadPageCurl: NSObject, UIGestureRecognizerDelegate {
    private static let maximumSpeed: CGFloat = 4

    private struct Position: Equatable {
        var progress: CGFloat = 0
        var tilt: CGFloat = 0

        func moving(toward target: Position, by step: CGFloat) -> Position {
            let distance = max(abs(target.progress - progress), abs(target.tilt - tilt))
            guard distance > step else { return target }
            let fraction = step / distance
            return Position(progress: progress + (target.progress - progress) * fraction,
                            tilt: tilt + (target.tilt - tilt) * fraction)
        }
    }

    private struct Animation {
        var elapsed: CFTimeInterval = 0
        let duration: CFTimeInterval
        let from: Position
        let to: CGFloat
        let slope: CGFloat
        let automaticTilt: Bool

        func target(after interval: CFTimeInterval) -> Position {
            let t = min(1, (elapsed + interval) / duration)
            let eased = t * t * (3 - 2 * t) + slope * t * (1 - t) * (1 - t)
            return Position(progress: from.progress + (to - from.progress) * eased, tilt: from.tilt * (1 - eased))
        }
    }

    private final class DisplayTarget: NSObject {
        weak var owner: PadPageCurl?

        @objc func tick(_ link: CADisplayLink) {
            owner?.advance(link)
        }
    }

    let surface = PadCurlSurface(frame: .zero)
    private let reader: Reader
    private let renderer: PageRenderer
    private let pan = UIPanGestureRecognizer()
    private var pending: [(direction: PageDirection, velocity: CGFloat)] = []
    private var dragging: PageDirection?
    private var origin = CGPoint.zero
    private var position = Position()
    private var destination: RenderedPage?
    private var animation: Animation?
    private var link: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var following: Task<Void, Never>?

    init(reader: Reader, renderer: PageRenderer) {
        self.reader = reader
        self.renderer = renderer
        super.init()
        surface.isHidden = true
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(handlePan))
        pan.delegate = self
        reader.webView.addGestureRecognizer(pan)
        updateGestures()
        if let page = renderer.anchor { surface.warm(with: page.image) }
    }

    isolated deinit {
        link?.invalidate()
    }

    func detach() {
        guard pan.view != nil else { return }
        reader.webView.removeGestureRecognizer(pan)
        stopTurning()
    }

    func reset() {
        stopTurning()
        updateGestures()
    }

    private func stopTurning() {
        pending.removeAll()
        dragging = nil
        destination = nil
        link?.invalidate()
        link = nil
        animation = nil
        following?.cancel()
        following = nil
        surface.isHidden = true
        surface.clear()
    }

    func updateGestures() {
        if reader.selecting { pending.removeAll() }
        pan.isEnabled = !reader.selecting
    }

    func turn(_ direction: PageDirection, velocity: CGFloat = 0) {
        guard pan.view != nil, !reader.selecting else { return }
        pending.append((direction, velocity))
        beginIfReady()
    }

    func filled(_ direction: PageDirection) {
        if direction == (pending.first?.direction ?? dragging) { beginIfReady() }
    }

    func received(_ page: RenderedPage) {
        surface.warm(with: page.image)
        beginIfReady()
    }

    private func beginIfReady() {
        guard destination == nil, !reader.selecting else { return }
        while let direction = pending.first?.direction ?? dragging {
            if let anchor = renderer.anchor, let page = renderer.neighbor(of: anchor, direction) {
                let velocity = pending.isEmpty ? nil : pending.removeFirst().velocity
                begin(from: anchor, to: page, direction: direction, velocity: velocity)
                return
            }
            if renderer.isPreparing(direction) { return }
            if pending.isEmpty { dragging = nil }
            else { pending.removeFirst() }
        }
    }

    private func begin(from anchor: RenderedPage, to page: RenderedPage, direction: PageDirection, velocity: CGFloat?) {
        destination = page
        surface.prepare(from: anchor.image, to: page.image, direction: direction)
        position = Position()
        surface.isHidden = !surface.draw(progress: 0)
        lastFrameTime = CACurrentMediaTime()
        let target = DisplayTarget()
        target.owner = self
        let link = CADisplayLink(target: target, selector: #selector(DisplayTarget.tick))
        if let screen = reader.webView.window?.windowScene?.screen {
            let maximum = Float(screen.maximumFramesPerSecond)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum), maximum: maximum, preferred: maximum)
        }
        self.link = link
        link.add(to: .main, forMode: .common)
        reader.onTurn?()
        if let velocity {
            settle(velocity: velocity, commit: true, interactive: false)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if pan.numberOfTouches == 0 { origin = touch.location(in: pan.view) }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = pan.location(in: pan.view)
        let translation = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard !renderer.isSuspended, !reader.selecting, abs(translation.x) > abs(translation.y), reader.webView.bounds.width > 0 else {
            return false
        }
        let direction: PageDirection = translation.x < 0 ? .next : .prev
        renderer.requestPages()
        return !pending.isEmpty || renderer.isPreparing(direction) || renderer.anchor.flatMap {
            renderer.neighbor(of: $0, direction)
        } != nil
    }

    private func travel(for direction: PageDirection) -> CGFloat {
        let bounds = reader.webView.bounds
        let available = direction == .next ? origin.x - bounds.minX : bounds.maxX - origin.x
        return max(bounds.width / 2, available)
    }

    private func dragPosition(for direction: PageDirection) -> Position {
        let bounds = reader.webView.bounds
        let point = pan.location(in: pan.view)
        let distance = (origin.x - point.x) * CGFloat(direction.step)
        let progress = min(1, max(0, distance / travel(for: direction)))
        let lift = 4 * progress * (1 - progress)
        let vertical = (origin.y - point.y) * 0.75 + (origin.y - bounds.midY) * 0.18
        let tilt = atan2(vertical * lift, bounds.width)
        let limit = atan2(min(progress, 1 - progress) * bounds.width, bounds.height)
        return Position(progress: progress, tilt: min(limit, max(-limit, tilt)))
    }

    @objc private func handlePan() {
        switch pan.state {
        case .began:
            dragging = pan.location(in: pan.view).x < origin.x ? .next : .prev
            beginIfReady()
        case .changed:
            link?.isPaused = false
        case .ended, .cancelled, .failed:
            guard let direction = dragging else { return }
            dragging = nil
            let progress = dragPosition(for: direction).progress
            let velocity = -pan.velocity(in: pan.view).x * CGFloat(direction.step) / travel(for: direction)
            let projected = progress + velocity * 0.2
            let commit = pan.state == .ended && progress >= 0.05 && projected > 0.35
            if destination != nil, animation == nil, following == nil {
                settle(velocity: velocity, commit: commit, interactive: true)
            } else if commit, destination == nil, pending.isEmpty {
                turn(direction, velocity: velocity)
            } else {
                beginIfReady()
            }
        default:
            break
        }
    }

    private func settle(velocity: CGFloat, commit: Bool, interactive: Bool) {
        guard let destination else { return }
        let progress = position.progress
        let end: CGFloat = commit ? 1 : 0
        let distance = abs(end - progress)
        let speed = min(Self.maximumSpeed, max(0, commit ? velocity : -velocity))
        let duration = max(0.12, 0.4 * sqrt(distance) / (1 + speed * 0.15))
        let slope = progress > 0 && distance > 0 ? min(3, speed * duration / distance) : 0
        animation = Animation(duration: duration, from: position, to: end, slope: slope, automaticTilt: !interactive)
        link?.isPaused = false
        if commit {
            renderer.move(to: destination)
            following = Task { [weak self, reader] in
                guard !Task.isCancelled else { return }
                await reader.show(destination.position)
                guard !Task.isCancelled, let self else { return }
                following = nil
                finishIfReady()
            }
        }
    }

    private func advance(_ link: CADisplayLink) {
        let elapsed = link.timestamp - lastFrameTime
        guard elapsed > 0 else { return }
        lastFrameTime = link.timestamp
        let rate = animation != nil && !pending.isEmpty ? 1.5 : 1.0
        let interval = min(elapsed, 1.0 / 60) * rate
        let target: Position
        if let animation {
            target = animation.target(after: interval)
        } else if let dragging {
            target = dragPosition(for: dragging)
        } else {
            return
        }
        let next = position.moving(toward: target, by: Self.maximumSpeed * interval)
        let tilt = animation?.automaticTilt == true ? nil : next.tilt
        var completion: (@MainActor @Sendable () -> Void)?
        if let animation, animation.elapsed + interval >= animation.duration, next == target {
            completion = { [weak self, weak link] in
                guard let self, let link, self.link === link else { return }
                self.link = nil
                self.animation = nil
                self.finishIfReady()
            }
        }
        guard surface.draw(progress: next.progress, tilt: tilt, onPresented: completion) else { return }
        surface.isHidden = false
        position = next
        if completion != nil {
            link.invalidate()
        } else if animation != nil {
            animation?.elapsed += interval
        } else {
            link.isPaused = position == target
        }
    }

    private func finishIfReady() {
        guard following == nil, animation == nil else { return }
        destination = nil
        surface.isHidden = true
        surface.clear()
        updateGestures()
        beginIfReady()
    }
}
