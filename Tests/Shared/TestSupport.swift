import Foundation
import SnapshotTesting
import XCTest

@MainActor
class RedeTestCase: XCTestCase {
    let app = XCUIApplication()
    let firstChapter = "第一章 石桥"
    let secondChapter = "第二章 灯塔"
    private static let sampleID = "library.book.暮色书简"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        #if os(iOS)
        let performance = self is PerformanceTests
        #endif
        MainActor.assumeIsolated { [app] in
            #if os(macOS)
            app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
            #else
            if performance { app.launchArguments.append("--measure-animations") }
            #endif
            app.launchEnvironment["REDE_TEST_SESSION"] = UUID().uuidString
            app.launchEnvironment["REDE_TEST_ACTION"] = "seed"
            app.launch()
            let sample = app.descendants(matching: .any).matching(identifier: Self.sampleID).firstMatch
            XCTAssertTrue(sample.exists || sample.waitForExistence(timeout: 15), "Missing \(sample)")
            app.launchEnvironment["REDE_TEST_ACTION"] = "resume"
        }
    }

    override func tearDown() {
        continueAfterFailure = true
        MainActor.assumeIsolated { [app] in
            app.launchEnvironment["REDE_TEST_ACTION"] = "cleanup"
            app.launch()
            let confirmation = app.staticTexts["已清理"]
            XCTAssertTrue(confirmation.exists || confirmation.waitForExistence(timeout: 10))
            app.terminate()
        }
        super.tearDown()
    }

    var sampleBook: XCUIElement { element(Self.sampleID) }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @discardableResult
    func require(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 15),
                      "Missing \(element)", file: file, line: line)
        return element
    }

    func expectPage(_ page: Int, in chapter: String, file: StaticString = #filePath, line: UInt = #line) {
        let prefix = "\(chapter) 第 \(page) 页，"
        let match = NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "reader.progress", prefix)
        let progress = app.descendants(matching: .any).matching(match).firstMatch
        if !progress.exists && !progress.waitForExistence(timeout: 15) {
            let current = element("reader.progress")
            XCTFail("Expected \(prefix) got \(current.exists ? current.label : "阅读器进度未显示")",
                    file: file, line: line)
        }
    }

    func openSample() {
        openBook(sampleBook)
        expectPage(1, in: firstChapter)
        XCTAssertTrue(progressText.contains("暮色落在桥头"))
    }

    var progressText: String {
        element("reader.progress").label
    }

    func bookmarkQuote(from progress: String) throws -> String {
        let match = try XCTUnwrap(progress.firstMatch(of: #/共 [0-9]+ 页，(.+)/#))
        return String(match.1.prefix(12))
    }

    func checkFontReflow(enlarge: () -> Void, restore: () -> Void) throws {
        expectPage(2, in: firstChapter)
        let original = progressText
        func pageCount(_ text: String) throws -> Int {
            let match = try XCTUnwrap(text.firstMatch(of: #/共 ([0-9]+) 页，/#))
            return try XCTUnwrap(Int(match.1))
        }
        let count = try pageCount(original)
        enlarge()
        let changed = NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@ AND NOT (label CONTAINS %@)",
                                  "reader.progress", "\(firstChapter) 第 ", "共 \(count) 页，")
        let progress = require(app.descendants(matching: .any).matching(changed).firstMatch)
        XCTAssertGreaterThan(try pageCount(progress.label), count)
        XCTAssertFalse(progress.label.hasPrefix("\(firstChapter) 第 1 页，"))
        restore()
        XCTAssertTrue(element("reader.progress").wait(for: \.label, toEqual: original, timeout: 10),
                      "恢复字号后应回到 \(original)，实际为 \(progressText)")
    }

    func checkSearchNavigation(next: () -> Void, previous: () -> Void) {
        expectPage(1, in: secondChapter)
        let firstHit = progressText
        XCTAssertTrue(firstHit.contains("paperboat"))
        next()
        let lastPage = NSPredicate(format: "identifier == %@ AND label MATCHES %@",
                                   "reader.progress", "(?s)\(secondChapter) 第 ([2-9]|[1-9][0-9]+) 页，共 \\1 页，.*")
        let target = app.descendants(matching: .any).matching(lastPage).firstMatch
        XCTAssertTrue(target.exists || target.waitForExistence(timeout: 10),
                      "第二处命中应在第二章末页，实际为 \(progressText)")
        previous()
        expectPage(1, in: secondChapter)
        XCTAssertEqual(progressText, firstHit)
    }

    func checkRestoredPage() {
        expectPage(2, in: firstChapter)
        let before = progressText
        XCTAssertTrue(before.contains("水面上的光") || before.contains("潮水退尽"), before)
        XCTAssertFalse(before.contains("暮色落在桥头"))
        closeReader()
        app.launch()
        openBook(require(sampleBook))
        expectPage(2, in: firstChapter)
        XCTAssertEqual(progressText, before)
    }

    func measureAction(_ metrics: [XCTMetric] = [XCTClockMetric()], action: () -> Void, reset: () -> Void = {}) {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: metrics, options: options) {
            startMeasuring()
            action()
            stopMeasuring()
            reset()
        }
    }

    func checkSnapshot(_ name: String, image: SnapshotImage, file: StaticString = #filePath, line: UInt = #line) throws {
        continueAfterFailure = true
        let diffing = Diffing<SnapshotImage>.image(precision: 0.999, perceptualPrecision: 0.98)
        let actual = XCTAttachment(data: diffing.toData(image), uniformTypeIdentifier: "public.png")
        actual.name = "\(name).png"
        actual.lifetime = .keepAlways
        add(actual)

        let folder = "Snapshots/\(SnapshotTests.platform)"
        let url = try XCTUnwrap(Bundle(for: SnapshotTests.self).url(forResource: name, withExtension: "png",
                                                                   subdirectory: folder),
                                "Missing \(folder)/\(name).png", file: file, line: line)
        let reference = try XCTUnwrap(SnapshotImage(data: Data(contentsOf: url)), file: file, line: line)
        if let (message, artifacts) = diffing.diffV2(reference, image) {
            for case let .data(data, filename) in artifacts where filename != "failure.png" {
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = "\(name).\(filename)"
                add(attachment)
            }
            XCTFail("\(name).png — \(message)", file: file, line: line)
        }
    }
}
