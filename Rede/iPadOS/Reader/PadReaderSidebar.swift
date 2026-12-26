import SwiftUI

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
    let onSection: (PadReaderSection) -> Void
    let onChoose: (Int) -> Void
    let onNavigate: () -> Void
    let onClose: () -> Void
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 360

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(PadReaderSection.allCases, id: \.self) { item in
                    Button { onSection(item) } label: {
                        ViewThatFits(in: .horizontal) {
                            Label(item.rawValue, systemImage: item.symbol)
                                .fixedSize()
                            Image(systemName: item.symbol)
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: PadReaderChrome.target)
                        .contentShape(.rect)
                        .background(section == item ? Color.primary.opacity(0.08) : .clear,
                                    in: PadReaderChrome.selection)
                    }
                    .accessibilityLabel(item.rawValue)
                    .accessibilityAddTraits(section == item ? .isSelected : [])
                }
            }
            .buttonStyle(.plain)
            .padding(.bottom, PadReaderChrome.spacing)
            .contentShape(.rect)
            .gesture(DragGesture().onEnded { value in
                let translation = value.translation
                if translation.width < -PadReaderChrome.target && -translation.width > abs(translation.height) { onClose() }
            })
            Divider()
            switch section {
            case .toc:
                TOCList(items: session.toc, current: session.chapter?.id,
                        collapsed: Binding(get: { session.collapsedTOC }, set: { session.collapsedTOC = $0 })) { entry in
                    onNavigate()
                    session.jump(to: entry)
                }
                if TOCTree.hasHierarchy(in: session.toc) {
                    let allCollapsed = TOCTree.areAllCollapsed(session.collapsedTOC, in: session.toc)
                    Divider()
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                if allCollapsed {
                                    TOCTree.expandAll(collapsed: &session.collapsedTOC)
                                } else {
                                    TOCTree.collapseAll(in: session.toc, collapsed: &session.collapsedTOC)
                                }
                            }
                        } label: {
                            Label(allCollapsed ? "全部展开" : "全部折叠",
                                  systemImage: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(minHeight: PadReaderChrome.target)
                                .padding(.horizontal, 10)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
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
        .accessibilityAction(.escape, onClose)
    }
}
