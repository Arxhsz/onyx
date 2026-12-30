// Drives the app in the simulator against a throwaway test server, saving pictures to /tmp/homeagent.
import XCTest

final class DriveTests: XCTestCase {
    let app = XCUIApplication()

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    func testDrive() throws {
        continueAfterFailure = true
        app.launchEnvironment["HOME_AGENT_URL"] = "http://localhost:8797"
        app.launch()
        addUIInterruptionMonitor(withDescription: "permission") { alert in
            for name in ["Allow", "OK"] where alert.buttons[name].exists { alert.buttons[name].tap(); return true }
            return false
        }
        let passcode = app.secureTextFields.firstMatch
        if passcode.waitForExistence(timeout: 10) {
            shot("01-signin")
            passcode.tap()
            passcode.typeText("local-test-only-1")
            app.buttons["Continue"].tap()
        }
        let box = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields["Ask anything"]
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20), "chat screen")
        sleep(3)
        shot("02-welcome")

        // the list follows a slow drag: held halfway it is halfway out
        let from = app.coordinate(withNormalizedOffset: .init(dx: 0.1, dy: 0.45)), to = app.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.45))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        XCTAssertTrue(app.textFields["Search"].isHittable, "drag opens the list")
        shot("03-drawer")

        // picking a chat keeps the list open and changes the chat behind it
        let long = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'okay so now'")).firstMatch
        if long.waitForExistence(timeout: 5) {
            long.tap()
            sleep(8)
            XCTAssertTrue(app.textFields["Search"].isHittable, "list stays open")
            shot("04-picked")
        }
        to.press(forDuration: 0.05, thenDragTo: from, withVelocity: .default, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertFalse(app.textFields["Search"].isHittable, "drag closes the list")
        shot("05-longchat")
        app.swipeDown()
        app.swipeDown()
        sleep(1)
        shot("06-scrolled")

        app.buttons["Stats"].tap()
        sleep(5)
        shot("07-stats")
        app.buttons["Done"].tap()
        sleep(1)
        app.buttons["Chats"].tap()
        sleep(1)
        app.buttons["Settings"].tap()
        sleep(1)
        app.buttons["Purple"].tap()
        sleep(1)
        shot("08-appearance")
        app.buttons["Mono"].tap()
        app.buttons["Done"].tap()
        sleep(1)

        // a new chat, slash commands and a real reply
        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chat (9B)'")).firstMatch
        if menu.exists {
            menu.tap()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Coding (35B)'")).firstMatch.tap()
            sleep(3)
        }
        app.buttons["New chat"].firstMatch.tap()
        sleep(2)
        shot("09-folders")
        app.buttons["codex-workspace"].firstMatch.tap()
        sleep(1)
        app.buttons["Start chat here"].tap()
        sleep(4)
        app.buttons["Attach"].tap()
        sleep(1)
        shot("10-attach")
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2)).tap()
        sleep(1)
        let field = box.exists ? box : app.textViews.firstMatch
        field.tap()
        field.typeText("/per")
        sleep(1)
        shot("11-slash")
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH '/permissions full'")).firstMatch.tap()
        sleep(1)
        shot("12-fullpc")
        field.tap()
        field.typeText("/permissions folder")
        app.buttons["Send"].tap()
        field.tap()
        field.typeText("Reply with a heading, two bullets and a short python code block.")
        app.buttons["Send"].tap()
        sleep(4)
        shot("13-working")
        app.tap()  // lets the permission prompt be answered
        for _ in 0..<60 where app.buttons["Stop"].exists { sleep(2) }
        sleep(1)
        shot("14-reply")
    }
}
