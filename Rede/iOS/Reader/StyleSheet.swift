import SwiftUI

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
