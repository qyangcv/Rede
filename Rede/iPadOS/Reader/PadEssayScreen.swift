import SwiftUI

struct PadEssayScreen: View {
    let bookID: String
    let session: EssaySession
    let onClose: () -> Void

    private var settings: Settings { .shared }

    var body: some View {
        EssayEditor(bookID: bookID, session: session) { scope in
            GeometryReader { geometry in
                let toolbarInset = geometry.size.width * 0.06
                let editorInset = max(toolbarInset, (geometry.size.width - 680) / 2)
                VStack(spacing: 0) {
                    padToolbar(width: geometry.size.width - 2 * toolbarInset, scope: scope)
                        .padding(.horizontal, toolbarInset)
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 0.5)
                    scope.canvas(horizontalInset: editorInset)
                }
            }
            .background(ChromeStyle(background: settings.readerStyle.background, level: .panel))
            .accessibilityAction(.escape, onClose)
        }
    }

    private func padToolbar(width: CGFloat, scope: EssayEditorScope) -> some View {
        let target = PadReaderChrome.target
        let sideWidth = 2 * target
        let controls = HStack(spacing: 0) {
            Button("返回阅读", systemImage: "chevron.backward", action: onClose)
                .keyboardShortcut("e", modifiers: .command)
            Spacer(minLength: 0)
            scope.newButton
                .keyboardShortcut("n", modifiers: .command)
            scope.moreButton
        }
        .labelStyle(PadEssayToolbarLabel())
        .mobileIcon(.toolbarAction)

        return Group {
            if width >= 2 * sideWidth + 2 * target {
                controls.overlay {
                    scope.titleButton
                        .padding(.horizontal, sideWidth)
                }
            } else {
                VStack(spacing: 0) {
                    scope.titleButton
                    controls
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    private struct PadEssayToolbarLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(configuration)
                .labelStyle(.iconOnly)
                .frame(width: PadReaderChrome.target, height: PadReaderChrome.target)
                .contentShape(.rect)
                .hoverEffect(.highlight)
        }
    }
}
