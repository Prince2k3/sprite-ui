import XCTest

/// Uses native keyboard synthesis, never a published or injected ECS input event.
/// On iOS Simulator, enable I/O > Keyboard > Connect Hardware Keyboard.
@MainActor
final class KeyboardNavigationTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["default-focus"].waitForExistence(timeout: 15))
        // This public programmatic request also gives the game native keyboard focus.
        pressButton("default-focus")
        expect("focus-status", "Focused: Item 1")
    }

    func testSpatialNavigationAndKeyboardActivationRestore() {
        app.typeKey(.rightArrow, modifierFlags: [])
        expect("focus-status", "Focused: Item 2")
        app.typeKey(.downArrow, modifierFlags: [])
        expect("focus-status", "Focused: Item 5")
        app.typeKey(.leftArrow, modifierFlags: [])
        expect("focus-status", "Focused: Item 4")
        app.typeKey(.upArrow, modifierFlags: [])
        expect("focus-status", "Focused: Item 1")
        pressKeyboardActivation()
        expect("dialog-status", "Dialog: open")
        expect("focus-status", "Focused: Confirm")
        expect("activation-status", "Activations: 1,0,0,0,0,0")
        pressKeyboardActivation()
        expect("confirmation-status", "Confirmations: 1")
        expect("dialog-status", "Dialog: closed")
        expect("focus-status", "Focused: Item 1")
    }

    func testTabOrderWrapAndCancellationRestore() {
        app.typeKey(.tab, modifierFlags: [])
        expect("focus-status", "Focused: Item 2")
        app.typeKey(.tab, modifierFlags: .shift)
        expect("focus-status", "Focused: Item 1")
        app.typeKey(.tab, modifierFlags: .shift)
        expect("focus-status", "Focused: Item 6")
        app.typeKey(" ", modifierFlags: [])
        expect("focus-status", "Focused: Confirm")
        app.typeKey(.tab, modifierFlags: [])
        expect("focus-status", "Focused: Dismiss")
        app.typeKey(.tab, modifierFlags: [])
        expect("focus-status", "Focused: Confirm")
        #if os(iOS)
        // iOS XCUITest drops Escape synthesis; raw HID Escape works (verified with Device MCP).
        pressButton("cancel-focus")
        #else
        app.typeKey(.escape, modifierFlags: [])
        #endif
        expect("dialog-status", "Dialog: closed")
        expect("focus-status", "Focused: Item 6")
        expect("confirmation-status", "Confirmations: 0")
        expect("activation-status", "Activations: 0,0,0,0,0,1")
    }

    func testNativeProgrammaticControls() {
        pressButton("next-focus")
        expect("focus-status", "Focused: Item 2")
        pressButton("previous-focus")
        expect("focus-status", "Focused: Item 1")
        pressButton("activate-focus")
        expect("focus-status", "Focused: Confirm")
        pressButton("cancel-focus")
        expect("dialog-status", "Dialog: closed")
        expect("focus-status", "Focused: Item 1")
        pressButton("clear-focus")
        expect("focus-status", "Focused: None")
        pressButton("default-focus")
        expect("focus-status", "Focused: Item 1")
    }

    private func pressKeyboardActivation() {
        #if os(iOS)
        // iOS XCUITest drops Return synthesis; raw HID Return works (verified with Device MCP).
        app.typeKey(" ", modifierFlags: [])
        #else
        app.typeKey(.return, modifierFlags: [])
        #endif
    }

    private func pressButton(_ id: String) {
        #if os(macOS)
        app.buttons[id].click()
        #else
        app.buttons[id].tap()
        #endif
    }

    private func expect(_ id: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let condition = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", text), object: app.staticTexts[id])
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed, file: file, line: line)
    }
}
