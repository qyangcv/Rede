import SwiftUI

enum Spacing: String, CaseIterable, Identifiable, Codable {
    case compact, snug, standard, relaxed, loose

    var id: Self { self }

    var name: String {
        switch self {
        case .compact: "小"
        case .snug: "较小"
        case .standard: "中"
        case .relaxed: "较大"
        case .loose: "大"
        }
    }

    private var metrics: (lineHeight: Double, paraSpacing: Double) {
        switch self {
        case .compact: (1.4, 0.2)
        case .snug: (1.5, 0.5)
        case .standard: (1.65, 0.8)
        case .relaxed: (1.8, 1.2)
        case .loose: (2.0, 1.6)
        }
    }

    var lineHeight: Double { metrics.lineHeight }
    var paraSpacing: Double { metrics.paraSpacing }
}

nonisolated private struct PaperPalette {
    let surface: UInt32
    let ink: UInt32
    let transmission: Double

    var inkHex: String { String(format: "#%06X", ink) }

    var cssInk: String {
        guard transmission > 0 else { return inkHex }
        let opacity = 1 - transmission
        func channel(_ shift: Int) -> Int {
            let target = Double((ink >> shift) & 255)
            let substrate = Double((surface >> shift) & 255)
            return Int(((target - substrate * transmission) / opacity).rounded())
        }
        return "rgba(\(channel(16)), \(channel(8)), \(channel(0)), \(opacity))"
    }
}

nonisolated enum BackgroundColor: String, CaseIterable, Identifiable, Codable {
    case neutral, warm, sage, gray

    var id: Self { self }

    var name: String {
        switch self {
        case .neutral: "霜"
        case .warm: "笺"
        case .sage: "青"
        case .gray: "砚"
        }
    }

    fileprivate func palette(for scheme: ColorScheme) -> PaperPalette {
        switch (self, scheme) {
        case (.neutral, .dark): PaperPalette(surface: 0x1A1A1A, ink: 0xD1D1D3, transmission: 0)
        case (.neutral, _): PaperPalette(surface: 0xF8F8F8, ink: 0x303033, transmission: 0.10)
        case (.warm, .dark): PaperPalette(surface: 0x1B1916, ink: 0xD8D1C5, transmission: 0)
        case (.warm, _): PaperPalette(surface: 0xF5F0E6, ink: 0x332F29, transmission: 0.16)
        case (.sage, .dark): PaperPalette(surface: 0x161B18, ink: 0xCBD4CD, transmission: 0)
        case (.sage, _): PaperPalette(surface: 0xDFE5D9, ink: 0x2D312E, transmission: 0.13)
        case (.gray, .dark): PaperPalette(surface: 0x121212, ink: 0xCCCCCC, transmission: 0)
        case (.gray, _): PaperPalette(surface: 0xDEDEDE, ink: 0x2C2D2E, transmission: 0.14)
        }
    }

    func color(for scheme: ColorScheme) -> String {
        String(format: "#%06X", palette(for: scheme).surface)
    }

    func swatch(for scheme: ColorScheme) -> Color {
        Color(rgb: palette(for: scheme).surface)
    }

    @MainActor func floatingCardSwatch(for scheme: ColorScheme) -> Color {
        let base = swatch(for: scheme)
        return scheme == .dark
            ? base.mix(with: TextColor.swatch(for: scheme), by: 0.08)
            : base.mix(with: .white, by: 0.45)
    }

    @MainActor func embeddedCardSwatch(for scheme: ColorScheme) -> Color {
        let base = swatch(for: scheme)
        return scheme == .dark
            ? base.mix(with: TextColor.swatch(for: scheme), by: 0.06)
            : base.mix(with: .white, by: 0.35)
    }
}

private struct ReaderFloatingCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(Settings.shared.readerStyle.background.floatingCardSwatch(for: scheme))
            .clipShape(.rect(cornerRadius: cornerRadius))
            .overlay {
                if scheme == .dark {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
                }
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.08), radius: 1.5, y: 0.5)
            .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.14), radius: 16, y: 6)
    }
}

