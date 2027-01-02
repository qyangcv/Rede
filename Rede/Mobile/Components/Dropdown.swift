import SwiftUI

nonisolated enum DropdownSize: Equatable {
    case standard(CGFloat? = nil)
    case atTouch(matchAnchorWidth: Bool)
    case compact

    var followsTouch: Bool {
        if case .atTouch = self { return true }
        return false
    }
}

enum DropdownTrigger {
    case tap
    case longPress(onTap: () -> Void)
}

private struct DropdownViewportKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct DropdownCheckmarkKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct DropdownColumns {
    let scale: CGFloat
    let hasCheckmarks: Bool
    let cardInset: CGFloat = 6
    let rowInset: CGFloat = 8
    let gap: CGFloat = 8

    var checkWidth: CGFloat { 14 * scale }
    var iconWidth: CGFloat { 20 * scale }
    var textInset: CGFloat { rowInset + (hasCheckmarks ? checkWidth + gap : 0) }
}

private struct DropdownAnchor<Item> {
    let item: Item
    let alignment: HorizontalAlignment
    let size: DropdownSize
    let press: CGPoint?
    var frame: CGRect
}

private struct DropdownLongPress: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        UILongPressGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .began { action(context.converter.localLocation) }
    }
}

private struct DropdownSecondaryClick: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        recognizer.buttonMaskRequired = .secondary
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        action(context.converter.localLocation)
    }
}

@Observable
private final class DropdownState<Item> {
    var anchor: DropdownAnchor<Item>?
}

struct DropdownButton<Item: Equatable, Label: View>: View {
    let item: Item
    let alignment: HorizontalAlignment
    let size: DropdownSize
    var trigger: DropdownTrigger = .tap
    @ViewBuilder let label: (Bool) -> Label

    @Environment(DropdownState<Item>.self) private var menu
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = CGRect.zero

    private var isOpen: Bool { menu.anchor?.item == item }

    var body: some View {
        control
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bounds in
                frame = bounds
                if isOpen { menu.anchor?.frame = bounds }
            }
            .onDisappear {
                if isOpen { menu.anchor = nil }
            }
    }

    @ViewBuilder
    private var control: some View {
        switch trigger {
        case .tap:
            Button { open() } label: { label(isOpen) }
                .buttonStyle(.plain)
        case .longPress(let onTap):
            label(isOpen)
                .contentShape(.rect)
                .gesture(DropdownLongPress { open(at: $0) })
                .gesture(DropdownSecondaryClick { open(at: $0) })
                .onTapGesture(perform: onTap)
                .sensoryFeedback(.impact(weight: .light), trigger: isOpen) { _, open in open }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onTap() }
                .accessibilityAction(named: "显示菜单") { open() }
        }
    }

    private func open(at press: CGPoint? = nil) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22, extraBounce: 0)) {
            menu.anchor = DropdownAnchor(item: item, alignment: alignment, size: size, press: press, frame: frame)
        }
    }
}

extension View {
    func dropdownViewport() -> some View {
        anchorPreference(key: DropdownViewportKey.self, value: .bounds) { $0 }
    }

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
    @State private var hasCheckmarks = false
    private var columns: DropdownColumns { DropdownColumns(scale: scale, hasCheckmarks: hasCheckmarks) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content
            .environment(menu)
            .accessibilityHidden(menu.anchor != nil)
            .overlayPreferenceValue(DropdownViewportKey.self) { viewport in
                GeometryReader { proxy in
                    if let anchor = menu.anchor {
                        Color.clear
                            .ignoresSafeArea(.container)
                            .contentShape(.rect)
                            .onTapGesture { dismiss {} }
                            .accessibilityHidden(true)
                        dropdown(anchor, in: proxy, viewport: viewport)
                    }
                }
                .onPreferenceChange(DropdownCheckmarkKey.self) { hasCheckmarks = $0 }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background { menu.anchor = nil }
            }
    }

