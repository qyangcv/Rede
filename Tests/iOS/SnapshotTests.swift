import UIKit
import XCTest

typealias SnapshotImage = UIImage

final class SnapshotTests: RedeTestCase {
    static let platform = "iOS"

    func testLibrary() throws {
        try checkSnapshot("library", image: libraryImage())
    }

    func testLongCategoryTitle() throws {
        _ = selectLongCategory()
        try checkSnapshot("long-title", image: libraryImage())
    }

    func testReader() throws {
        openSample()
        try checkSnapshot("reader", image: app.screenshot().image)
    }

    private func libraryImage() throws -> UIImage {
        let top = require(app.navigationBars.firstMatch).frame.minY
        let image = app.screenshot().image
        let pixels = try XCTUnwrap(image.cgImage)
        let y = (top * image.scale).rounded()
        let rect = CGRect(x: 0, y: y, width: CGFloat(pixels.width), height: CGFloat(pixels.height) - y)
        return UIImage(cgImage: try XCTUnwrap(pixels.cropping(to: rect)), scale: image.scale, orientation: .up)
    }
}
