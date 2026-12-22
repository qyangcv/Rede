#if os(iOS)
import CoreText
import UIKit

enum Songti {
    static let faces: [(weight: Int, name: String)] = [
        (300, "STSongti-SC-Light"),
        (400, "STSongti-SC-Regular"),
        (700, "STSongti-SC-Bold")
    ]

    static let family = "\"Rede Songti SC\""
    static let path = "fonts/songti/Songti.ttc"

    static var collectionURL: URL? {
        let fonts = faces.compactMap { UIFont(name: $0.name, size: 16) }
        guard fonts.map(\.fontName) == faces.map(\.name),
              let font = fonts.first,
              let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL,
              FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else { return nil }
        return url
    }

    static var fontFaceCSS: [String] {
        faces.map { face in
            "@font-face { font-family: \(family); font-weight: \(face.weight); src: url(\"\(path)#\(face.name)\"); }"
        }
    }
}
#endif
