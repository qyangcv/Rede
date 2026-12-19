import SwiftUI

private enum StyleDropdown {
    case fonts
}

struct StyleSheet: View {
    @Binding var style: ReaderStyle
    @Binding var appearance: Appearance
    @Binding var transition: PageTransition
    @Binding var brightness: Double
    @Binding var showsStatus: Bool
    var convertToSimplified: Binding<Bool>? = nil

    @State private var contentHeight: CGFloat?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                row("亮度") {
                    HStack(spacing: 9) {
                        Slider(value: $brightness, in: 0.3...1) {
                            Text("亮度")
                        }
                        .labelsHidden()
                        Image(systemName: "sun.max")
                            .accessibilityHidden(true)
                    }
                }

                row("字体") {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            fontButton
                            Spacer()
                            fontSize
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            fontButton
                            fontSize
                        }
                    }
                    .font(.footnote)
                }

                if let weight = style.fontWeight, style.font.weights.count > 1 {
                    row("字重") {
                        HStack(spacing: 9) {
                            FontWeightSlider(weights: style.font.weights,
                                             weight: Binding(get: { weight }, set: { style.fontWeight = $0 }))
                            Text(weightName(weight)).font(.footnote)
                                .frame(minWidth: 32)
                        }
                    }
                }

                if let convertToSimplified {
                    row("繁体转简体") {
                        Picker("繁体转简体", selection: convertToSimplified) {
                            Text("关闭").tag(false)
                            Text("开启").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }

                row("行距") {
                    spacingPicker("行距", selection: $style.lineSpacing)
                }
                row("段距") {
                    spacingPicker("段距", selection: $style.paraSpacing)
                }
                row("外观") {
                    Picker("外观", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                row("颜色") {
                    ColorSwatches(selection: $style.background)
                }
                row("材质") {
                    PaperPicker(paper: $style.paper)
                }
                row("翻页") {
                    Picker("翻页", selection: $transition) {
                        ForEach(PageTransition.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                row("时间和电量") {
                    Picker("时间和电量", selection: $showsStatus) {
                        Text("显示").tag(true)
                        Text("隐藏").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([contentHeight.map { .height($0) } ?? .medium])
        .presentationContentInteraction(.scrolls)
        .dropdownHost(background: ChromeStyle(background: style.background, level: .card)) { (_: StyleDropdown) in
            FontDropdown(selection: $style.font)
        }
    }

    private var fontButton: some View {
        DropdownButton(item: StyleDropdown.fonts, alignment: .leading, size: .compact) { open in
            HStack(spacing: 4) {
                Text(style.font.name)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .accessibilityLabel("字体，\(style.font.name)")
    }

    private var fontSize: some View {
        HStack {
            Text("\(style.fontScale)%").monospacedDigit()
            Stepper("字号", value: $style.fontScale, in: ReaderStyle.fontScaleRange,
                    step: ReaderStyle.fontScaleStep)
                .labelsHidden()
                .accessibilityValue("\(style.fontScale)%")
        }
    }

    private func spacingPicker(_ title: String, selection: Binding<Spacing>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Spacing.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            Text(title).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func weightName(_ weight: Int) -> String {
        let weights = style.font.weights
        let names = weights.count == 5 ? ["细", "较细", "适中", "较粗", "粗"] : ["细", "适中", "粗"]
        return weights.firstIndex(of: weight).map { names[$0] } ?? ""
    }
}
