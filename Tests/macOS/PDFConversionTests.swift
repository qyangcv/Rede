import XCTest

extension UITests {
    private func checkPDF(_ scenario: String, file: StaticString = #filePath, line: UInt = #line) {
        app.launchEnvironment["REDE_PDF_SCENARIO"] = scenario
        app.launch()
        let result = require(element("pdf.result"), file: file, line: line)
        XCTAssertEqual(result.value as? String, "passed", file: file, line: line)
    }

    func testPDFSplitPageAndByteLimitsOutlineAndCover() {
        checkPDF("split")
    }

    func testPDFMinerUAuthenticationSignedUploadsAndArchiveMapping() {
        checkPDF("client")
    }

    func testPDFConversionChapterLayoutAndEndnoteRoundTrip() {
        checkPDF("pipeline")
    }

    func testPDFConversionCacheResumeAndExpiration() {
        checkPDF("cache")
    }

    func testPDFTokenStoreTrimsAndDeletes() {
        checkPDF("tokenStore")
    }
}
