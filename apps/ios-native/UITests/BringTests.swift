import XCTest

/// Bringing passwords in: the button opens Apple's own export page in Settings.
final class BringTests: XCTestCase {
    @MainActor func testBring() throws {
        let app = XCUIApplication()
        app.launchEnvironment = ["ONYX_TALK": "look", "ONYX_BROWSE": "vault", "ONYX_DOOR": "bring"]
        app.launch()
        let button = app.buttons["Export from this iPhone"]
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/bring1.png"))
        button.tap()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences").wait(for: .runningForeground, timeout: 8)
        sleep(2)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/bring2.png"))
        // the simulator has no such page; then the app says where it is
        XCTAssertTrue(settings || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Go to Settings'")).firstMatch.exists)
    }
}
