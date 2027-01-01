import AppKit
import SwiftUI

enum MacIconRole {
    case navigation
    case panelAction
    case compactAction
    case microControl
    case disclosure
    case inlineMeta
    case inlineBadge
    case emptyHero

    var pointSize: CGFloat {
        switch self {
        case .navigation: NSFont.systemFontSize
        case .panelAction: 14
        case .compactAction: 12
        case .microControl: 10
        case .disclosure: 10
        case .inlineMeta: 12
        case .inlineBadge: 10
        case .emptyHero: 36
        }
    }

    var weight: Font.Weight {
        switch self {
        case .navigation: .medium
        case .panelAction: .medium
        case .compactAction: .medium
        case .microControl: .semibold
        case .disclosure: .semibold
        case .inlineMeta: .regular
        case .inlineBadge: .medium
        case .emptyHero: .light
        }
    }

    var nsWeight: NSFont.Weight {
        switch self {
        case .navigation: .medium
        case .panelAction: .medium
        case .compactAction: .medium
        case .microControl: .semibold
        case .disclosure: .semibold
        case .inlineMeta: .regular
        case .inlineBadge: .medium
        case .emptyHero: .light
        }
    }

    var scale: Image.Scale {
        switch self {
        case .navigation: .large
        case .microControl, .disclosure: .small
        case .panelAction, .compactAction, .inlineMeta, .inlineBadge, .emptyHero: .medium
        }
    }

    var nsScale: NSImage.SymbolScale {
        switch self {
        case .navigation: .large
        case .microControl, .disclosure: .small
        case .panelAction, .compactAction, .inlineMeta, .inlineBadge, .emptyHero: .medium
        }
    }

    var isHierarchical: Bool {
        self == .emptyHero
    }

    var hitSize: CGFloat {
        switch self {
        case .panelAction: 28
        case .compactAction: 24
        case .disclosure: 20
        case .microControl: 18
        case .navigation, .inlineMeta, .inlineBadge, .emptyHero: 0
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .panelAction: 7
        case .compactAction: 6
        case .microControl, .disclosure: 4
        case .navigation, .inlineMeta, .inlineBadge, .emptyHero: 0
        }
    }

    var font: Font {
        .system(size: pointSize, weight: weight)
    }

    func font(weight override: Font.Weight?) -> Font {
        .system(size: pointSize, weight: override ?? weight)
    }

    var nsSymbolConfiguration: NSImage.SymbolConfiguration {
        NSImage.SymbolConfiguration(pointSize: pointSize, weight: nsWeight, scale: nsScale)
    }

    func nsImage(systemName: String, accessibilityDescription: String? = nil) -> NSImage? {
        NSImage(systemSymbolName: systemName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(nsSymbolConfiguration)
    }
}

extension View {
    @ViewBuilder
    func macIcon(_ role: MacIconRole, weight: Font.Weight? = nil) -> some View {
        let base = self
            .font(role.font(weight: weight))
            .imageScale(role.scale)
        if role.isHierarchical {
            base.symbolRenderingMode(.hierarchical)
        } else {
            base.symbolRenderingMode(.monochrome)
        }
    }
}

struct MacIconButton: View {
    let systemImage: String
    let role: MacIconRole
    let help: String
    var accessibilityLabel: String? = nil
    var disabled: Bool = false
    var isActive: Bool = false
    var size: CGFloat? = nil
    let action: () -> Void

    @State private var hovering = false

    private var frameSize: CGFloat {
        size ?? role.hitSize
    }

    private var foregroundColor: Color {
        if disabled {
            return Color.primary.opacity(0.25)
        }
        if isActive {
            return Color.accentColor
        }
        return hovering ? .primary : .secondary
    }

    private var backgroundColor: Color {
        if disabled {
            return .clear
        }
        if isActive {
            return Color.accentColor.opacity(hovering ? 0.2 : 0.14)
        }
        return hovering ? Color.primary.opacity(0.075) : .clear
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .macIcon(role)
                .foregroundStyle(foregroundColor)
                .frame(width: frameSize, height: frameSize)
                .background(
                    backgroundColor,
                    in: RoundedRectangle(cornerRadius: role.cornerRadius, style: .continuous)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(accessibilityLabel ?? help)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: isActive)
    }
}

struct MacIconMenuLabel: View {
    let systemImage: String
    let role: MacIconRole
    let hovering: Bool
    var disabled: Bool = false
    var emphasized: Bool = false
    var size: CGFloat? = nil

    private var frameSize: CGFloat {
        size ?? role.hitSize
    }

    var body: some View {
        Image(systemName: systemImage)
            .macIcon(role)
            .foregroundStyle(disabled ? Color.primary.opacity(0.25) : (hovering || emphasized ? .primary : .secondary))
            .frame(width: frameSize, height: frameSize)
            .background(
                !disabled && hovering ? Color.primary.opacity(0.075) : .clear,
                in: RoundedRectangle(cornerRadius: role.cornerRadius, style: .continuous)
            )
            .contentShape(.rect)
    }
}
