#if os(iOS)
import SwiftUI

struct FontDropdown: View {
    @Binding var selection: ReaderFont

    var body: some View {
        let fonts = ReaderFont.allCases.filter(\.isAvailable)
        let thirdParty = fonts.filter { !$0.isBuiltin }
        DropdownHeading(title: "内置字体")
        rows(fonts.filter(\.isBuiltin))
        if !thirdParty.isEmpty {
            DropdownDivider()
            DropdownHeading(title: "第三方字体")
            rows(thirdParty)
        }
    }

    private func rows(_ fonts: [ReaderFont]) -> some View {
        ForEach(fonts) { font in
            DropdownRow(title: font.name, selected: selection == font) {
                selection = font
            }
        }
    }
}
#endif
