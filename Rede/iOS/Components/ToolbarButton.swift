import SwiftUI

struct ToolbarButton: ToolbarContent {
    let title: String
    var cancel = false
    var disabled = false
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: cancel ? .cancellationAction : .confirmationAction) {
            Button(role: cancel ? .cancel : nil, action: action) {
                Text(title)
                    .fontWeight(cancel ? .regular : .semibold)
                    .foregroundStyle(cancel ? Color.primary : Color.accentColor)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(disabled)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}
