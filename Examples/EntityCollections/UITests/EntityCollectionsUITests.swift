import XCTest

@MainActor
final class EntityCollectionsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        if name.contains("testAdaptive") {
            app.launchArguments += ["--adaptive-layout", "--variable-item-sizes"]
        }
        #if os(tvOS)
        if name.contains("testRemoteCompactViewportClipsPreviousRowDuringReveal") {
            app.launchArguments = ["--compact-viewport"]
        }
        #endif
        app.launch()
        XCTAssertTrue(app.staticTexts["focused-status"].waitForExistence(timeout: 15))
        #if os(tvOS)
        enterInventory()
        #endif
        expect("focused-status", "Focused: Item 1")
        expectMetric("item-count-status", prefix: "Items: ", equals: 10_000)
        expect("error-status", "Error: None")
        expectBoundedPool()
    }

    #if !os(tvOS)
    func testAdaptiveWidthAndSizeChangesPreserveSelectionAndPoolBounds() {
        expect("size-mode-status", "Sizes: Variable")
        let columns = metric("column-count-status", prefix: "Columns: ")
        XCTAssertGreaterThan(columns, 1)
        tapItem(1)
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
        tapControl("compact-width")
        expect("width-status", "Width: Compact")
        XCTAssertLessThan(metric("column-count-status", prefix: "Columns: "), columns)
        expect("focused-status", "Focused: Item 1")
        expect("selected-item-status", "Selected: Item 1 (1)")
        expectBoundedPool()
        tapItem(1)
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 2)
        tapControl("variable-sizes")
        expect("size-mode-status", "Sizes: Uniform")
        expect("selected-item-status", "Selected: Item 1 (2)")
        expectBoundedPool()
    }

    func testNativeTapSelectsTheBoundItemOnce() {
        tapItem(1)
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
        expect("selected-item-status", "Selected: Item 1 (1)")
        expect("focused-status", "Focused: Item 1")
        expectBoundedPool()
    }

    func testNativeDragScrollsWithoutSelecting() {
        let surface = app.descendants(matching: .any)["collection-surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        start.press(forDuration: 0.1, thenDragTo: end)
        expectOffsetChange()
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 0)
        expectBoundedPool()
    }

    func testFarJumpReusesBoundedPoolAndPreservesSelectionData() {
        tapItem(1)
        let initialConfigurations = metric("configure-count-status", prefix: "Configurations: ")
        app.buttons["jump-9001"].tap()
        expect("focused-status", "Focused: Item 9001")
        expectOffsetChange()
        expectBoundedPool()
        XCTAssertGreaterThan(metric("configure-count-status", prefix: "Configurations: "), initialConfigurations)
        XCTAssertLessThan(metric("configure-count-status", prefix: "Configurations: "), 100)
        XCTAssertGreaterThan(metric("reuse-count-status", prefix: "Reuses: "), 0)
        pressKey(.space)
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 2)
        expect("selected-item-status", "Selected: Item 9001 (1)")
        app.buttons["default-focus"].tap()
        expect("focused-status", "Focused: Item 1")
        let first = app.buttons["Collection item 1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertEqual(first.value as? String, "1 selections")
        expectBoundedPool()
        XCTAssertLessThan(metric("configure-count-status", prefix: "Configurations: "), 150)
    }

    func testNativeArrowsRevealUnrealizedRowsAndActivate() {
        app.buttons["default-focus"].tap()
        for row in 1...8 {
            pressKey(.down)
            expect("focused-status", "Focused: Item \(row * 3 + 1)")
        }
        expectOffsetChange()
        pressKey(.space)
        expect("selected-item-status", "Selected: Item 25 (1)")
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
        expectBoundedPool()
    }

    func testNativeDatasetEditsPreserveVisibleAnchorAndStableSelection() {
        app.segmentedControls["arrangement-picker"].buttons["Column"].tap()
        app.buttons["jump-9001"].tap()
        expect("focused-status", "Focused: Item 9001")
        // Approach from below so the focused item is also the top visible anchor.
        for id in 9002...9005 {
            pressKey(.down)
            expect("focused-status", "Focused: Item \(id)")
        }
        for id in (9001...9004).reversed() {
            pressKey(.up)
            expect("focused-status", "Focused: Item \(id)")
        }
        expect("anchor-status", "First visible: Item 9001")
        pressKey(.space)
        expect("selected-item-status", "Selected: Item 9001 (1)")

        for (control, count) in [("insert-item", 10_001), ("remove-item", 10_000), ("reverse-items", 10_000)] {
            tapControl(control)
            expectMetric("item-count-status", prefix: "Items: ", equals: count)
            expect("anchor-status", "First visible: Item 9001")
            expect("selected-item-status", "Selected: Item 9001 (1)")
            expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
            expectBoundedPool()
        }
        tapControl("jump-9001")
        expect("focused-status", "Focused: Item 9001")
        tapItem(9001)
        expect("selected-item-status", "Selected: Item 9001 (2)")
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 2)
        expectBoundedPool()
    }

    private enum NavigationKey: String {
        case space, up, down
        var nativeKey: XCUIKeyboardKey {
            switch self {
            case .space: XCUIKeyboardKey(rawValue: " ")
            case .up: .upArrow
            case .down: .downArrow
            }
        }
    }

    private func pressKey(_ key: NavigationKey, file: StaticString = #filePath, line: UInt = #line) {
        guard let directory = ProcessInfo.processInfo.environment["SPRITEUI_NATIVE_KEYBOARD_DIRECTORY"] else {
            app.typeKey(key.nativeKey, modifierFlags: [])
            return
        }
        // Only the UI-test runner knows this host-side bridge. The app receives
        // native keyboard down/up events, never a call to its navigation methods.
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let id = UUID().uuidString
        let request = root.appendingPathComponent("\(id).request.json")
        let response = root.appendingPathComponent("\(id).response.json")
        do {
            try JSONSerialization.data(withJSONObject: ["key": key.rawValue]).write(to: request, options: .atomic)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                FileManager.default.fileExists(atPath: response.path)
            }, object: nil)
            guard XCTWaiter.wait(for: [ready], timeout: 20) == .completed else {
                XCTFail("Native keyboard delivery did not acknowledge \(key.rawValue)", file: file, line: line)
                return
            }
            let result = try JSONSerialization.jsonObject(with: Data(contentsOf: response)) as? [String: Any]
            XCTAssertEqual(result?["delivered"] as? Bool, true,
                result?["error"] as? String ?? "Native keyboard delivery failed", file: file, line: line)
            try FileManager.default.removeItem(at: response)
        } catch {
            XCTFail("Native keyboard transport: \(error)", file: file, line: line)
        }
    }

    private func tapControl(_ id: String) {
        let control = app.buttons[id]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let outerScroll = app.scrollViews.firstMatch
        for _ in 0..<6 where !control.isHittable {
            let forward = control.frame.midY > outerScroll.frame.midY
            // Drag the outer margin, outside the game viewport, so revealing
            // tools does not accidentally scroll the collection itself.
            let start = outerScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: forward ? 0.8 : 0.2))
            let end = outerScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: forward ? 0.2 : 0.8))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(control.isHittable)
        control.tap()
    }

    private func tapItem(_ id: Int) {
        let item = app.buttons["Collection item \(id)"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    #else
    func testAdaptiveRemoteNavigationUsesResolvedColumnsAndVariableRows() {
        expect("size-mode-status", "Sizes: Variable")
        let columns = metric("column-count-status", prefix: "Columns: ")
        XCTAssertGreaterThan(columns, 1)
        for row in 1...6 {
            XCUIRemote.shared.press(.down)
            expect("focused-status", "Focused: Item \(1 + row * columns)")
            expectBoundedPool()
        }
        XCUIRemote.shared.press(.select)
        expect("selected-item-status", "Selected: Item \(1 + 6 * columns) (1)")
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
        for row in (0..<6).reversed() {
            XCUIRemote.shared.press(.up)
            expect("focused-status", "Focused: Item \(1 + row * columns)")
        }
        expectBoundedPool()
    }

    func testNativeAccessibilityTreeExcludesSpriteKitImplementationNodes() {
        XCTAssertTrue(app.buttons["Collection item 1"].waitForExistence(timeout: 5))
        let hierarchy = app.debugDescription
        XCTAssertFalse(hierarchy.contains("label: '__sprite'"))
        XCTAssertFalse(hierarchy.contains("label: '__scrollViewport'"))
    }

    func testRemoteHeldDirectionStillRepeats() {
        XCUIRemote.shared.press(.down, forDuration: 2)
        expectLabel("focused-status", description: "a later item in the first column", file: #filePath, line: #line) {
            guard $0.hasPrefix("Focused: Item "), let item = Int($0.split(separator: " ").last ?? "") else { return false }
            return item > 4 && (item - 1).isMultiple(of: 3)
        }
        expectBoundedPool()
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 0)
    }

    func testRemoteVisibleRowsDoNotSkipAfterSettling() {
        // A momentary press must remain one move after native animations and
        // presentation updates, even when the destination is partially clipped.
        for _ in 0..<6 {
            for item in [4, 7, 10] {
                XCUIRemote.shared.press(.down)
                expect("focused-status", "Focused: Item \(item)")
                expectBoundedPool()
                expect("focused-status", "Focused: Item \(item)")
            }
            for item in [7, 4, 1] {
                XCUIRemote.shared.press(.up)
                expect("focused-status", "Focused: Item \(item)")
            }
        }
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 0)
    }

    func testRemoteCompactViewportClipsPreviousRowDuringReveal() {
        // A 52-point viewport fits one 44-point row plus padding. Each reveal
        // fully clips the previous native proxy, exercising the native focus handoff.
        // Repeat both directions: UIKit must also complete later handoffs after
        // the prior source proxy has already left its focus hierarchy.
        for _ in 0..<3 {
            for (item, offset) in [(4, 52), (7, 104)] {
                XCUIRemote.shared.press(.down)
                expect("focused-status", "Focused: Item \(item)")
                expect("scroll-offset-status", "Scroll offset: 0,\(offset)")
            }
            for (item, offset) in [(4, 60), (1, 8)] {
                XCUIRemote.shared.press(.up)
                expect("focused-status", "Focused: Item \(item)")
                expect("scroll-offset-status", "Scroll offset: 0,\(offset)")
            }
        }
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 0)
        XCUIRemote.shared.press(.select)
        expect("selected-item-status", "Selected: Item 1 (1)")
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
        expectBoundedPool()
    }

    func testRemoteCrossesUnrealizedRowsAndSelects() {
        // These are native Remote events, not the demo's navigation buttons.
        for row in 1...8 {
            XCUIRemote.shared.press(.down)
            expect("focused-status", "Focused: Item \(row * 3 + 1)")
            expectBoundedPool()
        }
        expectOffsetChange()
        XCUIRemote.shared.press(.right)
        expect("focused-status", "Focused: Item 26")
        XCUIRemote.shared.press(.select)
        expect("selected-item-status", "Selected: Item 26 (1)")
        expectMetric("selected-total-status", prefix: "Selections: ", equals: 1)
        for row in (0..<8).reversed() {
            XCUIRemote.shared.press(.up)
            expect("focused-status", "Focused: Item \(row * 3 + 2)")
        }
        XCUIRemote.shared.press(.left)
        expect("focused-status", "Focused: Item 1")
        expectBoundedPool()
    }
    #endif

    #if os(tvOS)
    private func enterInventory() {
        // UIKit may start on a SwiftUI tool outside the game. Enter with native
        // Remote events, as in EntityLayout, then normalize to the first cell.
        func index() -> Int? {
            guard let label = observedLabel("focused-status") else { return nil }
            guard label.hasPrefix("Focused: Item ") else { return nil }
            return Int(label.split(separator: " ").last ?? "")
        }
        for _ in 0..<3 where index() == nil {
            XCUIRemote.shared.press(.up)
            _ = waitForLabel("focused-status") { $0.hasPrefix("Focused: Item ") }
        }
        let columns = metric("column-count-status", prefix: "Columns: ")
        XCTAssertGreaterThan(columns, 0)
        while let current = index(), current > columns {
            XCUIRemote.shared.press(.up)
            expect("focused-status", "Focused: Item \(current - columns)")
        }
        while let current = index(), current > 1 {
            XCUIRemote.shared.press(.left)
            expect("focused-status", "Focused: Item \(current - 1)")
        }
    }
    #endif

    private func expectBoundedPool(file: StaticString = #filePath, line: UInt = #line) {
        let realized = metric("realized-count-status", prefix: "Realized: ", file: file, line: line)
        let pooled = metric("pooled-count-status", prefix: "Pooled: ", file: file, line: line)
        XCTAssertGreaterThan(realized, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(realized, pooled, file: file, line: line)
        XCTAssertLessThanOrEqual(pooled, 48, file: file, line: line)
        expectMetric("capacity-status", prefix: "Capacity: ", equals: 48, file: file, line: line)
        expect("error-status", "Error: None", file: file, line: line)
    }

    private func metric(_ id: String, prefix: String,
                        file: StaticString = #filePath, line: UInt = #line) -> Int {
        let label = waitForLabel(id) { Self.numericMetric($0, prefix: prefix) != nil }
        guard let label, let value = Self.numericMetric(label, prefix: prefix) else {
            recordMismatch(id, expected: "a numeric value after \(prefix)", actual: label, file: file, line: line)
            return -1
        }
        return value
    }

    nonisolated private static func numericMetric(_ label: String, prefix: String) -> Int? {
        guard label.hasPrefix(prefix) else { return nil }
        // SwiftUI localizes numeric Text interpolation, including grouping marks
        // and non-ASCII decimal digits. Compare the numeric value, not its spelling.
        let digits = label.dropFirst(prefix.count).compactMap(\.wholeNumberValue).map(String.init).joined()
        return Int(digits)
    }

    private func expectMetric(_ id: String, prefix: String, equals value: Int,
                              file: StaticString = #filePath, line: UInt = #line) {
        expectLabel(id, description: "\(prefix)\(value)", file: file, line: line) {
            Self.numericMetric($0, prefix: prefix) == value
        }
    }

    private func expectOffsetChange(file: StaticString = #filePath, line: UInt = #line) {
        expectLabel("scroll-offset-status", description: "a nonzero scroll offset", file: file, line: line) {
            // Scroll offsets are clamped nonnegative. Combining both localized
            // components' digits is zero exactly when both components are zero.
            (Self.numericMetric($0, prefix: "Scroll offset: ") ?? 0) > 0
        }
    }

    private func expect(_ id: String, _ value: String,
                        file: StaticString = #filePath, line: UInt = #line) {
        expectLabel(id, description: value, file: file, line: line) { $0 == value }
    }

    private func observedLabel(_ id: String) -> String? {
        guard let snapshot = try? app.snapshot() else { return nil }
        var pending: [any XCUIElementSnapshot] = [snapshot]
        var labels: [String] = []
        while let node = pending.popLast() {
            if node.elementType == .staticText && node.identifier == id { labels.append(node.label) }
            pending.append(contentsOf: node.children)
        }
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
        return matchedLabel ?? observedLabel(id)
    }

    private func expectLabel(_ id: String, description: String, file: StaticString, line: UInt,
                             matching condition: @escaping (String) -> Bool) {
        let actual = waitForLabel(id, matching: condition)
        guard let actual, condition(actual) else {
            recordMismatch(id, expected: description, actual: actual, file: file, line: line)
            return
        }
    }

    private func recordMismatch(_ id: String, expected: String, actual: String?, file: StaticString, line: UInt) {
        let details = "\(id): expected \(expected), observed \(actual ?? "<missing or ambiguous>")"
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Collection state mismatch"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let hierarchy = XCTAttachment(string: details + "\n" + app.debugDescription)
        hierarchy.name = "Expected and observed collection state"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        XCTFail(details, file: file, line: line)
    }
}
