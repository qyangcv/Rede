import XCTest

extension UITests {
    private func checkAI(_ scenario: String, expected: String, file: StaticString = #filePath, line: UInt = #line) {
        app.launchEnvironment["REDE_AI_SCENARIO"] = scenario
        app.launch()
        let result = require(element("ai.result"))
        #if os(macOS)
        XCTAssertEqual(result.value as? String, expected, file: file, line: line)
        #else
        XCTAssertEqual(result.label, expected, file: file, line: line)
        #endif
    }

    func testAIModelDiscoveryAfterClearingAllAndReturningModels() {
        checkAI("catalog", expected: "-/AB/-/-/-/A")
    }

    func testAITemporaryChoicePreservesPreferenceAndEffort() {
        checkAI("preference", expected: "B/A/max/A/B")
    }

    func testAIDeletingPreferredProviderClearsPreference() {
        checkAI("deletion", expected: "-/-/cleared")
    }

    func testAISendingWithTemporaryModelPreservesPreference() {
        checkAI("sending", expected: "ok")
    }

    func testAIDisabledProviderUsesTemporaryAlternative() {
        checkAI("disabled", expected: "D/A/A/A")
    }

    func testAIMigrationUsesOriginalCacheAndDoesNotRepeatAfterRestart() {
        checkAI("legacy", expected: "AC/-/A/max/A/max")
        checkAI("migrated", expected: "AC/-/C/medium/A/max")
        checkAI("restored", expected: "C/-/C/medium/A/max")
    }

    func testAIConcurrentModelPreferenceEditsAndDelayedImports() {
        checkAI("replicas", expected: "passed")
    }

    func testAILegacyImportsDoNotOverwriteModelPreferences() {
        checkAI("import", expected: "ok")
    }
}