extension View {
    func readerFloatingCard(cornerRadius: CGFloat = 10) -> some View {
        modifier(ReaderFloatingCardModifier(cornerRadius: cornerRadius))
    }
}

enum TextColor {
    static func color(for scheme: ColorScheme) -> String {
        scheme == .dark ? "#D1D1D1" : "#303030"
    }

    static func swatch(for scheme: ColorScheme) -> Color {
        Color(hex: color(for: scheme))
    }
}

enum LinkColor {
    static let dark = "#7EC4E6"
}

enum HighlightColor: String, CaseIterable, Identifiable, Codable {
    case yellow, green, blue, pink, purple

    var id: Self { self }

    var name: String {
        switch self {
        case .yellow: "鹅黄"
        case .green: "竹绿"
        case .blue: "霁蓝"
        case .pink: "绯粉"
        case .purple: "丁香紫"
        }
    }

    func color(for scheme: ColorScheme) -> String {
        switch (self, scheme) {
        case (.yellow, .dark): "rgba(255, 200, 60, 0.28)"
        case (.yellow, _): "rgba(255, 204, 0, 0.48)"
        case (.green, .dark): "rgba(74, 198, 128, 0.26)"
        case (.green, _): "rgba(76, 195, 120, 0.38)"
        case (.blue, .dark): "rgba(88, 166, 255, 0.28)"
        case (.blue, _): "rgba(82, 168, 245, 0.36)"
        case (.pink, .dark): "rgba(245, 118, 152, 0.28)"
        case (.pink, _): "rgba(242, 112, 146, 0.34)"
        case (.purple, .dark): "rgba(182, 138, 252, 0.28)"
        case (.purple, _): "rgba(174, 126, 242, 0.34)"
        }
    }

    func note(for scheme: ColorScheme) -> String {
        switch (self, scheme) {
        case (.yellow, .dark): "#E0A030"
        case (.yellow, _): "#D08000"
        case (.green, .dark): "#62C48A"
        case (.green, _): "#2B8A52"
        case (.blue, .dark): "#6AAFE6"
        case (.blue, _): "#2B74B8"
        case (.pink, .dark): "#E87A9A"
        case (.pink, _): "#C44B6C"
        case (.purple, .dark): "#BA94F5"
        case (.purple, _): "#7B4EC2"
        }
    }

    var swatch: Color {
        switch self {
        case .yellow: Color(hex: "#F5C838")
        case .green: Color(hex: "#4CC378")
        case .blue: Color(hex: "#52A8F5")
        case .pink: Color(hex: "#F27092")
        case .purple: Color(hex: "#AE7EF2")
        }
    }

    var accent: Color {
        switch self {
        case .yellow: Color(hex: "#E0A030")
        case .green: Color(hex: "#3DA869")
        case .blue: Color(hex: "#4595E0")
        case .pink: Color(hex: "#DF6285")
        case .purple: Color(hex: "#9B6CE0")
        }
    }
}

private extension Color {
    nonisolated init(hex: String) {
        self.init(rgb: UInt32(hex.dropFirst(), radix: 16) ?? 0)
    }

