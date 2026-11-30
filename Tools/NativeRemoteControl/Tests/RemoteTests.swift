import XCTest

@MainActor
final class RemoteTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["focused-status"].waitForExistence(timeout: 15))
        expect("Focused: Item 1")
    }
    func testMomentaryDownMovesOneRow() {
        XCUIRemote.shared.press(.down)
        expect("Focused: Item 4")
    }
    func testTwoSecondHoldRepeats() {
        XCUIRemote.shared.press(.down, forDuration: 2)
        let label = app.staticTexts["focused-status"].label
        print("NATIVE_CONTROL_TWO_SECOND_HOLD: \(label)")
        let item = Int(label.split(separator: " ").last ?? "") ?? 0
        XCTAssertGreaterThan(item, 4)
    }
    func testFourSecondHoldRepeats() {
        XCUIRemote.shared.press(.down, forDuration: 4)
        let label = app.staticTexts["focused-status"].label
        print("NATIVE_CONTROL_FOUR_SECOND_HOLD: \(label)")
        let item = Int(label.split(separator: " ").last ?? "") ?? 0
        XCTAssertGreaterThan(item, 4)
    }
    private func expect(_ label: String) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app.staticTexts["focused-status"])
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed)
    }
}
