import XCTest

extension RedeTestCase {
    func openBook(_ book: XCUIElement) {
        book.tap()
    }

    func tapReader(at x: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
    }

    func closeReader() {
        tapReader(at: 0.5)
        require(app.buttons["关闭"]).tap()
        require(sampleBook)
    }

    func selectLongCategory() -> XCUIElement {
        let title = "沿海城市与古代航海路线的历史地理研究资料汇编"
        require(app.buttons["分类，我的书库"]).tap()
        require(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch).tap()
        return require(app.buttons["分类，\(title)"])
    }
}

final class UITests: RedeTestCase {
    func testFontSizeReflowsAndPreservesPosition() throws {
        func changeSize(at x: CGFloat, expected: String) {
            tapReader(at: 0.5)
            require(app.buttons["样式"]).tap()
            let stepper = require(app.steppers["字号"])
            for _ in 0..<4 {
                stepper.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            }
            require(app.staticTexts[expected])
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            require(app.buttons["样式"])
            tapReader(at: 0.5)
        }

        openSample()
        tapReader(at: 0.85)
        try checkFontReflow {
            changeSize(at: 0.75, expected: "120%")
        } restore: {
            changeSize(at: 0.25, expected: "100%")
        }
    }

    func testPageTurnAndRestoreAfterRelaunch() {
        openSample()
        tapReader(at: 0.85)
        checkRestoredPage()
        tapReader(at: 0.15)
        expectPage(1, in: firstChapter)
    }

    func testTableOfContentsAndHistory() {
        openSample()
        tapReader(at: 0.85)
        expectPage(2, in: firstChapter)
        let origin = progressText
        tapReader(at: 0.5)
        require(app.buttons["目录"]).tap()
        require(app.buttons[secondChapter]).tap()
        tapReader(at: 0.5)
        expectPage(1, in: secondChapter)
        XCTAssertTrue(progressText.contains("灯塔下的礁石旁"))
        let destination = progressText
        tapReader(at: 0.5)
        require(app.buttons["后退"]).tap()
        tapReader(at: 0.5)
        expectPage(2, in: firstChapter)
        XCTAssertEqual(progressText, origin)
        tapReader(at: 0.5)
        require(app.buttons["前进"]).tap()
        tapReader(at: 0.5)
        expectPage(1, in: secondChapter)
        XCTAssertEqual(progressText, destination)
    }

    func testSearchNavigatesToMatch() {
        openSample()
        tapReader(at: 0.5)
        require(app.buttons["搜索"]).tap()
        require(app.textFields["在本书中搜索"]).typeText("paperboat")
        require(element("reader.search.result.0")).tap()
        checkSearchNavigation {
            require(app.buttons["下一处"]).tap()
        } previous: {
            require(app.buttons["上一处"]).tap()
        }
        require(app.buttons["退出搜索"]).tap()
        XCTAssertTrue(app.buttons["退出搜索"].waitForNonExistence(timeout: 5))
    }

    func testBookmarkSurvivesRelaunchAndCanBeRemoved() throws {
        openSample()
        tapReader(at: 0.85)
        expectPage(2, in: firstChapter)
        let bookmarked = progressText
        let quote = try bookmarkQuote(from: bookmarked)
        tapReader(at: 0.5)
        require(app.buttons["标注"]).tap()
        require(app.buttons["添加书签"]).tap()
        require(app.buttons["移除书签"])
        app.launch()
        openBook(require(sampleBook))
        expectPage(2, in: firstChapter)
        tapReader(at: 0.15)
        expectPage(1, in: firstChapter)
        tapReader(at: 0.5)
        require(app.buttons["标注"]).tap()
        require(app.buttons["添加书签"])
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", quote)).firstMatch
        require(row).tap()
        tapReader(at: 0.5)
        expectPage(2, in: firstChapter)
        XCTAssertEqual(progressText, bookmarked)
        tapReader(at: 0.5)
        require(app.buttons["标注"]).tap()
        require(app.buttons["移除书签"]).tap()
        require(app.buttons["添加书签"])
        require(app.staticTexts["没有书签"])
    }

    func testLongCategoryHeadingStaysCentered() {
        let otherBook = require(element("library.book.Large"))
        let heading = selectLongCategory()
        require(sampleBook)
        XCTAssertTrue(otherBook.waitForNonExistence(timeout: 5))
        let more = require(app.buttons["更多"])
        XCTAssertEqual(heading.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThanOrEqual(heading.frame.maxX, more.frame.minX)
        XCTAssertTrue(heading.isHittable)
        XCTAssertTrue(more.isHittable)
    }

    func testHighlightAndNoteSurviveRelaunch() {
        openSample()
        let twilight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.267))
        twilight.press(forDuration: 1)
        let green = app.buttons["竹绿"]
        require(green).tap()
        XCTAssertTrue(green.waitForNonExistence(timeout: 5))
        twilight.tap()
        require(app.buttons["添加笔记"]).tap()
        require(app.staticTexts["暮色"])
        let editor = require(app.textViews.firstMatch)
        editor.tap()
        let note = "Evening at the bridge"
        editor.typeText(note)
        require(app.buttons["保存"]).tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))

        app.launch()
        require(sampleBook)
        openSample()
        twilight.tap()
        XCTAssertTrue(require(green).isSelected)
        require(app.buttons["编辑笔记"]).tap()
        require(app.staticTexts["暮色"])
        XCTAssertEqual(require(editor).value as? String, note)
    }
}
