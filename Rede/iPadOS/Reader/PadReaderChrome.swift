import SwiftUI

enum PadReaderChrome {
    static let target: CGFloat = 44
    static let spacing: CGFloat = 8

    static var surface: ConcentricRectangle {
        ConcentricRectangle(corners: .concentric(minimum: .fixed(2 * spacing)), isUniform: true)
    }

    static var selection: ConcentricRectangle {
        ConcentricRectangle(corners: .concentric(minimum: .fixed(spacing)), isUniform: true)
    }
}

extension View {
    func padReaderSurface() -> some View {
        let shape = PadReaderChrome.surface
        let background = ChromeStyle(background: Settings.shared.readerStyle.background, level: .panel)
        return clipShape(shape)
            .background {
                shape.fill(background)
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            }
    }
}
