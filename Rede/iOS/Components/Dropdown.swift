import SwiftUI

enum DropdownSize {
    case standard(CGFloat)
    case compact
}

private struct DropdownColumns {
    let scale: CGFloat
    let cardInset: CGFloat = 6
    let rowInset: CGFloat = 8
    let gap: CGFloat = 8

    var checkWidth: CGFloat { 14 * scale }
    var iconWidth: CGFloat { 20 * scale }
    var textInset: CGFloat { rowInset + checkWidth + gap }
}

private struct DropdownAnchor<Item> {
    let item: Item
    let alignment: HorizontalAlignment
    let size: DropdownSize
    var frame: CGRect
}

@Observable
private final class DropdownState<Item> {
    var anchor: DropdownAnchor<Item>?
}

struct DropdownButton<Item: Equatable, Label: View>: View {
    let item: Item
    let alignment: HorizontalAlignment
    let size: DropdownSize
    @ViewBuilder let label: (Bool) -> Label

    @Environment(DropdownState<Item>.self) private var menu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = CGRect.zero

    private var isOpen: Bool { menu.anchor?.item == item }

    var body: some View {
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22, extraBounce: 0)) {
                menu.anchor = DropdownAnchor(item: item, alignment: alignment, size: size, frame: frame)
            }
        } label: {
            label(isOpen)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bounds in
            frame = bounds
            if isOpen { menu.anchor?.frame = bounds }
        }
        .onDisappear {
            if isOpen { menu.anchor = nil }
        }
    }
}

extension View {
    func dropdownContentInsets() -> some View {
        modifier(DropdownContentInsets())
    }

    func dropdownHost<Item, Options: View>(
        background: some ShapeStyle,
        @ViewBuilder options: @escaping (Item) -> Options
    ) -> some View {
        modifier(DropdownHost(background: background, options: options))
    }
}

private struct DropdownContentInsets: ViewModifier {
    @Environment(\.dropdownColumns) private var columns

    func body(content: Content) -> some View {
        content
            .padding(.leading, columns.textInset)
            .padding(.trailing, columns.rowInset)
    }
}

struct DropdownDivider: View {
    var body: some View {
        Divider().dropdownContentInsets().padding(.vertical, 4)
    }
}

private struct DropdownHost<Item, Background: ShapeStyle, Options: View>: ViewModifier {
    let background: Background
    let options: (Item) -> Options
    @State private var menu = DropdownState<Item>()
    private var columns: DropdownColumns { DropdownColumns(scale: scale) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content
            .environment(menu)
            .accessibilityHidden(menu.anchor != nil)
            .overlay {
                GeometryReader { proxy in
                    if let anchor = menu.anchor {
                        Color.clear
                            .ignoresSafeArea(.container)
                            .contentShape(.rect)
                            .onTapGesture { dismiss {} }
                            .accessibilityHidden(true)
                        dropdown(anchor, in: proxy)
                    }
                }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background { menu.anchor = nil }
            }
    }

    private func dropdown(_ anchor: DropdownAnchor<Item>, in proxy: GeometryProxy) -> some View {
        let origin = proxy.frame(in: .global).origin
        let button = anchor.frame.offsetBy(dx: -origin.x, dy: -origin.y)
        let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 12, dy: 6)
        let above = button.minY - 6 - area.minY
        let below = area.maxY - button.maxY - 6
        let up = above > below
        let compact: Bool
        let width: CGFloat?
        switch anchor.size {
        case .standard(let preferred):
            compact = false
            width = min(preferred * scale, area.width)
        case .compact:
            compact = true
            width = nil
        }
        let layout = DropdownLayout(area: area, button: button, alignment: anchor.alignment, width: width,
                                    up: up, textInset: columns.cardInset + columns.textInset)
        let pivot = UnitPoint(x: anchor.alignment == .trailing ? 1 : anchor.alignment == .leading ? 0 : 0.5,
                              y: up ? 1 : 0)
        let transition = AnyTransition.scale(scale: 0.94, anchor: pivot).combined(with: .opacity)

        return layout {
            card(anchor.item)
                .font(compact ? .footnote : .subheadline)
                .environment(\.dropdownColumns, columns)
                .environment(\.dropdownRowHeight, compact && !typeSize.isAccessibilitySize ? 36 : 44)
                .floatingSurface(background, radius: compact ? 16 : 18)
                .transition(reduceMotion ? .opacity : transition)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { dismiss {} }
    }

    private func card(_ item: Item) -> some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            options(item)
        }
        .padding(columns.cardInset)
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
                .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(.primary)
        .environment(\.dropdownAction, DropdownAction(perform: dismiss))
    }

    private func dismiss(_ action: @escaping () -> Void) {
        guard menu.anchor != nil else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.14), completionCriteria: .removed) {
            menu.anchor = nil
        } completion: {
            action()
        }
    }
}

private struct DropdownLayout: Layout {
    let area: CGRect
    let button: CGRect
    let alignment: HorizontalAlignment
    let width: CGFloat?
    let up: Bool
    let textInset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = subviews[0]
        let w = width ?? min(area.width, max(120, card.sizeThatFits(.unspecified).width))
        let x = switch alignment {
        case .leading: button.minX - textInset
        case .trailing: button.maxX - w
        default: button.midX - w / 2
        }
        let y = up ? button.minY - 6 : button.maxY + 6
        let height = up ? y - area.minY : area.maxY - y
        let left = min(max(x, area.minX), area.maxX - w)
        card.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + y),
                   anchor: up ? .bottomLeading : .topLeading,
                   proposal: ProposedViewSize(width: w, height: max(0, height)))
    }
}

private struct DropdownAction {
    let perform: (@escaping () -> Void) -> Void
}

private extension EnvironmentValues {
    @Entry var dropdownColumns = DropdownColumns(scale: 1)
    @Entry var dropdownRowHeight: CGFloat = 44
    @Entry var dropdownAction = DropdownAction { $0() }
}

struct DropdownRow: View {
    let title: String
    var systemImage: String?
    var detail: String?
    var selected: Bool?
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dropdownRowHeight) private var rowHeight
    @Environment(\.dropdownAction) private var dropdown
    @Environment(\.dropdownColumns) private var columns

    var body: some View {
        Button { dropdown.perform(action) } label: {
            HStack(alignment: .firstTextBaseline, spacing: columns.gap) {
                Image(systemName: "checkmark")
                    .imageScale(.small)
                    .fontWeight(.semibold)
                    .frame(width: columns.checkWidth)
                    .opacity(selected == true ? 1 : 0)
                    .accessibilityHidden(true)
                if let systemImage {
                    Image(systemName: systemImage)
                        .frame(width: columns.iconWidth, alignment: .leading)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail, typeSize.isAccessibilitySize {
                        Text(detail).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let detail, !typeSize.isAccessibilitySize {
                    Text(detail).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
            }
            .padding(.horizontal, columns.rowInset)
            .padding(.vertical, 5)
            .frame(minHeight: rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(DropdownRowStyle())
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }
}

private struct DropdownRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.09 : 0), in: .rect(cornerRadius: 12))
    }
}

struct DropdownHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .dropdownContentInsets()
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}
