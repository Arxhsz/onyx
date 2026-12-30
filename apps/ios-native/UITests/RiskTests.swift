// The parts most likely to break: approvals, a lost connection, and alerts after leaving the app.
import XCTest

final class RiskTests: XCTestCase {
    let app = XCUIApplication()

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    override func setUp() {
        continueAfterFailure = false
        app.launchEnvironment["HOME_AGENT_URL"] = "http://localhost:8797"
        app.launch()
        if app.secureTextFields.firstMatch.waitForExistence(timeout: 4) {
            app.secureTextFields.firstMatch.tap()
            app.secureTextFields.firstMatch.typeText("local-test-only-1")
            app.buttons["Continue"].tap()
        }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        if app.buttons["codex-workspace"].firstMatch.waitForExistence(timeout: 5) {  // coding asks for a folder, chat does not
            app.buttons["codex-workspace"].firstMatch.tap()
            app.buttons["Start chat here"].tap()
        }
        sleep(3)
    }

    func say(_ text: String) {
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields["Ask anything"]
        field.tap()
        field.typeText(text)
        app.buttons["Send"].tap()
    }

    func testApproval() {
        say("Use the web_fetch tool on https://example.com and tell me its title.")
        XCTAssertTrue(app.buttons["Approve once"].waitForExistence(timeout: 60), "approval card")
        shot("20-approval")
        app.buttons["Approve once"].tap()
        XCTAssertTrue(app.buttons["Approve once"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Stop"].waitForNonExistence(timeout: 60), "finishes")
        shot("21-approved")
    }

    func testLostConnection() {
        FileManager.default.createFile(atPath: "/tmp/homeagent-cut", contents: nil)
        let note = app.staticTexts["Reconnecting to your PC…"]
        XCTAssertTrue(note.waitForExistence(timeout: 12), "says it is reconnecting")
        shot("22-lost")
        sleep(5)
        try? FileManager.default.removeItem(atPath: "/tmp/homeagent-cut")
        XCTAssertTrue(note.waitForNonExistence(timeout: 12), "comes back by itself")
        shot("23-back")
    }

    func testBackgroundAlert() {
        say("Write a story of about 120 words about a fox.")
        sleep(1)
        XCUIDevice.shared.press(.home)
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Reply ready'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "alert arrives while the app is in the background")
        shot("24-alert")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8), "tapping it opens the app")
        sleep(2)
        shot("25-opened")
        XCTAssertFalse(app.staticTexts["Reconnecting to your PC…"].exists, "no reconnecting after coming back")
    }
}
