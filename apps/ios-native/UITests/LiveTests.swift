import XCTest

/// Against the throwaway test server of the PC: opening the browser and signing in, with a real window behind it.
final class LiveTests: XCTestCase {
    let app = XCUIApplication()

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    private func enter() {
        app.launchEnvironment["HOME_AGENT_URL"] = "http://localhost:18811"
        app.launch()
        let code = app.secureTextFields.firstMatch
        if !code.waitForExistence(timeout: 12), !app.buttons["Chats"].exists { app.terminate(); app.launch() }  // the first start after an install is slow
        if code.waitForExistence(timeout: 8) { code.tap(); code.typeText("local-test-only-1"); app.buttons["Continue"].tap() }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        app.buttons["Chats"].tap()
        let chat = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'boat'")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10)); chat.tap(); sleep(2)
        app.coordinate(withNormalizedOffset: .init(dx: 0.97, dy: 0.5)).tap(); sleep(1); shot("L0-chat")
    }

    private func signIn(_ name: String) {
        let sign = app.buttons.matching(NSPredicate(format: "label == 'Sign in'")).allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(sign); sign?.tap()
        sleep(1); shot("\(name)-menu")
        // the page may have a button of the same name further down, so only the one of the open menu counts
        let here = app.buttons.matching(NSPredicate(format: "label == 'Sign in on this iPhone'")).allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
        XCTAssertNotNil(here); here?.tap()
        for n in 1...4 { sleep(2); shot("\(name)-after\(n * 2)") }
        XCTAssertTrue(app.buttons["Done"].exists, "still open after 8 s")
        XCTAssertTrue(app.descendants(matching: .any)["The sign-in window. Tap where you want to tap in it."].exists, "with its picture")
        app.buttons["Done"].firstMatch.tap(); sleep(3); shot("\(name)-back")
    }

    func testBrowser() {
        continueAfterFailure = true
        enter()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Browser'")).firstMatch.tap(); sleep(1); shot("L1-open1"); sleep(4); shot("L1-open5")
        XCTAssertTrue(app.buttons["Sign-ins"].exists, "the browser stays open")
        app.buttons["Sign-ins"].firstMatch.tap(); sleep(2)
        signIn("L2")
    }

    func testPasswords() {
        continueAfterFailure = true
        enter()
        let box = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields["Ask anything"]
        box.tap(); box.typeText("/passwords"); sleep(1)
        app.buttons["Send"].firstMatch.tap(); sleep(3); shot("L3-page")
        app.buttons["Sign-ins"].firstMatch.tap(); sleep(2); shot("L3-list")
        signIn("L4")
    }

    /// Holding a chat in the list offers its project folder, which opens beside the chat.
    func testFolder() {
        continueAfterFailure = true
        enter()
        app.buttons["Chats"].tap(); sleep(1)
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'boat'")).allElementsBoundByIndex.first { $0.isHittable && $0.frame.minX < 60 && $0.frame.minY > 200 }
        XCTAssertNotNil(row); row?.press(forDuration: 1.2)
        let open = app.buttons["Open project folder"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5)); shot("L5-menu"); open.tap(); sleep(4); shot("L6-files")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'proj'")).firstMatch.exists, "the files of the chat's folder")
    }
}
