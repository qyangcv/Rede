#if os(iOS)
import SwiftData
import SwiftUI

enum StyleDropdown {
    case fonts
}

struct StyleSheet: View {
    private var fields = TouchStyleFields()
    @Bindable private var settings = Settings.shared
    @State private var contentHeight: CGFloat?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        controls
            .presentationDetents([contentHeight.map { .height($0) } ?? .medium])
            .presentationContentInteraction(.scrolls)
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                row("亮度") {
                    fields.brightness
                }

                row("字体") {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            fields.fontButton
                            Spacer()
                            fields.fontSize
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            fields.fontButton
                            fields.fontSize
                        }
                    }
                    .font(.footnote)
                }

                if let weight = settings.readerStyle.fontWeight, settings.readerStyle.font.weights.count > 1 {
                    row("字重") {
                        fields.weight(weight)
                    }
                }

                if fields.showsConversion {
                    row("繁体转简体") {
                        fields.conversion
                    }
                }

                row("行距") {
                    fields.spacingPicker("行距", selection: $settings.readerStyle.lineSpacing)
                }
                row("段距") {
                    fields.spacingPicker("段距", selection: $settings.readerStyle.paraSpacing)
                }
                row("外观") {
                    fields.appearance
                }
                row("颜色") {
                    ColorSwatches(selection: $settings.readerStyle.background)
                }
                row("材质") {
                    PaperPicker(paper: $settings.readerStyle.paper)
                }
                row("翻页") {
                    fields.pageTransition
                }
                row("时间和电量") {
                    Picker("时间和电量", selection: $settings.showsStatus) {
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
        .dropdownHost(background: ChromeStyle(background: settings.readerStyle.background, level: .card)) { (_: StyleDropdown) in
            FontDropdown(selection: $settings.readerStyle.font)
        }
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
}

struct TouchStyleFields: DynamicProperty {
    @Environment(ReaderSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @Bindable private var settings = Settings.shared

    var showsConversion: Bool { session.showsChineseConversion }

    var brightness: some View {
        HStack(spacing: 9) {
            Slider(value: $settings.brightness, in: 0.3...1) {
                Text("亮度")
            }
            .labelsHidden()
            Image(systemName: "sun.max")
                .accessibilityHidden(true)
        }
    }

    var pageTransition: some View {
        Picker("翻页", selection: $settings.pageTransition) {
            ForEach(PageTransition.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    var appearance: some View {
        Picker("外观", selection: $settings.appearance) {
            ForEach(Appearance.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    func weight(_ weight: Int) -> some View {
        HStack(spacing: 9) {
            FontWeightSlider(weights: settings.readerStyle.font.weights,
                             weight: Binding(get: { weight }, set: { settings.readerStyle.fontWeight = $0 }))
            Text(weightName(weight)).font(.footnote)
                .frame(minWidth: 32)
        }
    }

    var conversion: some View {
        Picker("繁体转简体", selection: Binding(
            get: { session.chineseConversion == .toSimplified },
            set: { session.setChineseConversion($0 ? .toSimplified : nil, context: modelContext) }
        )) {
            Text("关闭").tag(false)
            Text("开启").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    var fontButton: some View {
        DropdownButton(item: StyleDropdown.fonts, alignment: .leading, size: .compact) { open in
            HStack(spacing: 4) {
                Text(settings.readerStyle.font.name)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .frame(minHeight: ReaderLayout.supportsPageLayout ? 44 : 36)
            .contentShape(.rect)
        }
        .accessibilityLabel("字体，\(settings.readerStyle.font.name)")
    }

    var fontSize: some View {
        HStack {
            Text("\(settings.readerStyle.fontScale)%").monospacedDigit()
            Stepper("字号", value: $settings.readerStyle.fontScale, in: ReaderStyle.fontScaleRange,
                    step: ReaderStyle.fontScaleStep)
                .labelsHidden()
                .accessibilityValue("\(settings.readerStyle.fontScale)%")
        }
    }

    func spacingPicker(_ title: String, selection: Binding<Spacing>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Spacing.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func weightName(_ weight: Int) -> String {
        let weights = settings.readerStyle.font.weights
        let names = weights.count == 5 ? ["细", "较细", "适中", "较粗", "粗"] : ["细", "适中", "粗"]
        return weights.firstIndex(of: weight).map { names[$0] } ?? ""
    }
}
#endif
