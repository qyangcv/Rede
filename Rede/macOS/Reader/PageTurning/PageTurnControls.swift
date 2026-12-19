import AppKit
import SwiftUI

struct PageTurnControls: ViewModifier {
    let viewport: PageViewport?
    let marginNoteRects: [CGRect]
    let enabled: Bool
    let canTurnBack: Bool
    let canTurnForward: Bool
    let turn: (PageDirection) -> Void

    @State private var hoveredEdge: PageDirection?
    @State private var hoveredTurnButton: PageDirection?
    @State private var surfaceSize: CGSize = .zero

    func body(content: Content) -> some View {
        let previous = showTurnButton(.prev)
        let next = showTurnButton(.next)
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { surfaceSize = $0 }
            .overlay {
                EdgeHoverTracker(
                    leadingWidth: turnTriggerWidth(.prev),
                    trailingWidth: turnTriggerWidth(.next)
                ) { edge in
                    if hoveredEdge != edge {
                        hoveredEdge = edge
                    }
                }
                .ignoresSafeArea(edges: .top)
            }
            .overlay(alignment: .leading) {
                if previous { button(.prev) }
            }
            .overlay(alignment: .trailing) {
                if next { button(.next) }
            }
            .animation(.easeOut(duration: 0.16), value: previous)
            .animation(.easeOut(duration: 0.16), value: next)
    }

    private func button(_ direction: PageDirection) -> some View {
        PageTurnButton(direction: direction) {
            turn(direction)
        } onHoverChange: { hovering in
            if hovering {
                hoveredTurnButton = direction
            } else if hoveredTurnButton == direction {
                hoveredTurnButton = nil
            }
        }
        .padding(direction == .prev ? .leading : .trailing, turnButtonInset(direction))
        .transition(.opacity)
    }

    private func blankMarginWidth(_ direction: PageDirection) -> CGFloat {
        guard let viewport else { return 0 }
        return direction == .prev
            ? CGFloat(viewport.contentLeft)
            : CGFloat(viewport.width - viewport.contentRight)
    }

    private func turnButtonInset(_ direction: PageDirection) -> CGFloat {
        let margin = blankMarginWidth(direction)
        guard margin > 0 else { return 14 }
        return max(margin / 2 - PageTurnButton.hitWidth / 2, 4)
    }

    private func turnTriggerWidth(_ direction: PageDirection) -> CGFloat {
        viewport == nil ? 72 : max(blankMarginWidth(direction), 64)
    }

    private func isTurnButtonBlockedByMarginNotes(_ direction: PageDirection) -> Bool {
        guard !marginNoteRects.isEmpty, surfaceSize.width > 0, surfaceSize.height > 0 else { return false }
        let inset = turnButtonInset(direction)
        let x: CGFloat = direction == .prev
            ? inset
            : surfaceSize.width - inset - PageTurnButton.hitWidth
        let y = (surfaceSize.height - PageTurnButton.hitHeight) / 2
        let buttonRect = CGRect(x: x, y: y, width: PageTurnButton.hitWidth, height: PageTurnButton.hitHeight)
            .insetBy(dx: -8, dy: -8)
        return marginNoteRects.contains { $0.intersects(buttonRect) }
    }

    private func showTurnButton(_ direction: PageDirection) -> Bool {
        guard enabled, hoveredEdge == direction || hoveredTurnButton == direction else { return false }
        let canTurn = direction == .prev ? canTurnBack : canTurnForward
        return canTurn && !isTurnButtonBlockedByMarginNotes(direction)
    }
}

private struct PageTurnButton: View {
    static let hitWidth: CGFloat = 36
    static let hitHeight: CGFloat = 64

    let direction: PageDirection
    let action: () -> Void
    let onHoverChange: (Bool) -> Void

    @State private var hovering = false

    private var title: String {
        direction == .prev ? "上一页" : "下一页"
    }

    private var systemImage: String {
        direction == .prev ? "chevron.left" : "chevron.right"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.primary.opacity(hovering ? 0.9 : 0.5))
                .offset(x: hovering ? (direction == .prev ? -2 : 2) : 0)
                .frame(width: Self.hitWidth, height: Self.hitHeight)
                .contentShape(.rect)
        }
        .buttonStyle(PageTurnButtonStyle(hovering: hovering))
        .help(title)
        .accessibilityLabel(title)
        .onHover { inside in
            hovering = inside
            onHoverChange(inside)
        }
        .onDisappear {
            if hovering {
                hovering = false
                onHoverChange(false)
            }
        }
        .animation(.easeOut(duration: 0.16), value: hovering)
    }
}

private struct PageTurnButtonStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : (hovering ? 1.08 : 1))
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct EdgeHoverTracker: NSViewRepresentable {
    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let onEdgeChange: (PageDirection?) -> Void

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.leadingWidth = leadingWidth
        view.trailingWidth = trailingWidth
        view.onEdgeChange = onEdgeChange
        return view
    }

    func updateNSView(_ nsView: TrackerView, context: Context) {
        nsView.leadingWidth = leadingWidth
        nsView.trailingWidth = trailingWidth
        nsView.onEdgeChange = onEdgeChange
    }

    final class TrackerView: NSView {
        var leadingWidth: CGFloat = 72
        var trailingWidth: CGFloat = 72
        var onEdgeChange: ((PageDirection?) -> Void)?
        private var trackingArea: NSTrackingArea?
        private var currentEdge: PageDirection?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            update(with: event)
        }

        override func mouseMoved(with event: NSEvent) {
            update(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            setEdge(nil)
        }

        private func update(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point),
                  point.y >= 56,
                  point.y <= bounds.height - 60 else {
                setEdge(nil)
                return
            }
            if point.x <= leadingWidth {
                setEdge(.prev)
            } else if point.x >= bounds.width - trailingWidth {
                setEdge(.next)
            } else {
                setEdge(nil)
            }
        }

        private func setEdge(_ edge: PageDirection?) {
            guard currentEdge != edge else { return }
            currentEdge = edge
            onEdgeChange?(edge)
        }
    }
}