    private func dropdown(_ anchor: DropdownAnchor<Item>, in proxy: GeometryProxy, viewport: Anchor<CGRect>?) -> some View {
        let frame = proxy.frame(in: .global)
        let button = anchor.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            .applying(CGAffineTransform(scaleX: proxy.size.width / frame.width, y: proxy.size.height / frame.height))
        let bounds = CGRect(origin: .zero, size: proxy.size)
        let visible = anchor.size.followsTouch ? viewport.map { proxy[$0].intersection(bounds) } : nil
        let area = (visible ?? bounds).insetBy(dx: 12, dy: 6)
        let compact = anchor.size == .compact
        let layout = DropdownLayout(area: area, button: button, alignment: anchor.alignment, size: anchor.size,
                                    scale: scale, press: anchor.press, textInset: columns.cardInset + columns.textInset)
        let pivot = layout.pivot(in: proxy.size)
        let transition = reduceMotion ? AnyTransition.opacity : .scale(scale: 0.94, anchor: pivot).combined(with: .opacity)

        return layout {
            card(anchor.item)
                .font(compact ? .footnote : .subheadline)
                .environment(\.dropdownColumns, columns)
                .environment(\.dropdownRowHeight, compact && !typeSize.isAccessibilitySize ? 36 : 44)
                .floatingSurface(background, radius: compact ? 16 : 18)
                .transition(anchor.size.followsTouch ? .identity : transition)
        }
        .transition(anchor.size.followsTouch ? transition : .identity)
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
    let size: DropdownSize
    let scale: CGFloat
    let press: CGPoint?
    let textInset: CGFloat

    private var up: Bool { button.midY > area.midY }

    private var touch: CGPoint {
        CGPoint(x: button.minX + (press?.x ?? button.width / 2),
                y: button.minY + (press?.y ?? button.height / 2))
    }

    func pivot(in container: CGSize) -> UnitPoint {
        if size.followsTouch {
            return UnitPoint(x: touch.x / container.width, y: touch.y / container.height)
        }
        return UnitPoint(x: alignment == .trailing ? 1 : alignment == .leading ? 0 : 0.5, y: up ? 1 : 0)
    }

    private func origin(at point: CGFloat, length: CGFloat, within range: ClosedRange<CGFloat>) -> CGFloat {
        let gap: CGFloat = 8
        let after = range.upperBound - point
        let before = point - range.lowerBound
        let forward = after >= length + gap || after >= before
        let start = forward ? point + gap : point - gap - length
        return max(range.lowerBound, min(start, range.upperBound - length))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = subviews[0]
        let preferred = switch size {
        case .standard(let width?): width * scale
        case .atTouch(true): max(button.width, card.sizeThatFits(.unspecified).width)
        case .atTouch(false), .standard(nil), .compact: max(120, card.sizeThatFits(.unspecified).width)
        }
        let w = min(area.width, preferred)
        if size.followsTouch {
            let proposal = ProposedViewSize(width: w, height: area.height)
            let height = card.sizeThatFits(proposal).height
            let left = origin(at: touch.x, length: w, within: area.minX...area.maxX)
            let top = origin(at: touch.y, length: height, within: area.minY...area.maxY)
            card.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + top),
                       anchor: .topLeading, proposal: proposal)
            return
        }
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
    @Entry var dropdownColumns = DropdownColumns(scale: 1, hasCheckmarks: false)
    @Entry var dropdownRowHeight: CGFloat = 44
    @Entry var dropdownAction = DropdownAction { $0() }
}

struct DropdownRow: View {
    let title: String
    var systemImage: String?
    var detail: String?
    var selected: Bool?
    var role: ButtonRole?
    var titleLineLimit: Int?
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dropdownRowHeight) private var rowHeight
    @Environment(\.dropdownAction) private var dropdown
    @Environment(\.dropdownColumns) private var columns

    var body: some View {
        Button(role: role) { dropdown.perform(action) } label: {
            HStack(alignment: .firstTextBaseline, spacing: columns.gap) {
                if columns.hasCheckmarks {
                    Image(systemName: "checkmark")
                        .mobileIcon(.dropdownChevron)
                        .frame(width: columns.checkWidth)
                        .opacity(selected == true ? 1 : 0)
                        .accessibilityHidden(true)
                }
                if let systemImage {
                    Image(systemName: systemImage)
                        .mobileIcon(.menuIcon)
                        .frame(width: columns.iconWidth, alignment: .center)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .lineLimit(titleLineLimit)
                        .truncationMode(.tail)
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
        .preference(key: DropdownCheckmarkKey.self, value: selected != nil)
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }
}

private struct DropdownRowStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .background(.primary.opacity(configuration.isPressed ? 0.09 : 0), in: .rect(cornerRadius: 12))
            .opacity(isEnabled ? 1 : 0.35)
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
