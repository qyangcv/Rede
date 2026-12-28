import SwiftUI

enum AISettingsTypography {
    static let item: Font = .subheadline
    static let itemMono: Font = .subheadline.monospaced()
    static let itemIcon: Font = .body
    static let meta: Font = .footnote
    static let metaMedium: Font = .footnote.weight(.medium)
    static let metaMono: Font = .caption.monospaced()
    static let badge: Font = .caption2.weight(.medium)
    static let badgeIcon: Font = .caption2
    static let modelRowMinHeight: CGFloat = 28
    static let modelRowVerticalPadding: CGFloat = 0
    static let iconButtonSize: CGFloat = 30
    static let inlineControlHeight: CGFloat = 34
}

extension View {
    @ViewBuilder
    func aiActionStyle(prominent: Bool = false) -> some View {
        if prominent {
            font(.footnote).buttonStyle(.borderedProminent)
        } else {
            font(.footnote).buttonStyle(.bordered)
        }
    }
}
