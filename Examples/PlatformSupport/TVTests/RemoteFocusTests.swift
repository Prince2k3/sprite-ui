import XCTest

@MainActor
final class RemoteFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Tile 1"].waitForExistence(timeout: 15))
    }

    private func expectFocus(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = app.buttons[label]
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed, file: file, line: line)
    }

    private func focusFirstTile() {
        for _ in 0..<3 { remote.press(.up) }
        for _ in 0..<3 { remote.press(.left) }
        expectFocus("Tile 1")
    }

    func testDirectionsSelectAndLongSelectActivateOnlyTheFocusedEntity() {
        focusFirstTile()
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Tile 1 activated 1 time(s)"].waitForExistence(timeout: 5))
        remote.press(.right); expectFocus("Tile 2")
        remote.press(.select, forDuration: 0.8)
        XCTAssertTrue(app.staticTexts["Tile 2 activated 1 time(s)"].waitForExistence(timeout: 5))
        remote.press(.down); expectFocus("Tile 5")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Tile 5 activated 1 time(s)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Gameplay actions: 0"].exists)
    }

    func testFocusHandsOffToSwiftUIAndPauseRemovesEntityTargets() {
        focusFirstTile()
        remote.press(.down); expectFocus("Tile 4")
        remote.press(.down)
        for _ in 0..<3 { remote.press(.left) }
        expectFocus("Pause")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Tile 1"])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
        remote.press(.select)
        XCTAssertTrue(app.buttons["Tile 1"].waitForExistence(timeout: 5))
        remote.press(.up)
        for _ in 0..<3 { remote.press(.left) }
        expectFocus("Tile 4")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Tile 4 activated 1 time(s)"].waitForExistence(timeout: 5))
    }
}
