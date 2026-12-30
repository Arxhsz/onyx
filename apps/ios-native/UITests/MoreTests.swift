// The new abilities: skills, apps, scheduled tasks, changed files, chips, and talking.
import XCTest

final class MoreTests: XCTestCase {
    let app = XCUIApplication()

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    override func setUp() {
        continueAfterFailure = true
        app.launchEnvironment["HOME_AGENT_URL"] = "http://localhost:8797"
        app.launch()
        if app.buttons["Continue"].waitForExistence(timeout: 5) {
            app.secureTextFields.firstMatch.tap()
            app.secureTextFields.firstMatch.typeText("local-test-only-1")
            app.buttons["Continue"].tap()
        }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        sleep(1)
    }

    func button(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }

    func command(_ text: String) {
        let box = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Ask anything'")).firstMatch
        box.tap(); box.typeText("/" + text)
        app.buttons["Send"].tap(); sleep(2)
    }

    func testPages() {
        app.buttons["Attach"].tap(); sleep(1); shot("M1-menu")
        app.buttons["Use a skill"].tap(); sleep(2); shot("M2-skills")
        XCTAssertTrue(app.navigationBars["Skills"].exists)
        for _ in 0..<5 where !button("deep-research").isHittable { app.swipeUp() }
        button("deep-research").tap(); sleep(2); shot("M3-skill")
        app.buttons["Use in this chat"].tap(); sleep(1); shot("M4-chip")
        XCTAssertTrue(app.buttons["Remove deep-research"].exists)
        app.buttons["Remove deep-research"].tap()
        command("apps"); shot("M5-apps")
        XCTAssertTrue(app.navigationBars["Apps"].exists)
        for _ in 0..<8 where !button("Gmail").isHittable { app.swipeUp() }
        button("Gmail").tap(); sleep(1); shot("M6-gmail")
        app.navigationBars.buttons.firstMatch.tap(); sleep(1)
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); sleep(1)
        command("scheduled"); shot("M7-tasks")
        XCTAssertTrue(app.navigationBars["Scheduled"].exists)
        button("New task").tap(); sleep(1); shot("M8-task")
    }

    func testChanged() {
        for n in 0..<5 where !app.buttons["Changes"].exists {  // several chats have this name, not all of them changed files
            app.buttons["Chats"].tap()
            let chat = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'burst'")).element(boundBy: n)
            XCTAssertTrue(chat.waitForExistence(timeout: 8)); chat.tap(); sleep(3)
            app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap(); sleep(1)
        }
        shot("M9-changed")
        app.buttons["Changes"].firstMatch.tap(); sleep(2); shot("N1-diff")
        app.buttons["Done"].tap(); sleep(1)
        app.buttons["Undo"].firstMatch.tap(); sleep(2); shot("N2-undo")
        app.buttons["Cancel"].tap()
    }

    func testTalk() {
        let watch = addUIInterruptionMonitor(withDescription: "microphone") { alert in
            for name in ["Allow", "OK"] where alert.buttons[name].exists { alert.buttons[name].tap(); return true }
            return false
        }
        defer { removeUIInterruptionMonitor(watch) }
        app.buttons["Talk hands-free"].tap(); sleep(2); app.swipeUp(); sleep(3); shot("N3-talk")
        if app.buttons["End talking"].exists { app.buttons["End talking"].tap() }
        sleep(1); shot("N4-after")
        XCTAssertTrue(app.buttons["Chats"].exists)
    }

    /// The chat that was open last has to be there again right after the start.
    func testStart() {
        for (n, name) in ["burst", "long chat"].enumerated() {
            app.buttons["Chats"].tap()
            let chat = button(name)
            XCTAssertTrue(chat.waitForExistence(timeout: 8)); chat.tap(); sleep(3)
            for turn in 0..<3 {
                app.terminate(); app.launch()
                XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20)); sleep(5)
                shot("P\(n)-\(turn)")
                let end = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'END '")).allElementsBoundByIndex.last
                XCTAssertTrue(end?.isHittable == true, "\(name) shows its end after start \(turn)")
            }
        }
    }

    /// Away and back again, at the end and after a way up.
    func testReturn() {
        app.buttons["Chats"].tap()
        let chat = button("long chat")
        XCTAssertTrue(chat.waitForExistence(timeout: 8)); chat.tap(); sleep(3)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap(); sleep(1)
        for turn in 0..<3 {
            if turn == 2 { app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); sleep(1); shot("Q2-before") }
            XCUIDevice.shared.press(.home); sleep(4); app.activate(); sleep(3)
            shot("Q\(turn)-back")
        }
    }
}