    nonisolated init(rgb value: UInt32) {
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

struct ReaderStyle: Equatable {
    var fontScale: Int
    var font: ReaderFont
    var fontWeights: [ReaderFont: Int]
    var lineSpacing: Spacing
    var paraSpacing: Spacing
    var background: BackgroundColor
    var paper = true

    static let fontScaleRange = 80...300
    static let fontScaleStep = 5
    static let `default` = ReaderStyle(fontScale: 125, font: .original, fontWeights: [:],
                                      lineSpacing: .standard, paraSpacing: .standard,
                                      background: .neutral)

    var fontWeight: Int? {
        get { font.defaultWeight.map { fontWeights[font] ?? $0 } }
        set { fontWeights[font] = newValue }
    }

    func textColor(for scheme: ColorScheme) -> String {
        paper ? background.palette(for: scheme).inkHex : TextColor.color(for: scheme)
    }

    enum PageLabel {
        case header, footer
    }

    func pageLabel(_ label: PageLabel, for scheme: ColorScheme) -> AnyShapeStyle {
        guard paper else { return AnyShapeStyle(.secondary) }
        let ink = Color(rgb: background.palette(for: scheme).ink)
        return AnyShapeStyle(ink.opacity(label == .header ? 0.60 : 0.55))
    }

    func cssVariables(for scheme: ColorScheme) -> [String: String] {
        let text = paper ? background.palette(for: scheme).cssInk : TextColor.color(for: scheme)
        let forced = scheme == .dark
        var vars: [String: String] = [
            "--USER__fontSize": "\(fontScale)%",
            "--USER__fontFamily": font.family ?? "",
            "--USER__fontWeight": fontWeight.map(String.init) ?? "",
            "--USER__lineHeight": "\(lineSpacing.lineHeight)",
            "--USER__paraSpacing": "\(paraSpacing.paraSpacing)rem",
            "--RS__textColor": forced ? "" : text,
            "--USER__textColor": forced ? text : "",
            "--USER__linkColor": forced ? LinkColor.dark : "",
            "--USER__visitedColor": forced ? LinkColor.dark : "",
            "--reader-paper": paper ? (forced ? "dark" : "light") : "off",
            "--reader-bg": background.color(for: scheme),
            "--reader-highlight-blend": forced ? "screen" : "multiply",
            "--reader-search-fill": forced ? "rgba(255, 212, 87, 0.42)" : "rgba(255, 212, 87, 0.72)",
            "--reader-search-stroke": forced ? "#FFD457" : "#D99B00",
        ]
        #if os(macOS)
        vars["--reader-selection-fill"] = forced ? "rgba(88, 166, 255, 0.34)" : "rgba(0, 122, 255, 0.24)"
        #endif
        for color in HighlightColor.allCases {
            vars["--reader-highlight-\(color.rawValue)"] = color.color(for: scheme)
            vars["--reader-note-\(color.rawValue)"] = color.note(for: scheme)
        }
        return vars
    }
}

extension ReaderStyle: Codable {
    private enum CodingKeys: String, CodingKey {
        case fontScale, font, fontWeights, lineSpacing, paraSpacing, background, paper
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ReaderStyle.default
        fontScale = try container.decodeIfPresent(Int.self, forKey: .fontScale) ?? fallback.fontScale
        font = try container.decodeIfPresent(ReaderFont.self, forKey: .font) ?? fallback.font
        fontWeights = try container.decodeIfPresent([ReaderFont: Int].self, forKey: .fontWeights) ?? fallback.fontWeights
        lineSpacing = try container.decodeIfPresent(Spacing.self, forKey: .lineSpacing) ?? fallback.lineSpacing
        paraSpacing = try container.decodeIfPresent(Spacing.self, forKey: .paraSpacing) ?? fallback.paraSpacing
        background = try container.decodeIfPresent(BackgroundColor.self, forKey: .background) ?? fallback.background
        paper = try container.decodeIfPresent(Bool.self, forKey: .paper) ?? fallback.paper
    }
}

enum CompanionFontSize: String, CaseIterable, Identifiable, Codable {
    case follow, small, medium, large

    var id: Self { self }

    var name: String {
        switch self {
        case .follow: "跟随阅读"
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    func resolvedSize(fontScale: Int) -> CGFloat {
        #if os(macOS)
        switch self {
        case .follow:
            min(max((15 * CGFloat(fontScale) / 125).rounded(), 13), 19)
        case .small:
            14
        case .medium:
            16
        case .large:
            18
        }
        #else
        switch self {
        case .follow:
            min(max((17 * CGFloat(fontScale) / 125).rounded(), 15), 20)
        case .small:
            16
        case .medium:
            18
        case .large:
            20
        }
        #endif
    }
}
