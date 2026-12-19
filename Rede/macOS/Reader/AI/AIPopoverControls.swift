import SwiftUI

struct AIMenuTrigger<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    var chevron: String = "chevron.down"
    var font: Font = .system(size: 11.5, weight: .medium)
    var iconSize: CGFloat = 11
    var height: CGFloat = 24
    var horizontalPadding: CGFloat = 7
    var emphasized: Bool = false
    @ViewBuilder let content: () -> Content

    @State private var hovering = false

    private var foregroundColor: Color {
        if emphasized || hovering {
            return .primary
        }
        return .secondary
    }

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .medium))
                }
                Text(title)
                    .font(font)
                    .lineLimit(1)
                Image(systemName: chevron)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                hovering ? Color.primary.opacity(0.065) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct AIIconButton: View {
    let systemImage: String
    let help: String
    var disabled: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(disabled ? Color.primary.opacity(0.25) : (hovering ? .primary : .secondary))
                .frame(width: 28, height: 28)
                .background(
                    !disabled && hovering ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
