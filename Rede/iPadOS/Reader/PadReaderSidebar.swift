import SwiftUI
import UIKit

enum PadReaderSection: String, CaseIterable {
    case toc = "目录"
    case annotations = "标注"
    case search = "搜索"

    var symbol: String {
        switch self {
        case .toc: "list.bullet"
        case .annotations: "highlighter"
        case .search: "magnifyingglass"
        }
    }
}

struct PadReaderSidebar: View {
    @Environment(ReaderSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let section: PadReaderSection
    let reader: Reader
    let search: ReaderSearch
    @Binding var annotationKind: Annotation.Kind
    let onChoose: (Int) -> Void
    let onNavigate: () -> Void
    let onClose: () -> Void
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 360
    @State private var tocCollapseAllCount = 0

    var body: some View {
        VStack(spacing: 0) {
            switch section {
            case .toc:
                PanelHeader(title: "目录") {}
                TOCList(items: session.toc, current: session.chapter?.id,
                        collapsed: Binding(get: { session.collapsedTOC }, set: { session.collapsedTOC = $0 }),
                        collapseAllCount: tocCollapseAllCount) { entry in
                    onNavigate()
                    session.jump(to: entry)
                }
                if TOCTree.hasHierarchy(in: session.toc) {
                    let allCollapsed = TOCTree.areAllCollapsed(session.collapsedTOC, in: session.toc)
                    Divider()
                    HStack {
                        Spacer()
                        Button {
                            if allCollapsed {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                    TOCTree.expandAll(collapsed: &session.collapsedTOC)
                                }
                            } else {
                                TOCTree.collapseAll(in: session.toc, collapsed: &session.collapsedTOC)
                                tocCollapseAllCount += 1
                            }
                        } label: {
                            Label(allCollapsed ? "全部展开" : "全部折叠",
                                  systemImage: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                                .mobileIcon(.panelAction)
                                .foregroundStyle(.secondary)
                                .frame(minHeight: PadReaderChrome.target)
                                .padding(.horizontal, 10)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                    }
                    .padding(.top, PadReaderChrome.spacing)
                }
            case .annotations:
                AnnotationSheet(kind: $annotationKind) { annotation in
                    onNavigate()
                    session.jump(to: annotation)
                }
                .contentMargins(.horizontal, PadReaderChrome.spacing, for: .scrollContent)
            case .search:
                ReaderSearchSheet(search: search, reader: reader, onChoose: onChoose)
            }
        }
        .padding(PadReaderChrome.spacing)
        .frame(maxWidth: columnWidth, maxHeight: .infinity, alignment: .top)
        .gesture(SidebarDismissGesture(enabled: section != .annotations, onClose: onClose))
        .accessibilityAction(.escape, onClose)
    }
}

private struct SidebarDismissGesture: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let onClose: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(enabled: enabled)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.enabled = enabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .ended else { return }
        let drag = pan.translation(in: pan.view)
        if drag.x < -PadReaderChrome.target && -drag.x > abs(drag.y) { onClose() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled: Bool

        init(enabled: Bool) {
            self.enabled = enabled
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x < -2 * abs(velocity.y)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === (other.view as? UIScrollView)?.panGestureRecognizer
        }
    }
}
