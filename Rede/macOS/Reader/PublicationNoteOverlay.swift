import SwiftUI

struct PublicationNoteOverlay: View {
    @Environment(\.colorScheme) private var scheme
    let note: PublicationNote

    var body: some View {
        GeometryReader { geometry in
            let anchor = note.rect.cgRect
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.accentColor.opacity(0.22))
                .frame(width: anchor.width + 4, height: anchor.height + 2)
                .position(x: anchor.midX, y: anchor.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            NoteLayout(anchor: anchor, fontSize: note.displayFontSize) {
                ScrollView {
                    PublicationNoteText(note: note)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .background(
                    Settings.shared.readerStyle.background.swatch(for: scheme)
                        .mix(with: TextColor.swatch(for: scheme), by: 0.07)
                )
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
            }
        }
    }
}

private struct NoteLayout: Layout {
    let anchor: CGRect
    let fontSize: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = subviews[0]
        let area = bounds.insetBy(dx: 16, dy: 16)
        let width = min(card.sizeThatFits(.unspecified).width, fontSize * 30 + 32, area.width)
        let above = max(0, anchor.minY - area.minY - 10)
        let below = max(0, area.maxY - anchor.maxY - 10)
        let content = card.sizeThatFits(.init(width: width, height: nil))
        let height = min(content.height, max(above, below), bounds.height / 2)
        let x = min(max(area.minX, anchor.midX - width / 2), area.maxX - width)
        let y = below >= height || below >= above ? anchor.maxY + 10 : anchor.minY - 10 - height
        card.place(at: CGPoint(x: x, y: min(max(area.minY, y), area.maxY - height)),
                   proposal: .init(width: width, height: height))
    }
}
