import XCTest

@MainActor
final class EntityLayoutUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        #if os(tvOS)
        if name.contains("testRemoteRevealWhenPreviousRowIsFullyClipped") {
            app.launchArguments = ["--compact-viewport"]
        }
        #endif
        app.launch()
        XCTAssertTrue(app.staticTexts["focused-status"].waitForExistence(timeout: 15))
        #if os(tvOS)
        enterInventory()
        #endif
        expect("focused-status", "Focused: Item 1")
    }

    func testDirectionalFocusRevealsOffscreenItemsBeforeActivation() {
        #if !os(tvOS)
        app.buttons["default-focus"].tap()
        #endif
        for row in 1...5 {
            #if os(tvOS)
            XCUIRemote.shared.press(.down)
            #else
            app.typeKey(.downArrow, modifierFlags: [])
            #endif
            expect("focused-status", "Focused: Item \(row * 3 + 1)")
        }
        expectOffsetChange()
        #if os(tvOS)
        XCUIRemote.shared.press(.select)
        #else
        app.typeKey(" ", modifierFlags: [])
        #endif
        expect("selected-total-status", "Selections: 1")
        #if os(tvOS)
        for row in (0..<5).reversed() {
            XCUIRemote.shared.press(.up)
            expect("focused-status", "Focused: Item \(row * 3 + 1)")
        }
        #else
        app.buttons["default-focus"].tap()
        #endif
        expect("focused-status", "Focused: Item 1")
        expectNearStart()
    }

    #if !os(tvOS)
    func testNativeTapActivatesTheVisibleEntityOnce() {
        let firstItem = app.buttons["Inventory item 1"]
        XCTAssertTrue(firstItem.waitForExistence(timeout: 10))
        firstItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expect("selected-total-status", "Selections: 1")
        expect("focused-status", "Focused: Item 1")
        expect("selected-counts-status", "Selected counts: 1," + Array(repeating: "0", count: 23).joined(separator: ","))
    }

    func testNativeDragScrollsWithoutActivatingAnItem() {
        let surface = app.descendants(matching: .any)["inventory-surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        start.press(forDuration: 0.1, thenDragTo: end)
        expectOffsetChange()
        expect("selected-total-status", "Selections: 0")
        app.buttons["default-focus"].tap()
        expectNearStart()
    }
    #else
    func testRemoteRevealWhenPreviousRowIsFullyClipped() {
        for row in 1...2 {
            XCUIRemote.shared.press(.down)
            expect("focused-status", "Focused: Item \(row * 3 + 1)")
        }
        XCUIRemote.shared.press(.up)
        expect("focused-status", "Focused: Item 4")
        XCUIRemote.shared.press(.select)
        expect("selected-total-status", "Selections: 1")
    }
    #endif

    #if os(tvOS)
    private func enterInventory() {
        // UIKit may initially choose a SwiftUI control outside the game surface.
        // Enter the inventory with real Remote input before checking its navigation.
        func index() -> Int? {
            let label = app.staticTexts["focused-status"].label
            guard label.hasPrefix("Focused: Item ") else { return nil }
            return Int(label.split(separator: " ").last ?? "")
        }
        for _ in 0..<3 where index() == nil {
            XCUIRemote.shared.press(.up)
            let condition = XCTNSPredicateExpectation(predicate:
                NSPredicate(format: "label BEGINSWITH %@", "Focused: Item "),
                object: app.staticTexts["focused-status"])
            _ = XCTWaiter.wait(for: [condition], timeout: 3)
        }
        while let current = index(), current > 3 {
            XCUIRemote.shared.press(.up)
            expect("focused-status", "Focused: Item \(current - 3)")
        }
        while let current = index(), current > 1 {
            XCUIRemote.shared.press(.left)
            expect("focused-status", "Focused: Item \(current - 1)")
        }
    }
    #endif

    private func expectNearStart(file: StaticString = #filePath, line: UInt = #line) {
        // Minimal reveal need not restore the layout's eight-point outer padding.
        let condition = XCTNSPredicateExpectation(predicate:
            NSPredicate(format: "label MATCHES %@", "Scroll offset: 0,[0-8]"),
            object: app.staticTexts["scroll-offset-status"])
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed, file: file, line: line)
    }

    private func expectOffsetChange(file: StaticString = #filePath, line: UInt = #line) {
        let condition = XCTNSPredicateExpectation(predicate:
            NSPredicate(format: "label != %@", "Scroll offset: 0,0"),
            object: app.staticTexts["scroll-offset-status"])
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed, file: file, line: line)
    }
    private func expect(_ id: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value),
                                                  object: app.staticTexts[id])
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed, file: file, line: line)
    }
}
