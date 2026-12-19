import XCTest

final class PerformanceTests: RedeTestCase {
    func testLaunch() {
        measureAction([XCTApplicationLaunchMetric()]) {
            app.launch()
        } reset: {
            require(sampleBook)
        }
    }

    func testOpenLargeBook() {
        let large = require(element("library.book.Large"))
        measureAction {
            openBook(large)
            expectPage(1, in: "第1章 春潮")
        } reset: {
            closeReader()
        }
    }

    func testPageTurnRoundTrip() {
        openSample()
        measureAction([XCTClockMetric(), XCTHitchMetric(application: app)]) {
            app.typeKey(.rightArrow, modifierFlags: [])
            expectPage(2, in: firstChapter)
            app.typeKey(.leftArrow, modifierFlags: [])
            expectPage(1, in: firstChapter)
        }
    }
}
