import SwiftUI

struct AIPopoverTrigger: View {
    let title: String
    var systemImage: String? = nil
    let isPresented: Bool
    let openDirection: Edge
    var font: Font = .system(size: 11.5, weight: .medium)
    var iconSize: CGFloat = 11
    var height: CGFloat = 24
    var horizontalPadding: CGFloat = 7
    var emphasized: Bool = false
    let action: () -> Void

    @State private var hovering = false

    private var chevronName: String {
        openDirection == .top ? "chevron.up" : "chevron.down"
    }

    private var foregroundColor: Color {
        if emphasized || isPresented || hovering {
            return .primary
        }
        return .secondary
    }

    private var backgroundOpacity: Double {
        if isPresented { return 0.10 }
        if hovering { return 0.065 }
        return 0
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .medium))
                }
                Text(title)
                    .font(font)
                    .lineLimit(1)
                Image(systemName: chevronName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isPresented ? 180 : 0))
                    .animation(.spring(response: 0.24, dampingFraction: 0.82), value: isPresented)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(Color.primary.opacity(backgroundOpacity), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct AIPopoverOptionRow: View {
    let title: String
    var subtitle: String? = nil
    var showReasoningIcon: Bool = false
    let selected: Bool
    let onSelect: () -> Void
    var onDelete: (() -> Void)? = nil

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onSelect) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 14)
                        .opacity(selected ? 1 : 0)

                    Text(title)
                        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    if showReasoningIcon {
                        Image(systemName: "brain")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .help("删除对话")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            Color.primary.opacity(hovering ? 0.08 : (selected ? 0.04 : 0)),
            in: RoundedRectangle(cornerRadius: 6)
        )
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.1), value: hovering)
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
