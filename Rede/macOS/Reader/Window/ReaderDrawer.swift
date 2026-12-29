import SwiftData
import SwiftUI

enum ReaderDrawer {
    case toc, search, annotations, style

    var isTrailing: Bool {
        self == .annotations || self == .style
    }
}

struct ReaderDrawerOverlay: View {
    let drawer: ReaderDrawer?
    let search: ReaderSearch
    @Binding var annotationKind: Annotation.Kind
    let onUpdateSearch: (String) -> Void
    let onChooseSearchHit: (Int) -> Void
    let onClose: () -> Void

    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var settings = Settings.shared

    private var navigationBackground: Color {
        settings.readerStyle.background.swatch(for: colorScheme)
            .mix(with: TextColor.swatch(for: colorScheme), by: colorScheme == .dark ? 0.06 : 0.03)
    }

    var body: some View {
        ZStack {
            if drawer != nil {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture(perform: onClose)
                    .transition(.opacity)
            }

            if let drawer {
                let isTrailing = drawer.isTrailing
                let width: CGFloat = 300
                drawerContent(drawer)
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background {
                        navigationBackground.ignoresSafeArea(edges: .top)
                    }
                    .geometryGroup()
                    .frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
                    .transition(.offset(x: isTrailing ? width : -width))
                    .id(isTrailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.snappy(duration: 0.22), value: drawer)
    }

    @ViewBuilder
    private func drawerContent(_ drawer: ReaderDrawer) -> some View {
        switch drawer {
        case .toc:
            VStack(spacing: 0) {
                TOCList(items: session.toc, current: session.chapter?.id,
                        collapsed: Binding(get: { session.collapsedTOC }, set: { session.collapsedTOC = $0 })) { entry in
                    onClose()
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
                                .labelStyle(.iconOnly)
                                .frame(width: 28, height: 28)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .help(allCollapsed ? "全部展开" : "全部折叠")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
            }
        case .search:
            ReaderSearchView(search: search, onQueryChange: onUpdateSearch,
                             onChoose: onChooseSearchHit, onClose: onClose)
                .transaction { $0.animation = nil }
        case .annotations:
            AnnotationPanel(book: session.book, toc: session.toc, bookmarks: session.bookmarks,
                            highlights: session.highlights, kind: $annotationKind,
                            progress: session.progress(of:), displayText: session.displayText) { annotation in
                onClose()
                session.jump(to: annotation)
            } onDelete: { annotation in
                session.deleteAnnotation(id: annotation.id)
            }
        case .style:
            StylePanel(style: $settings.readerStyle, appearance: $settings.appearance,
                       pageLayout: $settings.readerPageLayout, pageMargin: $settings.readerPageMargin,
                       convertToSimplified: session.showsChineseConversion ? Binding(
                           get: { session.chineseConversion == .toSimplified },
                           set: { session.setChineseConversion($0 ? .toSimplified : nil, context: modelContext) }
                       ) : nil)
        }
    }
}
