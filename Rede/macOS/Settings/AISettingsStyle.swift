import SwiftUI

enum AISettingsTypography {
    static let item: Font = .system(size: 13)
    static let itemMono: Font = .system(size: 12.5, design: .monospaced)
    static let itemIcon: Font = MacIconRole.inlineMeta.font
    static let meta: Font = .system(size: 12)
    static let metaMedium: Font = .system(size: 11.5, weight: .medium)
    static let metaMono: Font = .system(size: 11, design: .monospaced)
    static let badge: Font = .system(size: 10.5, weight: .medium)
    static let badgeIcon: Font = MacIconRole.inlineBadge.font
    static let modelRowMinHeight: CGFloat = 28
    static let modelRowVerticalPadding: CGFloat = 4
    static let iconButtonSize: CGFloat = 24
    static let inlineControlHeight: CGFloat = 22
}

extension View {
    func aiActionStyle(prominent: Bool = false) -> some View {
        buttonStyle(AIActionButtonStyle(prominent: prominent))
    }
}

private struct AIActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let foreground: Color = configuration.role == .destructive ? .red : (prominent ? .white : .primary)
        configuration.label
            .font(AISettingsTypography.meta)
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .frame(height: AISettingsTypography.inlineControlHeight)
            .background(
                prominent ? Color.accentColor : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(.rect)
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
    }
}
