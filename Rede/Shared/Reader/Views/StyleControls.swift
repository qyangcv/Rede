import SwiftUI

struct FontWeightSlider: View {
    let weights: [Int]
    @Binding var weight: Int

    private var index: Binding<Double> {
        Binding(
            get: { Double(weights.firstIndex(of: weight) ?? 0) },
            set: { weight = weights[Int($0.rounded())] }
        )
    }

    var body: some View {
        Slider(value: index, in: 0...Double(weights.count - 1), step: 1) {
            Text("字重")
        } tick: { SliderTick($0) }
        .labelsHidden()
    }
}

struct PaperPicker: View {
    @Binding var paper: Bool

    var body: some View {
        Picker("材质", selection: $paper) {
            Text("纯色").tag(false)
            Text("纸张").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

struct ColorSwatches: View {
    @Binding var selection: BackgroundColor

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            ForEach(BackgroundColor.allCases) { item in
                BackgroundSwatch(color: item.swatch(for: colorScheme), name: item.name,
                                 isSelected: item == selection) {
                    selection = item
                }
            }
        }
    }
}

private struct BackgroundSwatch: View {
    let color: Color
    let name: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                .frame(width: 24, height: 24)
                .padding(3)
                .overlay(Circle().strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
                #if os(iOS)
                .padding(5)
                #endif
                .contentShape(Circle())
                #if os(iOS)
                .hoverEffect(.highlight)
                #endif
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(name)
        #endif
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct HighlightColorDots: View {
    let selection: HighlightColor?
    var size: CGFloat = 14
    var spacing: CGFloat = 8
    var targetSize: CGFloat? = nil
    var targetWidth: CGFloat? = nil
    var targetHeight: CGFloat? = nil
    let onSelect: (HighlightColor) -> Void

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(HighlightColor.allCases) { color in
                let selected = color == selection
                Button {
                    onSelect(color)
                } label: {
                    Circle()
                        .fill(color.swatch)
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: size * 0.52, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: size, height: size)
                        .frame(width: targetWidth ?? targetSize, height: targetHeight ?? targetSize)
                        .contentShape(.rect)
                        #if os(iOS)
                        .hoverEffect(.highlight)
                        #endif
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .help(color.name)
                #endif
                .accessibilityLabel(color.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

struct HighlightColorFilterBar: View {
    @Binding var selection: HighlightColor?

    var body: some View {
        #if os(iOS)
        let barSpacing: CGFloat = 12
        let dotSize: CGFloat = 18
        let targetSize: CGFloat? = 38
        let dotSpacing: CGFloat = 0
        let labelFont: Font = .subheadline
        let labelHorizontal: CGFloat = 10
        let labelVertical: CGFloat = 4
        #else
        let barSpacing: CGFloat = 8
        let dotSize: CGFloat = 13
        let dotSpacing: CGFloat = 6
        let targetSize: CGFloat? = nil
        let labelFont: Font = .caption
        let labelHorizontal: CGFloat = 8
        let labelVertical: CGFloat = 3
        #endif

        HStack(spacing: barSpacing) {
            Button {
                selection = nil
            } label: {
                Text("全部")
                    .font(labelFont.weight(.medium))
                    .foregroundStyle(selection == nil ? .primary : .secondary)
                    .padding(.horizontal, labelHorizontal)
                    .padding(.vertical, labelVertical)
                    .background(selection == nil ? Color.primary.opacity(0.1) : .clear, in: Capsule())
                    #if os(iOS)
                    .frame(minHeight: 38)
                    .contentShape(.rect)
                    .hoverEffect(.highlight)
                    #endif
            }
            .buttonStyle(.plain)

            HighlightColorDots(selection: selection, size: dotSize, spacing: dotSpacing, targetSize: targetSize) { color in
                selection = selection == color ? nil : color
            }
        }
    }
}

struct HighlightColorMenu: View {
    let selection: HighlightColor
    let onSelect: (HighlightColor) -> Void

    var body: some View {
        Menu("更改颜色", systemImage: "paintpalette") {
            ForEach(HighlightColor.allCases) { color in
                Button {
                    onSelect(color)
                } label: {
                    Label(color.name, systemImage: color == selection ? "checkmark" : "circle.fill")
                }
            }
        }
    }
}
