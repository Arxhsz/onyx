import XCTest

/// Needs no server: there is one Live Activity for everything. Work begins, then voice typing, which goes on outside the app, and then the work shows again.
final class CardTests: XCTestCase {
    let app = XCUIApplication(), board = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    func testTyping() {
        app.launchEnvironment["ONYX_TALK"] = "type"
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "Please write to Anna that the boat is ready and that we can sail on Sunday if the wind stays like this and the harbour is open"
        app.launch()
        sleep(11); shot("C0-app")
        XCUIDevice.shared.press(.home); sleep(2); shot("C1-island")
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        sleep(1); shot("C2-open"); sleep(4); shot("C3-later")
        let keep = board.buttons["Finish voice typing"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5)); keep.tap()
        sleep(1); shot("C4-done"); sleep(7); shot("C5-work")
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2); sleep(1); shot("C6-work-open")
        XCUIDevice.shared.press(.home); app.activate(); sleep(2); shot("C7-back")
    }

    /// Beside the activity of another app only a small bubble is left. The other app is a copy of this one under another name (N/beside.sh).
    func testBeside() {
        let other = XCUIApplication(bundleIdentifier: "app.onyx.phone.two")
        let only = ProcessInfo.processInfo.environment["BESIDE"]?.split(separator: ",").map(String.init)
        for one in [other, app] { one.launch(); sleep(5); one.terminate() }  // the first start after an install is slow
        for (talk, name, age, agents) in [("clock", "long", "700", nil), ("clock", "cross", "583", nil), ("clock", "work", "5", nil), ("ready", "ready", "5", nil), ("clock", "hour", "3700", nil), ("clock", "agents", "5", "3"), ("1", "voice", "0", nil)] as [(String, String, String, String?)] where only?.contains(name) != false {
            other.launchEnvironment["ONYX_AGE"] = age; app.launchEnvironment["ONYX_AGE"] = age; app.launchEnvironment["ONYX_AGENTS"] = agents
            for one in [other, app] {
                one.launchEnvironment["ONYX_TALK"] = one == other && talk != "ready" ? "clock" : talk
                one.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "How did lighthouses work before electricity"
                one.launch(); sleep(9); XCUIDevice.shared.press(.home); sleep(2)
            }
            shot("B-\(name)"); sleep(4); shot("B-\(name)2")
            other.terminate(); app.terminate(); sleep(1)
        }
        app.launchEnvironment["ONYX_AGE"] = "700"; app.launchEnvironment["ONYX_TALK"] = "clock"; app.launch(); sleep(11); XCUIDevice.shared.press(.home); sleep(3); shot("B-alone")
    }

    /// The small island goes over a full hour by itself while the app is not on screen, and the big one shows everything at any age.
    func testClock() {
        app.launchEnvironment["ONYX_TALK"] = "clock"
        for age in (ProcessInfo.processInfo.environment["AGES"] ?? "40,3565").split(separator: ",") {
            app.launchEnvironment["ONYX_AGE"] = String(age)
            app.launch()
            sleep(10); XCUIDevice.shared.press(.home); sleep(2); shot("H\(age)-small")
            if age == "3565" { sleep(33); shot("H\(age)-later") }
            board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2); sleep(2); shot("H\(age)-open")
            XCUIDevice.shared.press(.home); app.terminate()
        }
    }

    /// The sub-agents of a chat stand on its card: small island, open island and Lock Screen, also with other work going on.
    func testAgents() {
        app.launchEnvironment["ONYX_TALK"] = "clock"
        app.launchEnvironment["ONYX_AGENTS"] = "2"
        app.launch(); sleep(9); shot("H0-app"); app.terminate()  // the first start after an install may still ask for things
        for age in ["40", "3700"] {
            app.launchEnvironment["ONYX_AGE"] = age
            app.launch()
            sleep(10); XCUIDevice.shared.press(.home); sleep(2); shot("H\(age)-small")
            board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2); sleep(2); shot("H\(age)-open")
            XCUIDevice.shared.press(.home); app.terminate()
        }
    }

    /// While the AI works, Send adds to the reply; holding it offers to wait for the end.
    func testHold() {
        app.launchEnvironment["ONYX_TALK"] = "look"
        app.launch(); sleep(9)
        let box = (app.textFields.allElementsBoundByIndex + app.textViews.allElementsBoundByIndex).last { $0.isHittable } ?? app.textFields.firstMatch  // not the search in the side menu
        XCTAssertTrue(box.waitForExistence(timeout: 5)); box.tap(); box.typeText("and shorter")
        let send = app.buttons["Add to the reply"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5)); shot("K0-box"); send.press(forDuration: 1); sleep(1); shot("K1-held")
        XCTAssertTrue(app.buttons["Send when the reply is done"].exists)
    }

    /// "Sign in on this iPhone" shows the window over the list, and Done leads back.
    func testSignIn() { signIn("sign") }
    /// The same while the page of the AI comes and goes behind it.
    func testSignInKept() { signIn("sign,vanish") }

    private func signIn(_ look: String) {
        app.launchEnvironment["ONYX_TALK"] = "look"
        app.launchEnvironment["ONYX_BROWSE"] = look
        app.launch()
        if !app.staticTexts["Sign-ins"].waitForExistence(timeout: 14) { app.terminate(); app.launch() }  // the first start after an install is slow
        XCTAssertTrue(app.staticTexts["Sign-ins"].waitForExistence(timeout: 14)); sleep(1)
        app.staticTexts["Sign-ins"].swipeUp(); sleep(1); shot("K1b-list")
        let sign = app.buttons.matching(NSPredicate(format: "label == 'Sign in'")).allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(sign); sign?.tap(); sleep(1); shot("K2-choice")
        let here = app.buttons["Sign in on this iPhone"].firstMatch
        XCTAssertTrue(here.waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["Sign in on the PC"].exists); here.tap()
        let box = app.textFields["Type into the window"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5)); box.tap(); box.typeText("anna"); sleep(4); shot("K3-window")
        XCTAssertTrue(app.buttons["Type it into the window"].exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(box.waitForNonExistence(timeout: 5)); sleep(1); shot("K4-back")
    }

    func testPaste() {
        app.launchEnvironment["ONYX_TALK"] = "look"
        app.launchEnvironment["ONYX_PASTE"] = "1"
        app.launch()
        sleep(9); shot("P0-closed")
        let show = app.buttons["Show pasted text"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5)); show.tap(); sleep(1); shot("P1-open")
        app.buttons["Hide pasted text"].firstMatch.tap(); sleep(1); shot("P2-hidden")
        XCTAssertFalse(app.buttons["Hide pasted text"].exists)
    }
}
