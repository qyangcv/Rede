import AppKit
import SwiftUI

struct SplitDivider: View {
    @Binding var width: CGFloat
    @Binding var isDragging: Bool
    let minWidth: CGFloat
    let maxWidth: CGFloat
    var onCommit: ((CGFloat) -> Void)? = nil

    @State private var hovering = false

    private var isHighlighted: Bool { hovering || isDragging }

    private var lineWidth: CGFloat {
        if isDragging { return 3.5 }
        if hovering { return 3 }
        return 1.5
    }

    private var lineColor: Color {
        if isDragging { return Color.accentColor.opacity(0.9) }
        if hovering { return Color.accentColor.opacity(0.6) }
        return Color.primary.opacity(0.14)
    }

    var body: some View {
        Color.clear
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .overlay {
                Rectangle()
                    .fill(lineColor)
                    .frame(width: lineWidth)
                    .frame(maxHeight: .infinity)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.14), value: isHighlighted)
                    .animation(.easeOut(duration: 0.1), value: isDragging)
            }
            .overlay {
                SplitResizeHandle(
                    currentWidth: { width },
                    onResize: { proposed in
                        width = min(max(proposed.rounded(), minWidth), maxWidth)
                    },
                    onHoverChange: { inside in
                        hovering = inside
                    },
                    onDragChange: { dragging in
                        let wasDragging = isDragging
                        isDragging = dragging
                        if wasDragging, !dragging {
                            onCommit?(width)
                        }
                    }
                )
                .frame(width: 10)
                .frame(maxHeight: .infinity)
                .ignoresSafeArea(edges: .top)
            }
    }
}

private struct SplitResizeHandle: NSViewRepresentable {
    let currentWidth: () -> CGFloat
    let onResize: (CGFloat) -> Void
    let onHoverChange: (Bool) -> Void
    let onDragChange: (Bool) -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.currentWidth = currentWidth
        view.onResize = onResize
        view.onHoverChange = onHoverChange
        view.onDragChange = onDragChange
        return view
    }

    func updateNSView(_ nsView: HandleView, context: Context) {
        nsView.currentWidth = currentWidth
        nsView.onResize = onResize
        nsView.onHoverChange = onHoverChange
        nsView.onDragChange = onDragChange
    }

    final class HandleView: NSView {
        var currentWidth: (() -> CGFloat)?
        var onResize: ((CGFloat) -> Void)?
        var onHoverChange: ((Bool) -> Void)?
        var onDragChange: ((Bool) -> Void)?

        private var trackingArea: NSTrackingArea?
        private var isHovering = false
        private var isDragging = false
        private var dragStartX: CGFloat = 0
        private var dragStartWidth: CGFloat = 0

        private var isMouseInside: Bool {
            guard let window else { return false }
            let location = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return bounds.contains(location)
        }

        private func setHovering(_ inside: Bool, deferNotify: Bool = false) {
            guard isHovering != inside else { return }
            isHovering = inside
            if deferNotify {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.onHoverChange?(self.isHovering)
                }
            } else {
                onHoverChange?(inside)
            }
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if trackingArea == nil {
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                    owner: self,
                    userInfo: nil
                )
                addTrackingArea(area)
                trackingArea = area
            }
            if isHovering, !isDragging, !isMouseInside {
                setHovering(false, deferNotify: true)
            }
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseEntered(with event: NSEvent) {
            guard isMouseInside else { return }
            NSCursor.resizeLeftRight.set()
            setHovering(true)
        }

        override func mouseMoved(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseExited(with event: NSEvent) {
            if !isDragging {
                setHovering(false)
            }
        }

        override func mouseDown(with event: NSEvent) {
            isDragging = true
            dragStartX = NSEvent.mouseLocation.x
            dragStartWidth = currentWidth?() ?? 380
            onDragChange?(true)
            NSCursor.resizeLeftRight.set()
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging else { return }
            let delta = NSEvent.mouseLocation.x - dragStartX
            onResize?(dragStartWidth - delta)
            NSCursor.resizeLeftRight.set()
        }

        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            isDragging = false
            onDragChange?(false)
            let location = convert(event.locationInWindow, from: nil)
            let inside = bounds.contains(location)
            setHovering(inside)
            if inside {
                NSCursor.resizeLeftRight.set()
            } else {
                window?.invalidateCursorRects(for: self)
                NSCursor.arrow.set()
            }
        }
    }
}
