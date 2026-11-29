import XCTest

@MainActor
final class RemoteNavigationTests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["focus-status"].waitForExistence(timeout: 15))
        expect("focus-status", "Focused: Item 1")
    }

    func testDirectionsSelectAndConfirmRestore() {
        remote.press(.right)
        expect("focus-status", "Focused: Item 2")
        remote.press(.down)
        expect("focus-status", "Focused: Item 5")
        remote.press(.left)
        expect("focus-status", "Focused: Item 4")
        remote.press(.up)
        expect("focus-status", "Focused: Item 1")
        remote.press(.select)
        expect("dialog-status", "Dialog: open")
        expect("focus-status", "Focused: Confirm")
        expect("activation-status", "Activations: 1,0,0,0,0,0")
        remote.press(.select)
        expect("confirmation-status", "Confirmations: 1")
        expect("dialog-status", "Dialog: closed")
        expect("focus-status", "Focused: Item 1")
    }

    func testModalDirectionsAndMenuRestore() {
        remote.press(.right)
        expect("focus-status", "Focused: Item 2")
        remote.press(.down)
        expect("focus-status", "Focused: Item 5")
        remote.press(.left)
        expect("focus-status", "Focused: Item 4")
        remote.press(.select)
        expect("focus-status", "Focused: Confirm")
        remote.press(.right)
        expect("focus-status", "Focused: Dismiss")
        remote.press(.left)
        expect("focus-status", "Focused: Confirm")
        remote.press(.menu)
        expect("dialog-status", "Dialog: closed")
        expect("focus-status", "Focused: Item 4")
        expect("confirmation-status", "Confirmations: 0")
        expect("activation-status", "Activations: 0,0,0,1,0,0")
        // A fresh Select must operate on the restored tile, not the old modal.
        remote.press(.select)
        expect("focus-status", "Focused: Confirm")
        expect("activation-status", "Activations: 0,0,0,2,0,0")
    }

    private func expect(_ id: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        // Semantic overlays replace the native proxies in the accessibility tree.
        // Observe controller status while actual XCUIRemote presses drive UIKit focus.
        let condition = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", text), object: app.staticTexts[id])
        // Menu delivery and the semantic accessibility snapshot settle separately
        // on the simulator. Keep the exact state assertions with a bounded wait.
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 10), .completed, file: file, line: line)
    }
}
