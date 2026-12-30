// Puts the widgets on a simulator's Home Screen, against stub_pc.py. Pictures go to /tmp/onyxwidgets.
import XCTest

final class WidgetTests: XCTestCase {
    let app = XCUIApplication(), home = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/onyxwidgets", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/onyxwidgets/\(name).png"))
    }

    func launch() {
        app.launchEnvironment["HOME_AGENT_URL"] = "http://127.0.0.1:8899"
        app.launch()
        let code = app.secureTextFields.firstMatch
        if code.waitForExistence(timeout: 8) { code.tap(); code.typeText("made-up-code"); app.buttons["Continue"].tap() }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20), "chat screen")
        sleep(4)
    }

    /// Adds one size from the gallery. `page` counts swipes from the first page.
    func add(_ page: Int) {
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.72)).press(forDuration: 2)
        let edit = home.buttons["Edit"]
        if edit.waitForExistence(timeout: 4) { edit.tap() }
        let add = home.buttons["Add Widget"].exists ? home.buttons["Add Widget"] : home.collectionViews.buttons["Add Widget"]
        guard add.waitForExistence(timeout: 5) else { shot("problem-edit"); return XCTFail("no Add Widget") }
        add.tap()
        let search = home.searchFields.firstMatch
        guard search.waitForExistence(timeout: 8) else { shot("problem-search"); return XCTFail("no search") }
        search.tap(); search.typeText("Onyx")
        sleep(2)
        let row = home.cells.containing(NSPredicate(format: "label CONTAINS 'Onyx'")).firstMatch
        if row.exists { row.tap() } else { home.staticTexts["Onyx"].firstMatch.tap() }
        sleep(3)
        for _ in 0..<page { home.swipeLeft(); sleep(1) }
        shot("gallery-\(page)")
        let place = home.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).allElementsBoundByIndex.last
        place?.tap()
        sleep(2)
        if home.buttons["Done"].exists { home.buttons["Done"].tap() } else { XCUIDevice.shared.press(.home) }
        sleep(3)
    }

    func testAdd() {
        launch()
        shot("app")
        XCUIDevice.shared.press(.home)
        sleep(2)
        add(0); add(1); add(2)
        sleep(6)
        shot("home")
    }

    func pc(_ path: String) -> String {
        let done = expectation(description: path)
        var text = ""
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:8899/" + path)!) { data, _, _ in text = String(decoding: data ?? Data(), as: UTF8.self); done.fulfill() }.resume()
        wait(for: [done], timeout: 10)
        return text
    }

    func goHome() { XCUIDevice.shared.press(.home); sleep(1); XCUIDevice.shared.press(.home); sleep(2) }

    /// The buttons and links, with the app closed first, so links have to wait for the PC.
    func testUse() {
        continueAfterFailure = true
        _ = pc("set/busy")
        launch(); goHome(); home.swipeLeft(); sleep(4)
        shot("before")  // what is inside a widget is not in the element tree, so these are places on the large one from testAdd
        home.coordinate(withNormalizedOffset: .init(dx: 0.854, dy: 0.2836)).tap()
        sleep(8)
        let log = pc("log")
        XCTAssertTrue(log.contains("\"op\": \"stop\", \"threadId\": \"a\"") || log.contains("\"threadId\": \"a\", \"op\": \"stop\""), "the PC was told to stop: " + log)
        shot("stopped")
        for (sign, x) in [("images", 0.764), ("new", 0.236), ("talk", 0.5)] {
            if sign == "new" { app.terminate(); sleep(1) }  // the link has to wait for the connection
            home.coordinate(withNormalizedOffset: .init(dx: x, dy: 0.18)).tap()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), sign + " opens the app")
            sleep(5)
            shot("open-" + sign)
            XCUIDevice.shared.press(.home); sleep(2)
        }
    }
    /// What the widgets say when the PC does not answer, or signs them out. A new color makes the app refresh them.
    func testTrouble() {
        continueAfterFailure = true
        _ = pc("set/busy"); launch(); app.terminate()
        for (state, color) in [("off", "blue"), ("out", "green"), ("busy", "mono")] {
            _ = pc("set/" + state)
            sleep(16)  // numbers younger than 15 seconds count as fresh
            app.launchArguments = ["-theme", color]
            app.launch(); sleep(5); goHome(); home.swipeLeft(); sleep(12)
            shot("trouble-" + state)
        }
    }

    /// Every widget shows the same after a stop.
    func testStop() {
        _ = pc("set/busy"); launch(); goHome(); home.swipeLeft(); sleep(8)
        shot("stop-0")
        home.coordinate(withNormalizedOffset: .init(dx: 0.854, dy: 0.2836)).tap()
        for (wait, name) in [(5, "stop-5"), (5, "stop-10"), (10, "stop-20")] { sleep(UInt32(wait)); shot(name) }
        XCTAssertTrue(pc("log").contains("\"stop\""), "the PC was told to stop")
    }
    /// Tinted and clear Home Screens.
    func testLooks() {
        continueAfterFailure = true
        goHome()
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.72)).press(forDuration: 2)
        sleep(1); home.swipeLeft(); sleep(2)
        home.buttons["Edit"].tap()
        sleep(1)
        home.buttons["Customize"].firstMatch.tap()
        sleep(2)
        shot("look-menu")
        for name in ["Clear", "Tinted", "Dark", "Default"] {
            let choice = home.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            if choice.exists { choice.tap(); sleep(3); shot("look-" + name.lowercased()) } else { print("NO CHOICE " + name) }
        }
        print("TREE " + home.debugDescription.suffix(9000))
        XCUIDevice.shared.press(.home)
    }

    func testControls() {
        continueAfterFailure = true
        goHome()
        home.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.005)).press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.6)))
        sleep(2)
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.93)).press(forDuration: 2)
        sleep(1)
        shot("cc-edit")
        let add = home.buttons["Add a Control"]
        guard add.waitForExistence(timeout: 5) else { print("TREE " + home.debugDescription.suffix(9000)); return XCTFail("no Add a Control") }
        add.tap()
        let search = home.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6)); search.tap(); search.typeText("Onyx")
        sleep(3)
        shot("cc-gallery")
        goHome()
    }

    /// Lock Screen widgets while "Show what it says" is off.
    func testLock() {
        continueAfterFailure = true
        app.launchArguments = ["-alertDetails", "NO"]
        _ = pc("set/busy"); launch(); goHome()
        let device = XCUIDevice.shared, board = XCUIApplication(bundleIdentifier: "com.apple.PosterBoard")
        device.perform(NSSelectorFromString("pressLockButton")); sleep(2)
        device.press(.home); sleep(2)
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 2.5); sleep(3)
        home.buttons["Customize"].firstMatch.tap(); sleep(3)
        let place = board.buttons["grouped-widgets-reticle-view"].firstMatch
        if place.waitForExistence(timeout: 5) { place.tap() }
        sleep(4)
        shot("lock-widgets")
        for _ in 0..<4 {
            let row = board.descendants(matching: .any).matching(NSPredicate(format: "label == 'Onyx'")).firstMatch
            if row.exists, row.isHittable { row.tap(); sleep(3); break }
            board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.9)).press(forDuration: 0.05, thenDragTo: board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.6))); sleep(1)
        }
        shot("lock-onyx")
        print("BOARD " + board.debugDescription.suffix(15000))
        for name in ["Current chat", "Context", "New chat"] {
            let one = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            if one.exists, one.isHittable { one.tap(); sleep(2) } else { print("NO CHOICE " + name) }
        }
        shot("lock-added")
        for _ in 0..<2 { let close = board.buttons["Close"].firstMatch; if close.exists, close.isHittable { close.tap(); sleep(1) } }
        let done = home.buttons["Done"].firstMatch.exists ? home.buttons["Done"].firstMatch : board.buttons["Done"].firstMatch
        if done.exists { done.tap(); sleep(3) }
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.45)).tap(); sleep(4)
        device.perform(NSSelectorFromString("pressLockButton")); sleep(2); device.press(.home); sleep(4)
        shot("lock-final")
        goHome()
    }
    func testAsk() {
        continueAfterFailure = true
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        sleep(5)
        shot("shortcuts")
        for name in ["Continue", "BackButton", "Onyx"] { let b = shortcuts.descendants(matching: .any)[name].firstMatch; if b.exists, b.isHittable { b.tap(); sleep(2) } }
        shot("shortcuts-onyx")
        let ask = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Ask Onyx'")).firstMatch
        if ask.exists {
            ask.tap(); sleep(4); shot("ask-question")
            let box = home.textFields.firstMatch.exists ? home.textFields.firstMatch : home.textViews.firstMatch
            if box.exists { box.tap(); box.typeText("What is the answer?"); home.buttons["Done"].firstMatch.tap(); sleep(8); shot("ask-answer") }
        }
        if shortcuts.buttons["OK"].exists { shortcuts.buttons["OK"].tap(); sleep(1) }
        shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label == 'Stop'")).firstMatch.tap(); sleep(6)
        shot("ask-stop")
        print("LOG " + pc("log").suffix(400))
    }

    /// The menu in which you choose what a widget shows.
    func testChoose() {
        continueAfterFailure = true
        _ = pc("set/idle"); launch(); goHome(); home.swipeLeft(); sleep(1)
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.65)).press(forDuration: 1.5)
        let edit = home.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Edit Widget'")).firstMatch
        guard edit.waitForExistence(timeout: 5) else { shot("problem-choose"); return XCTFail("no Edit Widget") }
        edit.tap(); sleep(12)
        shot("choose")
        let show = home.buttons.matching(NSPredicate(format: "label CONTAINS 'Automatic'")).firstMatch
        if show.exists { show.tap(); sleep(2); shot("choose-list") }
        let context = home.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Context'")).firstMatch
        if context.exists { context.tap(); sleep(1) } else { print("CHOOSE " + home.debugDescription.suffix(6000)) }
        goHome(); home.swipeLeft(); sleep(6)
        shot("choose-done")
        _ = pc("set/busy")
    }
}