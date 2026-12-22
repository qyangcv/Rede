import SwiftUI
import UIKit

struct PadStylePanel: View {
    let onClose: () -> Void
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 360
    private let gap = PadReaderChrome.spacing

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                PadStyleControls(width: geometry.size.width)
                    .padding(gap * 2)
                    .background {
                        Color.clear
                            .contentShape(.rect)
                            .gesture(StylePanelDismissGesture(onClose: onClose))
                            .accessibilityHidden(true)
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: columnWidth, maxHeight: .infinity, alignment: .top)
        .accessibilityAction(.escape, onClose)
    }
}

private struct StylePanelDismissGesture: UIGestureRecognizerRepresentable {
    let onClose: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .ended else { return }
        let drag = pan.translation(in: pan.view)
        if drag.x > PadReaderChrome.target && drag.x > abs(drag.y) { onClose() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > 2 * abs(velocity.y)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === (other.view as? UIScrollView)?.panGestureRecognizer
        }
    }
}

struct PadStyleSheet: View {
    let width: CGFloat
    let onClose: () -> Void
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.2)))
    private var dragOffset: CGFloat = 0
    private let inset: CGFloat = 20

    var body: some View {
        let controls = PadStyleControls(width: width - 2 * inset)
        ViewThatFits(in: .vertical) {
            controls.fixedSize(horizontal: false, vertical: true)
            ScrollView { controls }
                .scrollBounceBehavior(.basedOnSize)
        }
        .padding(inset)
        .background {
            Color.clear
                .contentShape(.rect)
                .gesture(dismissGesture)
                .accessibilityHidden(true)
        }
        .padReaderSurface()
        .offset(y: dragOffset)
        .accessibilityAction(.escape, onClose)
    }

    private var dismissGesture: some Gesture {
        DragGesture(coordinateSpace: .global)
            .updating($dragOffset) { value, offset, _ in
                offset = max(0, value.translation.height)
            }
            .onEnded { value in
                let drag = value.translation
                if drag.height > PadReaderChrome.target && drag.height > abs(drag.width) { onClose() }
            }
    }
}

private struct PadStyleControls: View {
    let width: CGFloat
    @Bindable private var settings = Settings.shared
    private var fields = TouchStyleFields()
    @ScaledMetric(relativeTo: .body) private var inlineWidth: CGFloat = 310
    @ScaledMetric(relativeTo: .body) private var minimumColumnWidth: CGFloat = 260
    @Environment(\.dynamicTypeSize) private var typeSize
    private let gap = PadReaderChrome.spacing
    private let columnSpacing: CGFloat = 20

    var body: some View {
        if width >= 2 * (minimumColumnWidth + columnSpacing) {
            VStack(spacing: gap * 2) {
                HStack(alignment: .top, spacing: columnSpacing) {
                    typography
                    Divider()
                    typesetting
                }
                Divider()
                HStack(alignment: .top, spacing: columnSpacing) {
                    appearance
                    Divider()
                    reading
                }
            }
        } else {
            VStack(alignment: .leading, spacing: gap * 1.5) {
                typography
                Divider()
                typesetting
                Divider()
                appearance
                Divider()
                reading
            }
        }
    }

    private var typography: some View {
        section("文字") {
            row("字体") { fields.fontButton.lineLimit(1) }
            row("字号") { fields.fontSize }
            if let weight = settings.readerStyle.fontWeight, settings.readerStyle.font.weights.count > 1 {
                row("字重") { fields.weight(weight) }
            }
            if fields.showsConversion {
                row("繁转简") { fields.conversion }
            }
        }
    }

    private var typesetting: some View {
        section("排版") {
            row("行距") { fields.spacingPicker("行距", selection: $settings.readerStyle.lineSpacing) }
            row("段距") { fields.spacingPicker("段距", selection: $settings.readerStyle.paraSpacing) }
            row("布局") {
                Picker("布局", selection: $settings.readerPageLayout) {
                    ForEach(ReaderPageLayout.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            row("边距") {
                HStack {
                    Text("\(settings.readerPageMargin)%").monospacedDigit()
                    Stepper("边距", value: $settings.readerPageMargin, in: Settings.readerPageMarginRange)
                        .labelsHidden()
                        .accessibilityValue("\(settings.readerPageMargin)%")
                }
            }
        }
    }

    private var appearance: some View {
        section("外观") {
            row("模式") { fields.appearance }
            row("背景") { ColorSwatches(selection: $settings.readerStyle.background) }
            row("材质") { PaperPicker(paper: $settings.readerStyle.paper) }
        }
    }

    private var reading: some View {
        section("阅读") {
            row("亮度") { fields.brightness }
            row("翻页动画") { fields.pageTransition }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: gap / 2) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        let stacked = typeSize.isAccessibilitySize || width < inlineWidth
        let arrangement = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: gap / 2))
                                  : AnyLayout(HStackLayout(spacing: gap))
        return arrangement {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: PadReaderChrome.target)
    }
}
