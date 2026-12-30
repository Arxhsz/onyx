// Live Activities for chats that another device started. The test itself plays the other device.
import XCTest

final class OthersTests: XCTestCase {
    let app = XCUIApplication()
    let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let server = "localhost:8797"
    var last = ""  // the chat made elsewhere

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    override func setUp() {
        continueAfterFailure = true
        app.launchEnvironment["HOME_AGENT_URL"] = "http://" + server
        app.launchEnvironment["ONYX_CLEAR_ALERTS"] = "1"
        app.launchArguments = ["-followAllChats", name.contains("Follow") ? "YES" : "NO"]
        app.launch()
        if app.secureTextFields.firstMatch.waitForExistence(timeout: 5) {
            app.secureTextFields.firstMatch.tap()
            app.secureTextFields.firstMatch.typeText("local-test-only-1")
            app.buttons["Continue"].tap()
        }
        if !app.buttons["Chats"].waitForExistence(timeout: 15) { shot("S-stuck"); app.terminate(); app.launch() }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        sleep(2)
    }

    /// Another device signs in, makes a chat and sends a message in it.
    func elsewhere(_ text: String, mode: String = "safe") -> URLSessionWebSocketTask {
        let ready = expectation(description: "sent from the other device")
        var login = URLRequest(url: URL(string: "http://\(server)/login")!)
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = Data(#"{"passcode":"local-test-only-1"}"#.utf8)
        let setup = URLSessionConfiguration.ephemeral
        setup.httpShouldSetCookies = false
        let session = URLSession(configuration: setup)
        var socket: URLSessionWebSocketTask!
        session.dataTask(with: login) { _, reply, _ in
            var join = URLRequest(url: URL(string: "ws://\(self.server)/ws")!)
            let cookie = (reply as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie") ?? ""
            join.setValue(String(cookie.prefix { $0 != ";" }), forHTTPHeaderField: "Cookie")
            socket = session.webSocketTask(with: join)
            socket.maximumMessageSize = 1 << 26
            socket.resume()
            func put(_ message: [String: Any]) { socket.send(.string(String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self))) { _ in } }
            var sent = false
            func listen() {
                socket.receive { result in
                    guard case .success(.string(let raw)) = result else { return }
                    if !sent, let m = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], m["type"] as? String == "thread", let id = (m["thread"] as? [String: Any])?["id"] as? String {
                        sent = true
                        self.last = id
                        put(["op": "send", "threadId": id, "text": text, "mode": mode])
                        ready.fulfill()
                    }
                    listen()
                }
            }
            listen()
            put(["op": "new"])
        }.resume()
        wait(for: [ready], timeout: 20)
        return socket
    }

    func stop(_ socket: URLSessionWebSocketTask) {
        let done = expectation(description: "stopped")
        socket.send(.string("{\"op\":\"stop\",\"threadId\":\"\(last)\"}")) { _ in done.fulfill() }
        wait(for: [done], timeout: 5)
        sleep(4)
        socket.cancel()
    }

    func home() { XCUIDevice.shared.press(.home); sleep(4) }

