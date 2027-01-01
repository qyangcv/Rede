import SwiftUI

struct AIMenuTrigger<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    var chevron: String = "chevron.down"
    var font: Font = .system(size: 11.5, weight: .medium)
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
                        .macIcon(.inlineBadge)
                }
                Text(title)
                    .font(font)
                    .lineLimit(1)
                Image(systemName: chevron)
                    .macIcon(.microControl)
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
