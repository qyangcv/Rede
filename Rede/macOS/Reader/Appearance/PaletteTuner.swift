#if DEBUG
import SwiftUI

@Observable
final class PaletteTuner {
    static let shared = PaletteTuner()

    var background = ""
    var text = ""

    func apply(to vars: inout [String: String], scheme: ColorScheme) {
        if Self.isHex(background) { vars["--reader-bg"] = background }
        if Self.isHex(text) { vars[scheme == .dark ? "--USER__textColor" : "--RS__textColor"] = text }
    }

    private static func isHex(_ value: String) -> Bool {
        value.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil
    }
}

struct PaletteTunerPanel: View {
    @Bindable private var tuner = PaletteTuner.shared
    @Environment(\.colorScheme) private var colorScheme
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("调色")
                    .font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("背景")
                        .foregroundStyle(.secondary)
                    TextField("", text: $tuner.background,
                              prompt: Text(Settings.shared.readerStyle.background.color(for: colorScheme)))
                        .textFieldStyle(.roundedBorder)
                        .focusEffectDisabled()
                }
                GridRow {
                    Text("文字")
                        .foregroundStyle(.secondary)
                    TextField("", text: $tuner.text,
                              prompt: Text(Settings.shared.readerStyle.textColor(for: colorScheme)))
                        .textFieldStyle(.roundedBorder)
                        .focusEffectDisabled()
                }
            }
            .monospaced()
        }
        .padding(14)
        .frame(width: 240)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.10), lineWidth: 1)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 14, y: 5)
    }
}

struct PaletteTunerButton: View {
    @Binding var isPresented: Bool

    var body: some View {
        Button("调色", systemImage: "paintpalette") {
            isPresented.toggle()
        }
        .help("调色")
    }
}
#endif