    func island(_ picture: String) {
        for name in ["Allow", "OK"] where board.buttons[name].firstMatch.exists { board.buttons[name].firstMatch.tap() }
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.5)
        sleep(2)
        shot(picture)
    }

    func close() { board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.8)).tap(); sleep(1) }

    func box() -> XCUIElement { (app.textViews.allElementsBoundByIndex + app.textFields.allElementsBoundByIndex).first { $0.isHittable } ?? app.textFields.firstMatch }

    func says(_ words: String) -> Bool { board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.waitForExistence(timeout: 3) }

    func testOpen() {
        let other = elsewhere("short job alpha")
        sleep(4)
        for name in ["Allow", "OK"] where board.buttons[name].firstMatch.exists { board.buttons[name].firstMatch.tap() }
        home()
        shot("L0-small-1"); sleep(1); shot("L0-small-2"); sleep(1); shot("L0-small-3")
        island("L1-open")
        for n in 1...8 { usleep(150_000); shot("L1-moves-\(n)") }
        XCTAssertTrue(says("short job alpha"), "a chat from another device has a card")
        close()
        sleep(24)
        shot("L2-ended")
        island("L3-after")
        XCTAssertFalse(board.buttons["Stop"].exists, "the card is gone after the reply")
        other.cancel()
    }

    /// The clock after an hour, in the small island, the open one and on the Lock Screen's card.
    /// Long texts and commands come in: the chat stays at its end by itself, and the button is not needed.
    func testBurst() {
        let other = elsewhere("burst please", mode: "full")
        app.buttons["Chats"].tap()
        let chat = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'burst please'")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5)); chat.tap(); sleep(1)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()
        for n in 1...6 { XCTAssertFalse(app.buttons["Scroll to latest"].exists, "still at the end, look \(n)"); shot("B\(n)"); sleep(1) }
        let end = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'END BURST'")).allElementsBoundByIndex.last ?? app.staticTexts["END BURST"]
        XCTAssertTrue(end.waitForExistence(timeout: 15)); sleep(1); shot("B7")
        for _ in 0..<3 { app.swipeDown() }
        XCTAssertTrue(app.buttons["Scroll to latest"].waitForExistence(timeout: 3), "a finger still scrolls away"); shot("B8")
        app.buttons["Scroll to latest"].tap(); sleep(2); shot("B9")
        XCTAssertFalse(app.buttons["Scroll to latest"].exists, "back at the end")
        other.cancel()
    }

    /// The card while the app is away: words that change and shine by themselves, and a little of what the AI is thinking.
    func testThoughts() {
        app.terminate()
        let other = elsewhere("thinking out loud")  // it is not even opened here
        sleep(25); app.launch(); sleep(6)  // the clock must show more than half a minute
        home(); sleep(4); island("T1-open")
        XCTAssertTrue(says("sensor"), "the card shows some of the thinking")
        sleep(7); shot("T2-open")  // iOS folds it up by itself
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")); sleep(2)
        XCUIDevice.shared.press(.home); sleep(3); for n in 1...6 { shot("T4-lock-\(n)"); usleep(1_200_000) }
        close(); app.activate(); sleep(2); shot("T3-back")
        other.cancel()
    }

    /// While it works: one message joins the reply, others wait, and can be taken back or changed.
    func testQueue() {
                app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }?.tap(); sleep(3)
        box().tap(); box().typeText("thinking out loud"); app.buttons["Send"].tap(); sleep(3)
        box().tap(); box().typeText("quick one for later"); shot("Q1-typed")
        app.buttons["Queue"].tap(); sleep(1); box().typeText("short second one"); app.buttons["Queue"].tap(); sleep(1); shot("Q2-waits")
        XCTAssertTrue(app.staticTexts["quick one for later"].exists); XCTAssertTrue(app.staticTexts["short second one"].exists)
        app.buttons.matching(identifier: "Edit").firstMatch.tap(); sleep(1); shot("Q3-edit")
        XCTAssertEqual(box().value as? String, "quick one for later")
        box().typeText(" today"); app.buttons["Queue"].tap(); sleep(1)
        app.buttons.matching(identifier: "Cancel").firstMatch.tap(); sleep(1); shot("Q4-cancelled")
        XCTAssertFalse(app.staticTexts["short second one"].exists); XCTAssertTrue(app.staticTexts["quick one for later today"].exists)
        app.buttons["Stop"].tap(); sleep(2); shot("Q5-held")
        XCTAssertTrue(app.staticTexts["On hold, because the reply was stopped"].exists)
        app.buttons["Send now"].tap(); sleep(3); shot("Q6-sent")
        XCTAssertFalse(app.staticTexts["Queued, sent when the reply is done"].exists)
    }

    /// Back to the older version of a message and forth again, then a little scrolling: the chat stays near its end.
    func testVersions() {
        app.buttons["Chats"].tap()
        let chat = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'quick changed'")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5)); chat.tap(); sleep(1)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap(); sleep(1)
        for round in 1...3 {
            for name in ["Earlier version", "Later version"] {
                let step = app.buttons[name].firstMatch
                for _ in 0..<25 where !step.exists || !step.isHittable { app.swipeDown() }
                step.tap(); sleep(2); shot("V\(round)-\(name.prefix(1))-open")
                XCTAssertFalse(app.buttons["Scroll to latest"].exists, "opens at its end, \(name) \(round)")
                let from = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(.init(dx: 0, dy: 150)), withVelocity: .slow, thenHoldForDuration: 0.2); sleep(1)
                shot("V\(round)-\(name.prefix(1))-moved")
                let end = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'END'")).allElementsBoundByIndex.last
                XCTAssertTrue(end?.isHittable ?? false || (end?.frame.minY ?? 9999) < app.frame.height + 250, "still near the end, \(name) \(round)")
            }
        }
    }

    /// Leaving a long chat and coming back shows its last words again.
    func testBack() {
        let other = elsewhere("burst please", mode: "full")
        app.buttons["Chats"].tap()
        let chat = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'burst please'")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5)); chat.tap(); sleep(1)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()
        for n in 1...4 {
            home(); if n == 3 { sleep(12) }; app.activate(); sleep(2); shot("K\(n)")
            XCTAssertFalse(app.buttons["Scroll to latest"].exists, "still at the end, return \(n)")
        }
        let end = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'END BURST'")).allElementsBoundByIndex.last
        XCTAssertTrue(end?.isHittable == true, "the last words are on the screen"); shot("K5")
        other.cancel()
    }

    func testLong() {
        app.terminate(); app.launchEnvironment["ONYX_AGE"] = "36500"; app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20)); sleep(2)
        let other = elsewhere("short job with a rather long name that has to be cut")
        sleep(4)
        home(); for n in 1...4 { shot("L7-hour-small-\(n)"); usleep(5_300_000) }; island("L7-hour"); close()
        let top = board.coordinate(withNormalizedOffset: .init(dx: 0.2, dy: 0))
        top.press(forDuration: 0.1, thenDragTo: board.coordinate(withNormalizedOffset: .init(dx: 0.2, dy: 0.8))); sleep(2)
        for name in ["Allow", "Always Allow"] where board.buttons[name].firstMatch.waitForExistence(timeout: 2) { board.buttons[name].firstMatch.tap(); sleep(1) }
        shot("L7-lock")
        other.cancel()
    }

    func testReturn() {
        home()
        let other = elsewhere("short job beta")
        sleep(3)
        app.activate()
        sleep(3)
        home()
        island("L4-return")
        XCTAssertTrue(says("short job beta"), "opening the app gives a running chat its card")
        other.cancel()
    }

    func testFollow() {
        sleep(2)
        home()
        island("L5-ready")
        XCTAssertTrue(says("Ready"), "a card waits")
        close()
        sleep(32)  // longer than iOS lets an app live that does not stay awake
        let other = elsewhere("short job gamma")
        sleep(6)
        island("L6-follow")
        XCTAssertTrue(says("short job gamma"), "the waiting card shows the chat")
        close()
        sleep(22)
        island("L7-ready-again")
        XCTAssertTrue(says("Ready"), "and waits for the next one")
        other.cancel()
    }

    /// What was saved to memory stands under the message it came from, not at the end of the chat.
    func testSaved() {
        app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }?.tap(); sleep(3)
        let fact = "I like tea \(Int(Date.now.timeIntervalSince1970))"
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to memory' AND label CONTAINS %@", fact)).firstMatch
        let first = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Paragraph 0 of answer 8.'")).firstMatch
        box().tap(); box().typeText("quick 8. Add to your memory that " + fact); app.buttons["Send"].tap()
        XCTAssertTrue(line.waitForExistence(timeout: 10)); XCTAssertTrue(first.waitForExistence(timeout: 10)); sleep(2); shot("V1-saved")
        XCTAssertLessThan(line.frame.maxY, first.frame.minY, "above the answer")
        box().tap(); box().typeText("quick 4"); app.buttons["Send"].tap(); sleep(5); shot("V2-later")
        XCTAssertFalse(line.exists && line.isHittable && line.frame.minY > 500, "it moved up with the chat")
        app.swipeDown(); app.swipeDown(); sleep(1); shot("V3-up")
        XCTAssertTrue(line.waitForExistence(timeout: 3))
        app.buttons["Undo remembering"].firstMatch.tap(); XCTAssertTrue(line.waitForNonExistence(timeout: 5))
    }

    func testHelper() {
        let other = elsewhere("start a helper")
        sleep(7)
        home()
        island("L8-helper")
        XCTAssertTrue(says("start a helper"))
        XCTAssertFalse(says("lonely"), "a helper has no card of its own")
        stop(other)
    }
}