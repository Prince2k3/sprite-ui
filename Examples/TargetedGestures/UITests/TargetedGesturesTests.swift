import XCTest

@MainActor final class TargetedGesturesTests: XCTestCase {
    func testMinimalPredicateTap() { check([]) }
    func testNestedOverlayPredicateTap() { check(["--nested", "--overlay"]) }
    func testNestedOverlayWithSmallerOuterFrame() { check(["--nested", "--overlay", "--tight-frame"]) }
    func testDirectEntityTap() { check(["--direct"]) }
    func testSimultaneousPredicateTap() { check(["--nested", "--overlay", "--simultaneous"]) }
    func testHighPriorityTap() { check(["--high-priority", "--nested", "--overlay"]) }
    func testVoidTap() { check(["--void"]) }
    func testDrag() { check(["--drag"]) }
    func testWrapperTap() { check(["--wrapper", "--nested", "--overlay"]) }
    func testRepeatAfterGeometryChangeAndHostRecreation() { check(["--nested"], repeats: true) }
    func testNavigationReturnKeepsTargetedTapBound() { check(["--navigation"]) }
    func testManualHitTestControl() { check(["--nested", "--overlay", "--manual"]) }

    private func check(_ arguments: [String], repeats: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = arguments; app.launch()
        let probe = app.staticTexts["tap-probe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 15), file: file, line: line)
        let start = probe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if arguments.contains("--drag") {
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 35, dy: 15)))
        } else { start.tap() }
        expectTap(1, in: app, file: file, line: line)
        if arguments.contains("--navigation") {
            app.buttons["cover-board"].tap()
            app.navigationBars["Cover"].buttons["Board"].tap()
            XCTAssertTrue(probe.waitForExistence(timeout: 10), file: file, line: line)
            probe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            expectTap(2, in: app, file: file, line: line)
        }
        if repeats {
            app.buttons["move-board"].tap()
            probe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            expectTap(2, in: app, file: file, line: line)
            app.buttons["recreate-host"].tap()
            probe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            expectTap(3, in: app, file: file, line: line)
        }
    }

    private func expectTap(_ count: Int, in app: XCUIApplication, file: StaticString, line: UInt) {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Taps: \(count)"),
                                                  object: app.staticTexts["tap-count"])
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed, file: file, line: line)
        XCTAssertEqual(app.staticTexts["tap-target"].label, "Target: Gem 1", file: file, line: line)
    }
}
