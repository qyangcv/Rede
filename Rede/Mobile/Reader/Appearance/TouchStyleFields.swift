import SwiftData
import SwiftUI

enum StyleDropdown {
    case fonts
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
                .mobileIcon(.inlineMeta)
                .foregroundStyle(.secondary)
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
                    .mobileIcon(.dropdownChevron)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .frame(minHeight: ReaderLayout.supportsPageLayout ? 44 : 36)
            .contentShape(.rect)
            .hoverEffect(.highlight)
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
