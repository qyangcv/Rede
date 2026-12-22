import SwiftUI

enum ReaderLayout {
    #if os(macOS)
    static let supportsPageLayout = true
    static let marginTop = 60
    static let marginBottom = 50
    static let gutter = 48
    static let pageNumberBottom: CGFloat = 18
    #else
    static let supportsPageLayout = UIDevice.current.userInterfaceIdiom == .pad
    static let marginTop = supportsPageLayout ? 76 : 34
    static let marginBottom = supportsPageLayout ? 64 : 28
    static let gutter = 28
    static let pageNumberBottom: CGFloat = supportsPageLayout ? 20 : 2
    static let chapterTitleTop: CGFloat = supportsPageLayout ? 26 : 6
    #endif

    static func cssVariables(safeArea: EdgeInsets) -> [String: String] {
        [
            "--safe-top": "\(safeArea.top)px",
            "--safe-bottom": "\(safeArea.bottom)px",
            "--safe-left": "\(safeArea.leading)px",
            "--safe-right": "\(safeArea.trailing)px",
            "--page-margin-top": "\(marginTop)px",
            "--page-margin-bottom": "\(marginBottom)px",
            "--page-gutter": "\(gutter)px",
        ]
    }
}
