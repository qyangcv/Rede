import AppKit
import SwiftUI

nonisolated struct EditorThemePayload: Equatable, Sendable {
    let appearance: String
    let accentHex: String
    let fontSize: Double
    let fontFamily: String

    var jsObject: [String: Any] {
        [
            "appearance": appearance,
            "accentHex": accentHex,
            "fontSize": fontSize,
            "fontFamily": fontFamily,
        ]
    }
}

enum EditorTheme {
    static let fontSizeKey = "Rede.EditorFontSize"
    static let defaultFontSize: Double = 13
    static let minFontSize: Double = 10
    static let maxFontSize: Double = 24
    static let defaultFontFamily = "\"SF Mono\", ui-monospace, Menlo, Monaco, Consolas, monospace"

    static var storedFontSize: Double {
        let value = UserDefaults.standard.double(forKey: fontSizeKey)
        return value > 0 ? min(max(value, minFontSize), maxFontSize) : defaultFontSize
    }

    static func saveFontSize(_ size: Double) {
        let clamped = min(max(size, minFontSize), maxFontSize)
        UserDefaults.standard.set(clamped, forKey: fontSizeKey)
    }

    static func current(for appearance: NSAppearance? = nil, fontSize: Double = storedFontSize) -> EditorThemePayload {
        let effective = appearance ?? NSApp.effectiveAppearance
        let isDark = effective.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var hex = "#0A84FF"
        effective.performAsCurrentDrawingAppearance {
            hex = hexString(from: NSColor.controlAccentColor)
        }
        return EditorThemePayload(
            appearance: isDark ? "dark" : "light",
            accentHex: hex,
            fontSize: min(max(fontSize, minFontSize), maxFontSize),
            fontFamily: defaultFontFamily
        )
    }

    static func current(colorScheme: ColorScheme, fontSize: Double = storedFontSize) -> EditorThemePayload {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        return current(for: appearance, fontSize: fontSize)
    }

    private static func hexString(from color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else {
            return "#0A84FF"
        }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))
    }
}
