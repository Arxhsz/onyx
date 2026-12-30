import XCTest

/// A tap on a note opens all of it in a roomy editor, and Save closes it.
final class NoteTests: XCTestCase {
    @MainActor func testNote() throws {
        let app = XCUIApplication()
        app.launchEnvironment = ["ONYX_TALK": "look", "ONYX_BROWSE": "memory"]
        app.launch()
        let note = app.buttons.containing(NSPredicate(format: "label CONTAINS 'small tea shop'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 14))
        note.tap()
        let box = app.textViews.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(box.frame.height, 200)
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        box.typeText(" Thanks.")
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/note.png"))
        app.buttons["Save"].tap()
        XCTAssertTrue(box.waitForNonExistence(timeout: 5))
    }
}
