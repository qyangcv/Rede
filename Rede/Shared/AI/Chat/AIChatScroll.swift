import SwiftUI

struct AIChatScroll {
    var isPinnedToBottom = true
    fileprivate var isUserScrolling = false
    fileprivate var lastOffset: CGFloat = 0

    var shouldFollow: Bool { isPinnedToBottom && !isUserScrolling }

    fileprivate mutating func update(_ metrics: ScrollMetrics, threshold: CGFloat) {
        if metrics.distanceFromBottom <= threshold {
            isPinnedToBottom = true
        } else if isUserScrolling || metrics.offsetY < lastOffset - 1 {
            isPinnedToBottom = false
        }
        lastOffset = metrics.offsetY
    }
}

struct AIChatScrollTracking: ViewModifier {
    @Binding var scroll: AIChatScroll
    let threshold: CGFloat
    var position: Binding<ScrollPosition>?

    func body(content: Content) -> some View {
        positioned(content)
            .onScrollPhaseChange { _, phase in
                scroll.isUserScrolling = phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    offsetY: geometry.contentOffset.y + geometry.contentInsets.top,
                    maxOffsetY: max(0, geometry.contentSize.height - geometry.containerSize.height)
                )
            } action: { _, metrics in
                scroll.update(metrics, threshold: threshold)
            }
    }

    @ViewBuilder private func positioned(_ content: Content) -> some View {
        if let position {
            content
                .scrollPosition(position)
                .onAppear {
                    scroll.isPinnedToBottom = position.wrappedValue.point == nil
                }
                .onDisappear {
                    position.wrappedValue = scroll.isPinnedToBottom
                        ? ScrollPosition(edge: .bottom)
                        : ScrollPosition(y: scroll.lastOffset)
                }
        } else {
            content
        }
    }
}

private struct ScrollMetrics: Equatable {
    let offsetY: CGFloat
    let maxOffsetY: CGFloat

    var distanceFromBottom: CGFloat {
        max(0, maxOffsetY - offsetY)
    }
}
