import XCTest

/// Inspects the native accessibility tree. XCUI taps exercise ordinary touch
/// routing through the transparent semantic overlay, not VoiceOver activation.
@MainActor
final class AccessibilityUITests: XCTestCase {
    private var app: XCUIApplication!
    private let semanticPrefix = "spriteui-accessibility-"

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    func testEntityLabelsValuesAndTraits() {
        let treasure = semanticButton
        XCTAssertTrue(treasure.waitForExistence(timeout: 10))
        XCTAssertEqual(treasure.label, "Collect treasure")
        XCTAssertEqual(treasure.value as? String, "0 coins")
        XCTAssertEqual(treasure.elementType, .button)
        XCTAssertTrue(treasure.isEnabled)

        let charge = semanticItem("Treasure charge")
        XCTAssertTrue(charge.exists)
        XCTAssertEqual(charge.value as? String, "1 of 3")
        XCTAssertFalse(charge.isSelected)
        let score = semanticItem("Score")
        XCTAssertTrue(score.exists)
        XCTAssertEqual(score.elementType, .staticText)
        XCTAssertEqual(score.value as? String, "Coins: 0")
        XCTAssertTrue(app.buttons["fully-charge"].exists)
        XCTAssertTrue(app.buttons["reset-game"].exists)
    }

    func testSemanticButtonTapUsesPointerRoute() {
        let treasure = semanticButton
        XCTAssertTrue(treasure.waitForExistence(timeout: 10))
        // tap() hits the entity's screen position and its targeted TapGesture.
        // This does NOT invoke accessibilityAction(.default) with VoiceOver.
        treasure.tap()
        expectValue("1 coins", on: treasure)
        expectValue("Coins: 1", on: semanticItem("Score"))
    }

    func testChargeButtonsUpdateSemanticValueAndSelectedTrait() {
        XCTAssertTrue(semanticButton.waitForExistence(timeout: 10))
        tapButton("increase-charge")
        expectValue("2 of 3", on: semanticItem("Treasure charge"))
        tapButton("fully-charge")
        let charge = semanticItem("Treasure charge")
        expectValue("3 of 3", on: charge)
        expectation(for: NSPredicate(format: "selected == true"), evaluatedWith: charge)
        waitForExpectations(timeout: 5)
        tapButton("decrease-charge")
        expectValue("2 of 3", on: charge)
        // Native buttons publish ActionRequested; these do not exercise the
        // VoiceOver adjustable gesture or custom-actions menu themselves.
    }

    func testHideDisablePauseAndResetLifecycle() {
        XCTAssertTrue(semanticButton.waitForExistence(timeout: 10))
        setToggle("hide-treasure", to: true)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: semanticButton)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(semanticItem("Treasure charge").exists)
        setToggle("hide-treasure", to: false)
        XCTAssertTrue(semanticButton.waitForExistence(timeout: 5))

        setToggle("disable-items", to: true)
        expectDisabled(semanticButton)
        expectDisabled(semanticItem("Treasure charge"))
        expectValue("0 coins", on: semanticButton)
        setToggle("disable-items", to: false)

        setToggle("pause-game", to: true)
        expectDisabled(semanticButton)
        expectDisabled(semanticItem("Treasure charge"))
        expectValue("Coins: 0 · Paused", on: semanticItem("Score"))
        reveal(app.buttons["fully-charge"])
        XCTAssertFalse(app.buttons["fully-charge"].isEnabled)
        tapButton("reset-game")
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: semanticButton)
        waitForExpectations(timeout: 5)
        expectValue("1 of 3", on: semanticItem("Treasure charge"))
        expectValue("Coins: 0", on: semanticItem("Score"))
    }

    private var semanticButton: XCUIElement {
        app.buttons.matching(semanticPredicate("Collect treasure")).firstMatch
    }

    private func semanticItem(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(semanticPredicate(label)).firstMatch
    }

    private func semanticPredicate(_ label: String) -> NSPredicate {
        NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", semanticPrefix, label)
    }

    private func expectValue(_ value: String, on element: XCUIElement) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        waitForExpectations(timeout: 5)
    }

    private func expectDisabled(_ element: XCUIElement) {
        XCTAssertTrue(element.exists) // Disabled items remain readable.
        expectation(for: NSPredicate(format: "enabled == false"), evaluatedWith: element)
        waitForExpectations(timeout: 5)
    }

    private func tapButton(_ identifier: String) {
        let button = app.buttons[identifier]
        reveal(button)
        button.tap()
    }

    private func setToggle(_ identifier: String, to enabled: Bool) {
        let toggle = app.switches[identifier]
        reveal(toggle)
        if (toggle.value as? String == "1") != enabled { toggle.tap() }
        XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
    }

    private func reveal(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        for _ in 0..<5 {
            if element.isHittable { return }
            app.swipeUp()
        }
        for _ in 0..<5 {
            if element.isHittable { return }
            app.swipeDown()
        }
        XCTAssertTrue(element.isHittable)
    }
}
