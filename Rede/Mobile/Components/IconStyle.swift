import SwiftUI

enum MobileIconRole {
    case toolbarAction
    case panelAction
    case compactAction
    case menuIcon
    case disclosure
    case dropdownChevron
    case inlineMeta
    case inlineBadge
    case emptyHero

    var weight: Font.Weight {
        switch self {
        case .toolbarAction, .panelAction, .compactAction, .inlineBadge: .medium
        case .menuIcon, .inlineMeta: .regular
        case .disclosure, .dropdownChevron: .semibold
        case .emptyHero: .light
        }
    }

    var scale: Image.Scale {
        switch self {
        case .disclosure, .dropdownChevron: .small
        case .toolbarAction, .panelAction, .compactAction, .menuIcon, .inlineMeta, .inlineBadge, .emptyHero: .medium
        }
    }

    var isHierarchical: Bool {
        self == .emptyHero
    }

    var hitSize: CGFloat {
        switch self {
        case .toolbarAction, .panelAction, .disclosure: 44
        case .compactAction: 36
        case .menuIcon, .dropdownChevron, .inlineMeta, .inlineBadge, .emptyHero: 0
        }
    }

    func font(weight override: Font.Weight? = nil, size: CGFloat? = nil) -> Font {
        let resolvedWeight = override ?? weight
        if let size {
            return .system(size: size, weight: resolvedWeight)
        }
        switch self {
        case .toolbarAction: return .title3.weight(resolvedWeight)
        case .panelAction, .menuIcon: return .subheadline.weight(resolvedWeight)
        case .compactAction, .inlineMeta: return .footnote.weight(resolvedWeight)
        case .disclosure: return .caption.weight(resolvedWeight)
        case .dropdownChevron, .inlineBadge: return .caption2.weight(resolvedWeight)
        case .emptyHero: return .system(size: 36, weight: resolvedWeight)
        }
    }
}

extension View {
    @ViewBuilder
    func mobileIcon(_ role: MobileIconRole, weight: Font.Weight? = nil, size: CGFloat? = nil) -> some View {
        let base = self
            .font(role.font(weight: weight, size: size))
            .imageScale(role.scale)
        if role.isHierarchical {
            base.symbolRenderingMode(.hierarchical)
        } else {
            base.symbolRenderingMode(.monochrome)
        }
    }
}
