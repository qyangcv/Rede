import AppKit
import XCTest

typealias SnapshotImage = NSImage

final class SnapshotTests: RedeTestCase {
    static let platform = "macOS"

    func testLibrary() throws {
        let window = app.windows.containing(.any, identifier: "library.book.暮色书简").firstMatch
        let grid = window.scrollViews.containing(.any, identifier: "library.book.暮色书简").firstMatch
        try checkSnapshot("library", image: content(of: window, leading: grid.frame.minX - window.frame.minX))
    }

    func testReader() throws {
        openSample()
        let window = app.windows.containing(.any, identifier: "reader.progress").firstMatch
        try checkSnapshot("reader", image: content(of: window))
    }

    private func content(of window: XCUIElement, leading: CGFloat = 0) throws -> NSImage {
        let image = window.screenshot().image
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let scale = CGFloat(pixels.width) / window.frame.width
        let bounds = CGRect(x: leading, y: 0, width: window.frame.width - leading, height: window.frame.height)
        let content = bounds.insetBy(dx: 8, dy: 8)
        let crop = content.applying(CGAffineTransform(scaleX: scale, y: scale))
        return NSImage(cgImage: try XCTUnwrap(pixels.cropping(to: crop)), size: content.size)
    }
}
