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
            guard let label = observedLabel("focused-status") else { return nil }
            guard label.hasPrefix("Focused: Item ") else { return nil }
            return Int(label.split(separator: " ").last ?? "")
        }
        for _ in 0..<3 where index() == nil {
            XCUIRemote.shared.press(.up)
            _ = waitForLabel("focused-status") { $0.hasPrefix("Focused: Item ") }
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
        expectLabel("scroll-offset-status", description: "Scroll offset: 0,0…8", file: file, line: line) {
            guard let offset = Self.offset(from: $0) else { return false }
            return offset.x == 0 && (0...8).contains(offset.y)
        }
    }

    private func expectOffsetChange(file: StaticString = #filePath, line: UInt = #line) {
        expectLabel("scroll-offset-status", description: "a nonzero scroll offset", file: file, line: line) {
            guard let offset = Self.offset(from: $0) else { return false }
            return offset != .zero
        }
    }

    private static func offset(from label: String) -> SIMD2<Int>? {
        let prefix = "Scroll offset: "
        guard label.hasPrefix(prefix) else { return nil }
        let parts = label.dropFirst(prefix.count).split(separator: ",")
        guard parts.count == 2, let x = Int(parts[0]), let y = Int(parts[1]) else { return nil }
        return [x, y]
    }

    private func expect(_ id: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        expectLabel(id, description: value, file: file, line: line) { $0 == value }
    }

    /// CI recordings show the expected focus while XCTest occasionally receives
    /// an empty AX tree. Read each probe from one fresh application snapshot,
    /// rather than retaining a leaf query through SwiftUI accessibility updates.
    private func observedLabel(_ id: String) -> String? {
        guard let snapshot = try? app.snapshot() else { return nil }
        var pending: [any XCUIElementSnapshot] = [snapshot]
        var labels: [String] = []
        while let node = pending.popLast() {
            if node.elementType == .staticText && node.identifier == id { labels.append(node.label) }
            pending.append(contentsOf: node.children)
        }
        // Preserve the unique-identifier requirement; duplicated/missing labels
        // are not accepted as evidence that the requested state was reached.
        return labels.count == 1 ? labels[0] : nil
    }

    private func waitForLabel(_ id: String, matching condition: @escaping (String) -> Bool) -> String? {
        var matchedLabel: String?
        let predicate = NSPredicate { _, _ in
            MainActor.assumeIsolated {
                guard let label = self.observedLabel(id), condition(label) else { return false }
                matchedLabel = label
                return true
            }
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        _ = XCTWaiter.wait(for: [expectation], timeout: 15)
        // Assert the actual matching snapshot, even if its remote query completed
        // after the waiter deadline. An extra successful-path query could itself
        // return another transient empty tree. Only retry when no match was seen.
        return matchedLabel ?? observedLabel(id)
    }

    private func expectLabel(_ id: String, description: String, file: StaticString, line: UInt,
                             matching condition: @escaping (String) -> Bool) {
        let actual = waitForLabel(id, matching: condition)
        guard let actual, condition(actual) else {
            let details = "\(id): expected \(description), observed \(actual ?? "<missing or ambiguous>")"
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Layout state mismatch"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let hierarchy = XCTAttachment(string: details + "\n" + app.debugDescription)
            hierarchy.name = "Expected and observed layout state"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            XCTFail(details, file: file, line: line)
            return
        }
    }
}
