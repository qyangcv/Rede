import XCTest

extension RedeTestCase {
    func openBook(_ book: XCUIElement) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(book.wait(for: \.isHittable, toEqual: true, timeout: 5))
        book.doubleClick()
    }

    func closeReader() {
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(element("reader.progress").waitForNonExistence(timeout: 10))
        require(sampleBook)
    }
}

final class UITests: RedeTestCase {
    func testFontSizeReflowsAndPreservesPosition() throws {
        openSample()
        app.typeKey(.rightArrow, modifierFlags: [])
        try checkFontReflow {
            for _ in 0..<4 {
                app.typeKey("+", modifierFlags: .command)
            }
        } restore: {
            app.typeKey("0", modifierFlags: .command)
        }
    }

    private func chooseReadingCommand(_ title: String) {
        app.menuBars.menuBarItems["阅读"].click()
        let command = require(app.menuItems[title])
        XCTAssertTrue(command.wait(for: \.isEnabled, toEqual: true, timeout: 5), "菜单项不可用：\(title)")
        command.click()
    }

    func testPageTurnAndRestoreAfterRelaunch() {
        openSample()
        app.typeKey(.rightArrow, modifierFlags: [])
        checkRestoredPage()
        app.typeKey(.leftArrow, modifierFlags: [])
        expectPage(1, in: firstChapter)
    }

    func testTableOfContentsAndHistory() {
        openSample()
        app.typeKey(.rightArrow, modifierFlags: [])
        expectPage(2, in: firstChapter)
        let origin = progressText
        app.typeKey("b", modifierFlags: .command)
        require(app.buttons[secondChapter]).click()
        expectPage(1, in: secondChapter)
        XCTAssertTrue(progressText.contains("灯塔下的礁石旁"))
        let destination = progressText
        app.typeKey("[", modifierFlags: .command)
        expectPage(2, in: firstChapter)
        XCTAssertEqual(progressText, origin)
        app.typeKey("]", modifierFlags: .command)
        expectPage(1, in: secondChapter)
        XCTAssertEqual(progressText, destination)
    }

    func testSearchNavigatesToMatch() {
        openSample()
        app.typeKey("f", modifierFlags: .command)
        let field = require(app.searchFields["在本书中搜索"])
        field.click()
        let query = "paperboat"
        for character in query {
            field.typeKey(String(character), modifierFlags: [])
        }
        XCTAssertEqual(field.value as? String, query)
        require(app.staticTexts["2 处匹配"])
        let first = require(element("reader.search.result.0"))
        first.click()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        checkSearchNavigation {
            chooseReadingCommand("搜索下一处")
        } previous: {
            chooseReadingCommand("搜索上一处")
        }
    }

    func testBookmarkSurvivesRelaunchAndCanBeRemoved() throws {
        openSample()
        app.typeKey(.rightArrow, modifierFlags: [])
        expectPage(2, in: firstChapter)
        let bookmarked = progressText
        let quote = try bookmarkQuote(from: bookmarked)
        require(app.buttons["添加书签"])
        app.typeKey("d", modifierFlags: .command)
        require(app.buttons["移除书签"])
        closeReader()
        app.launch()
        openBook(require(sampleBook))
        expectPage(2, in: firstChapter)
        require(app.buttons["移除书签"])
        app.typeKey(.leftArrow, modifierFlags: [])
        expectPage(1, in: firstChapter)
        require(app.buttons["添加书签"])
        chooseReadingCommand("显示书签")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", quote)).firstMatch
        require(row).click()
        expectPage(2, in: firstChapter)
        XCTAssertEqual(progressText, bookmarked)
        require(app.buttons["移除书签"]).click()
        require(app.buttons["添加书签"])
        chooseReadingCommand("显示书签")
        require(app.staticTexts["没有书签"])
    }

    func testHighlightAndNoteSurviveRelaunch() {
        openSample()
        let quote = "暮色落在桥头"
        let opening = NSPredicate(format: "value BEGINSWITH %@", quote)
        let paragraph = require(app.webViews.staticTexts.matching(opening).firstMatch)
        let start = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.25))
        let end = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.25))
        start.click(forDuration: 0.2, thenDragTo: end)
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25)).rightClick()
        require(app.menuItems["添加笔记"]).click()
        require(app.buttons["竹绿"]).click()
        let note = "Dusk"
        require(app.textViews.firstMatch).typeText(note)
        require(app.buttons["确认"]).click()
        closeReader()
        app.launch()
        require(sampleBook)
        openSample()
        chooseReadingCommand("显示高亮与笔记")
        require(app.buttons["鹅黄"]).click()
        require(app.staticTexts["没有该颜色的高亮"])
        require(app.buttons["竹绿"]).click()
        let row = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", quote, note)
        require(app.buttons.matching(row).firstMatch)
    }
}
