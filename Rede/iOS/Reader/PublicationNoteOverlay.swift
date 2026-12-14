import SwiftUI

struct PublicationNoteOverlay: View {
    @Environment(ReaderSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    let note: PublicationNote
    let insets: UIEdgeInsets

    var body: some View {
        let anchor = note.rect.cgRect
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { session.publicationNote = nil }
                .accessibilityHidden(true)
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.accentColor.opacity(0.22))
                .frame(width: anchor.width + 4, height: anchor.height + 2)
                .position(x: anchor.midX, y: anchor.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            PublicationNoteLayout(anchor: anchor, insets: insets) {
                ScrollView {
                    PublicationNoteText(note: note)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                }
                .scrollBounceBehavior(.basedOnSize)
                .background(
                    Settings.shared.readerStyle.background.swatch(for: scheme)
                        .mix(with: TextColor.swatch(for: scheme), by: 0.07)
                )
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
                .accessibilityAction(.escape) { session.publicationNote = nil }
            }
        }
        .accessibilityAddTraits(.isModal)
    }
}

private struct PublicationNoteLayout: Layout {
    let anchor: CGRect
    let insets: UIEdgeInsets

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = subviews[0]
        let safe = bounds.inset(by: insets)
        let area = safe.insetBy(dx: 16, dy: 8)
        let width = min(card.sizeThatFits(.unspecified).width, area.width)
        let content = card.sizeThatFits(.init(width: width, height: nil))
        let target = anchor.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let gap: CGFloat = 10
        let below = area.maxY - target.maxY - gap
        let above = target.minY - area.minY - gap
        let height = min(content.height, safe.height / 2, max(below, above))
        let x = min(max(target.midX, area.minX + width / 2), area.maxX - width / 2)
        let y = below >= height ? target.maxY + gap : target.minY - gap - height
        card.place(at: CGPoint(x: x, y: y), anchor: .top, proposal: .init(width: width, height: height))
    }
}
