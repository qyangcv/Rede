#if DEBUG
import AppKit
import SwiftUI

@Observable
final class PaletteTuner {
    static let shared = PaletteTuner()

    var background = ""
    var text = ""

    var hasOverrides: Bool {
        !background.isEmpty || !text.isEmpty
    }

    func reset() {
        background = ""
        text = ""
    }

    func effectiveBackgroundHex(for scheme: ColorScheme) -> String {
        Self.isHex(background) ? background : Settings.shared.readerStyle.background.color(for: scheme)
    }

    func effectiveTextHex(for scheme: ColorScheme) -> String {
        Self.isHex(text) ? text : Settings.shared.readerStyle.textColor(for: scheme)
    }

    func apply(to vars: inout [String: String], scheme: ColorScheme) {
        if Self.isHex(background) { vars["--reader-bg"] = background }
        if Self.isHex(text) { vars[scheme == .dark ? "--USER__textColor" : "--RS__textColor"] = text }
    }

    static func isHex(_ value: String) -> Bool {
        value.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil
    }

    static func color(from hex: String) -> Color {
        guard isHex(hex), let value = UInt32(hex.dropFirst(), radix: 16) else { return .clear }
        return Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }

    static func hex(from color: Color) -> String? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let r = Int((min(max(rgb.redComponent, 0), 1) * 255).rounded())
        let g = Int((min(max(rgb.greenComponent, 0), 1) * 255).rounded())
        let b = Int((min(max(rgb.blueComponent, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

@MainActor
final class PaletteTunerPresenter {
    static let shared = PaletteTunerPresenter()

    private var panel: NSPanel?
    private var hasPositioned = false

    func toggle() {
        if panel?.isVisible == true {
            panel?.orderOut(nil)
        } else {
            show()
        }
    }

    private func show() {
        let panel = ensurePanel()
        if !hasPositioned {
            position(panel)
            hasPositioned = true
        }
        panel.orderFront(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "调色"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let controller = NSHostingController(rootView: PaletteTunerPanel())
        controller.sizingOptions = .preferredContentSize
        panel.contentViewController = controller
        panel.setContentSize(controller.sizeThatFits(in: .zero))

        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let size = panel.frame.size
        guard let anchorWindow = NSApp.keyWindow ?? NSApp.mainWindow else {
            panel.center()
            return
        }
        let windowFrame = anchorWindow.frame
        let visible = (anchorWindow.screen ?? NSScreen.main)?.visibleFrame ?? windowFrame
        let x = min(max(windowFrame.maxX - size.width - 16, visible.minX + 8), visible.maxX - size.width - 8)
        let y = min(max(windowFrame.maxY - size.height - 56, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct PaletteTunerPanel: View {
    @Bindable private var tuner = PaletteTuner.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                colorRow(
                    title: "背景",
                    text: $tuner.background,
                    defaultHex: Settings.shared.readerStyle.background.color(for: colorScheme),
                    effectiveHex: tuner.effectiveBackgroundHex(for: colorScheme)
                )
                colorRow(
                    title: "文字",
                    text: $tuner.text,
                    defaultHex: Settings.shared.readerStyle.textColor(for: colorScheme),
                    effectiveHex: tuner.effectiveTextHex(for: colorScheme)
                )
            }

            Button("重置") {
                tuner.reset()
            }
            .controlSize(.small)
            .disabled(!tuner.hasOverrides)
        }
        .padding(14)
        .frame(width: 248)
    }

    private func colorRow(
        title: String,
        text: Binding<String>,
        defaultHex: String,
        effectiveHex: String
    ) -> some View {
        let pickerBinding = Binding<Color>(
            get: { PaletteTuner.color(from: effectiveHex) },
            set: { newColor in
                if let hex = PaletteTuner.hex(from: newColor) {
                    text.wrappedValue = hex
                }
            }
        )
        return GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            TextField("", text: text, prompt: Text(defaultHex))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5).monospaced())
            ColorPicker("", selection: pickerBinding, supportsOpacity: false)
                .labelsHidden()
                .fixedSize()
        }
    }
}

struct PaletteTunerButton: View {
    var body: some View {
        Button("调色", systemImage: "paintpalette") {
            PaletteTunerPresenter.shared.toggle()
        }
        .help("调色")
    }
}
#endif
