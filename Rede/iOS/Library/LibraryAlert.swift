import SwiftUI

struct LibraryAlert: View {
    let title: String
    let message: String
    var onDelete: (() -> Void)?
    let dismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.2)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(spacing: 18) {
                ViewThatFits(in: .vertical) {
                    text
                    ScrollView { text }
                }

                HStack(spacing: 8) {
                    if let onDelete {
                        action("取消", role: .cancel, perform: dismiss)
                            .keyboardShortcut(.cancelAction)
                        action("删除", role: .destructive) {
                            dismiss()
                            onDelete()
                        }
                    } else {
                        action("好", perform: dismiss)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: typeSize.isAccessibilitySize ? 440 : 320)
            .floatingSurface(Color(uiColor: .secondarySystemGroupedBackground), radius: 28)
            .padding(20)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, dismiss)
            .onAppear { focused = true }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($focused)
            Text(message)
                .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }

    private func action(_ label: String, role: ButtonRole? = nil, perform: @escaping () -> Void) -> some View {
        Button(role: role, action: perform) {
            Text(label)
                .font(.body.weight(.medium))
                .foregroundStyle(role == .destructive ? Color.red : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
