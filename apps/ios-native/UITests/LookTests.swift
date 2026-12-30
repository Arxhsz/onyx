// What a person sees: any reply readable, the way back down, red delete icons, and the vault that asks by itself.
import XCTest

final class LookTests: XCTestCase {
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

    func chat(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }

    func open(_ name: String) {
        app.buttons["Chats"].tap()
        XCTAssertTrue(chat(name).waitForExistence(timeout: 8))
        chat(name).tap()
        sleep(3)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()  // beside the list: closes it
        sleep(1)
    }

    func testReply() {
        open("odd chat")
        shot("K1-odd-bottom")
        app.swipeDown(); sleep(1); shot("K2-odd-middle")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); sleep(1); shot("K3-odd-top")
    }

    func testWayDown() {
        open("long chat")
        sleep(2); shot("K7-tall")
        let end = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'END 40'")).allElementsBoundByIndex.last ?? app.staticTexts["END 40"]
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        let place = end.frame
        for (n, swipes) in [14, 3, 9, 14, 6, 14].enumerated() {
            for _ in 0..<swipes { app.swipeDown(velocity: .fast) }
            shot("K4-\(n)-up")
            app.buttons["Scroll to latest"].tap()
            sleep(2)
            shot("K5-\(n)-down")
            XCTAssertTrue(end.exists, "the last words are there")
            if end.exists { XCTAssertEqual(end.frame.minY, place.minY, accuracy: 3, "exactly at the end, after \(swipes) swipes") }
        }
    }

    /// The simulator has no Face ID, so a test switch shows the page that a device with a vault gets.
    func testVault() {
        app.terminate(); app.launchEnvironment["ONYX_DOOR"] = "1"; app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        app.buttons["Chats"].tap(); sleep(1)
        app.buttons["Settings"].firstMatch.tap(); sleep(1)
        let row = app.buttons["Passwords, tokens and keys"]
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap(); sleep(2)
        shot("V6-door")
        let door = app.buttons["Unlock"].firstMatch
        XCTAssertTrue(door.exists)
        XCTAssertEqual(door.frame.midX, app.frame.midX, accuracy: 2, "in the middle")
    }

    func testTemporary() {
        app.buttons["Start a temporary chat"].tap(); usleep(700_000); shot("T0-typing"); sleep(3)
        shot("T1-new")
        app.buttons["Leave the temporary chat"].tap(); sleep(3); shot("T1-back")
        app.buttons["Start a temporary chat"].tap(); sleep(3)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Nothing here is saved'")).firstMatch.exists)
        let box = app.textFields["Ask anything"].exists ? app.textFields["Ask anything"] : app.textViews.firstMatch
        box.tap(); box.typeText("quick 3"); app.buttons["Send"].tap(); sleep(4)
        shot("T2-answer")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'END 3'")).firstMatch.exists)
        app.buttons["Chats"].tap(); sleep(2); shot("T3-list")
    }

    /// Copy, cut and paste in the message box, and the thinking line while its words change.
    func testPaste() {
        XCTAssertTrue(app.textFields["Ask anything"].firstMatch.waitForExistence(timeout: 20) || app.textViews.firstMatch.exists)
        let field = app.textFields.allElementsBoundByIndex.last ?? app.textViews.firstMatch  // its name goes when it holds words
        field.tap(); field.typeText("tide")
        field.doubleTap(); sleep(1); shot("P1-menu")
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 4), "Copy is offered")
        app.menuItems["Copy"].tap(); sleep(1)
        field.tap(); field.typeText(" and "); sleep(1)
        field.press(forDuration: 1.2); sleep(1); shot("P2-paste")
        XCTAssertTrue(app.menuItems["Paste"].waitForExistence(timeout: 4), "Paste is offered")
        app.menuItems["Paste"].tap(); sleep(1)
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        if allow.exists { allow.tap(); sleep(1) }
        shot("P3-pasted")
        XCTAssertTrue((field.value as? String ?? "").contains("and") && (field.value as? String ?? "").contains("tide"), "pasted: \(field.value ?? "")")
    }

    func testLoading() {
        func pick(_ name: String) { app.buttons.matching(NSPredicate(format: "label CONTAINS '(9B)' OR label CONTAINS '(35B)'")).firstMatch.tap(); sleep(1); app.buttons[name].firstMatch.tap() }
        pick("Coding (35B)"); sleep(2); shot("M1-loading")
        XCTAssertTrue(app.buttons["Loading the model"].exists)
        XCTAssertFalse(app.buttons["Loading the model"].isEnabled)
        sleep(9); shot("M2-ready")
        XCTAssertTrue(app.buttons["Send"].exists)
        pick("Chat (9B)"); sleep(10)
    }

    func testBrowser() {
        open("odd chat")
        app.buttons["Attach"].tap(); sleep(1); app.buttons["Browser"].tap(); sleep(2)
        app.segmentedControls.buttons["My pages"].tap()
        let place = app.textFields["Website address"]
        place.tap(); place.typeText("example.com\n"); sleep(4); shot("B1-mine")
        app.buttons["Show Onyx"].tap(); sleep(8); shot("B2-shared")
        XCTAssertTrue(app.buttons["Take over"].waitForExistence(timeout: 12), "the page is in the AI's browser, and the AI may use it")
        app.buttons["Done"].tap(); sleep(1); shot("B3-watch")
        XCTAssertTrue(app.buttons["Watch the browser"].exists)
    }

    /// The private box in the chat, once for a sign-in and once for a code. The computer that runs the tests asks for both.
    func testBox() {
        open("long chat")
        XCTAssertTrue(app.staticTexts["Sign in"].waitForExistence(timeout: 30)); sleep(1); shot("X1-signin"); sleep(3); shot("X1b-signin")
        app.buttons["Decline"].tap()
        XCTAssertTrue(app.staticTexts["Code needed"].waitForExistence(timeout: 20)); sleep(1); shot("X2-code")
        app.textFields["Code"].tap(); app.textFields["Code"].typeText("A1B2C3"); shot("X3-typed")
        app.buttons.matching(identifier: "Send").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertTrue(app.staticTexts["Code needed"].waitForNonExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Browser'")).firstMatch.tap(); sleep(3); shot("X4-browser")
        app.buttons["Done"].firstMatch.tap(); sleep(1)
        app.buttons["Chats"].tap(); sleep(1)
        XCTAssertFalse(app.buttons["Temporary chat"].exists)
        let gone = chat("burst please"); gone.press(forDuration: 1.2); sleep(1)
        app.buttons["Delete"].firstMatch.tap(); sleep(1); app.buttons["Delete"].firstMatch.tap(); shot("X5-deleting"); sleep(3); shot("X6-deleted")
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap(); sleep(1)
        app.buttons["New chat"].firstMatch.tap(); sleep(2); shot("X7-new")
    }

    func testDelete() {
        app.buttons["Chats"].tap()
        XCTAssertTrue(chat("odd chat").waitForExistence(timeout: 8))
        chat("odd chat").press(forDuration: 1.2)
        sleep(1)
        shot("K6-delete")
    }
}
