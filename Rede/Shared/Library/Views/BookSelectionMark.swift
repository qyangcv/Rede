import SwiftUI

struct BookSelectionMark: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected ? .white : .secondary, selected ? Color.accentColor : .clear)
            .background(.regularMaterial, in: Circle())
            .accessibilityHidden(true)
    }
}
