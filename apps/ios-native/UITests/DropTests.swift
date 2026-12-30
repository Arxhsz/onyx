import XCTest

/// The card that drops down over the browser: it can be touched, so can the page under it, and a push upwards puts it away.
final class DropTests: XCTestCase {
    @MainActor func testDrop() {
        let app = XCUIApplication()
        app.launchEnvironment = ["ONYX_TALK": "look", "ONYX_BROWSE": "page-ask"]
        app.launch()
        let yes = app.buttons["Approve once"]
        XCTAssertTrue(yes.waitForExistence(timeout: 30))
        let address = app.textFields.allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(address); address?.tap()
        XCTAssertTrue(app.buttons["Done writing"].waitForExistence(timeout: 4), "the page under it can be used")
        XCTAssertTrue(yes.isHittable)
        let card = app.staticTexts["Wants to run a command"]
        card.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: -4)))
        XCTAssertTrue(yes.waitForNonExistence(timeout: 4), "pushed away")
    }
}
