// The iPad: the list beside the chat, the browser beside the chat, both directions, sheets, a keyboard, and the location switch.
import XCTest

final class PadTests: XCTestCase {
    let app = XCUIApplication()

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/P-\(name).png"))
    }

    override func setUp() {
        continueAfterFailure = true
        app.launchEnvironment["HOME_AGENT_URL"] = "http://localhost:18811"
        if let session = ProcessInfo.processInfo.environment["SESSION"] { app.launchEnvironment["HOME_AGENT_SESSION"] = session }
        app.launchArguments = ["-docked", "YES"]  // the test before this one may have folded the list
        app.launch()
        for _ in 0..<3 where app.buttons["Continue"].waitForExistence(timeout: 5) {
            shot("00-signin")
            let field = app.secureTextFields.firstMatch
            field.tap(); sleep(2)  // the first letters get lost while the keyboard is still coming
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String ?? "").count))  // a refused try stays in the box
            for letter in "local-test-only-1" { field.typeText(String(letter)) }
            print("PASS typed", (field.value as? String ?? "").count); shot("00-typed")
            app.buttons["Continue"].tap(); sleep(3)
        }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        sleep(2)
    }

    func chat(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch }

    func testPad() {
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(3)
        shot("01-landscape")
        let search = app.textFields["Search"]
        XCTAssertTrue(search.isHittable, "the list is there without a tap")
        if chat("boat").waitForExistence(timeout: 5) { chat("boat").tap(); sleep(3); shot("02-chat"); XCTAssertTrue(search.isHittable, "and stays") }
        app.buttons["Browser"].firstMatch.tap(); sleep(3); shot("03-browser")
        XCTAssertTrue(app.buttons["Attach"].isHittable, "the browser is beside the chat, not over it")
        app.buttons["Chats"].tap(); sleep(2); shot("04-folded")
        XCTAssertFalse(search.isHittable)
        XCUIDevice.shared.orientation = .portrait; sleep(3); shot("05-portrait-browser")
        app.buttons["Close"].firstMatch.tap(); sleep(2)
        app.buttons["Chats"].tap(); sleep(2); shot("06-portrait-list")
        XCTAssertTrue(search.isHittable)
        app.buttons["Images"].firstMatch.tap(); sleep(2); shot("07-images")
        chat("boat").tap(); sleep(3)
        app.buttons["Library"].firstMatch.tap(); sleep(3); shot("08-library"); app.buttons["Done"].tap(); sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
        app.buttons["Settings"].tap(); sleep(2); shot("09-settings")
        let share = app.switches.matching(NSPredicate(format: "label CONTAINS 'location'")).firstMatch
        for _ in 0..<8 where !share.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(share.isHittable)
        XCTAssertTrue(share.label.contains("iPad"), share.label)
        share.switches.firstMatch.tap(); sleep(2); shot("10-ask")
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        sleep(1); shot("11-location"); XCTAssertEqual(share.value as? String, "1")
        app.buttons["Done"].tap(); sleep(1)
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        box.tap(); box.typeText("WHEREAMI now"); app.buttons["Send"].tap(); sleep(9); shot("12-asked")
    }

    /// The iPhone stays as it was: the list slides over the chat, and the browser covers it.
    /// The page of the MCP servers: the list, one with its tools, one that needs a key, and adding one. The test server has Toy and Locked.
    func testCard() {
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        for _ in 0..<6 where !app.keyboards.firstMatch.exists { box.tap(); sleep(2) }
        box.typeText("ASKCARD make me a script"); app.buttons["Send"].tap()
        let rust = app.buttons["Rust"].firstMatch; XCTAssertTrue(rust.waitForExistence(timeout: 20), "the card comes"); sleep(1); shot("50-card")
        rust.tap()
        XCTAssertTrue(app.buttons["Desktop"].firstMatch.waitForExistence(timeout: 5), "the next question comes by itself"); sleep(1)
        let other = app.textFields["Other"].firstMatch; other.tap(); other.typeText("On the server"); sleep(1); shot("51-other")
        app.buttons["Submit"].firstMatch.tap()
        let yes = app.buttons["Yes, add tests"].firstMatch; XCTAssertTrue(yes.waitForExistence(timeout: 20), "answers as buttons"); sleep(1); shot("52-quick")
        yes.tap(); XCTAssertTrue(yes.waitForNonExistence(timeout: 5)); sleep(1); shot("53-sent")
    }

    /// A title writes itself, a search finds what was said, and a picture is there at once.
    func testTitles() {
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        for _ in 0..<6 where !app.keyboards.firstMatch.exists { box.tap(); sleep(2) }
        box.typeText("what goes with a marmalade fox"); app.buttons["Send"].tap()
        for n in 0..<9 { usleep(350_000); shot("60-title-\(n)") }
        XCTAssertTrue(app.staticTexts["Cooking With Crackers"].firstMatch.waitForExistence(timeout: 10), "the title comes")
        app.buttons["Attach"].firstMatch.tap(); app.buttons["Photos"].firstMatch.tap(); sleep(3); shot("61-photos")
        let photo = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).element(boundBy: 0)
        if photo.waitForExistence(timeout: 5) {
            photo.tap(); sleep(1); app.buttons["Add"].firstMatch.tap(); usleep(400_000); shot("62-going")
            XCTAssertTrue(app.buttons["Remove Picture"].firstMatch.waitForExistence(timeout: 5)); sleep(3); shot("63-there")
        } else { XCTFail("no photos page") }
    }

    func testFound() {
        let menu = app.buttons["Chats"].firstMatch; if menu.exists { menu.tap(); sleep(1) }
        let search = app.textFields["Search"].firstMatch; XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("marmalade"); sleep(3); shot("64-found")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'marmalade fox'")).firstMatch.exists || app.buttons.matching(NSPredicate(format: "label CONTAINS 'marmalade fox'")).firstMatch.exists, "where it was said")
    }

    /// Three chats get one name and numbers, then all go at once.
    func testSelect() {
        let menu = app.buttons["Chats"].firstMatch; if menu.exists { menu.tap(); sleep(1) }
        app.buttons["Select"].firstMatch.tap(); sleep(1); shot("65-select")
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cooking With Crackers'"))
        for n in 0..<3 { rows.element(boundBy: n).tap() }
        sleep(1); XCTAssertTrue(app.staticTexts["3 chats"].exists); shot("66-three")
        app.buttons["Rename"].firstMatch.tap(); sleep(1); app.alerts.textFields.firstMatch.typeText("Moon trip"); shot("67-name"); app.alerts.buttons["Rename"].tap(); sleep(2); shot("68-renamed")
        let trips = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Moon trip'"))
        XCTAssertEqual(trips.count, 3); XCTAssertTrue(app.staticTexts["Moon trip (2)"].exists || trips.matching(NSPredicate(format: "label CONTAINS '(2)'")).count == 1, "numbers")
        app.buttons["Select"].firstMatch.tap(); sleep(1); for n in 0..<3 { trips.element(boundBy: n).tap() }
        app.buttons["Delete"].firstMatch.tap(); sleep(1); shot("69-sure"); app.buttons.matching(identifier: "Delete").allElementsBoundByIndex.last!.tap(); sleep(3); shot("70-gone")
        XCTAssertEqual(trips.count, 0)
    }

    /// The box is empty once a message is sent, also when the keyboard still wants to correct the last word, and it follows what is said.
    func testBox() {
        app.terminate(); app.launchEnvironment["ONYX_KEYBOARD_REPEATS"] = "1"
        app.launch(); XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20)); sleep(2)
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        func words() -> String { let v = box.value as? String ?? ""; return v == "Ask anything" || v == "Listening…" ? "" : v }
        for (n, text) in ["tell me abuot teh", "ok"].enumerated() {
            box.tap(); sleep(1)
            for letter in text {
                let key = letter == " " ? app.keyboards.keys["space"] : app.keyboards.keys[String(letter)]
                let big = app.keyboards.keys[String(letter).uppercased()]
                if key.exists { key.tap() } else if big.exists { big.tap() } else { box.typeText(String(letter)) }
            }
            shot("80-typed\(n)"); print("BOX before", words())
            app.buttons.matching(NSPredicate(format: "label == 'Send' OR label == 'Add to the reply'")).firstMatch.tap()
            for wait in 0..<4 { print("BOX after \(wait)", words()); usleep(400_000) }
            shot("81-sent\(n)"); XCTAssertEqual(words(), "", "the box is empty")
            sleep(4)
        }
    }

    /// The tour and the page for the models, from the settings.
    func testHelp() {
        app.terminate(); app.launchArguments += ["-openPanel", "settings"]
        app.launch(); XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20)); sleep(1)
        if !app.buttons["Tour"].exists {
            app.buttons["Chats"].tap(); sleep(1)
            app.buttons["Settings"].firstMatch.tap(); sleep(2)
        }
        for _ in 0..<4 where !(app.buttons["Tour"].exists && app.buttons["Tour"].isHittable) { app.swipeUp(); usleep(600_000) }
        shot("84-settings")
        app.buttons["Tour"].tap(); sleep(1); shot("85-tour")
        for _ in 0..<6 { app.buttons["Next"].tap(); usleep(500_000) }
        shot("86-last"); app.buttons["Start"].tap(); sleep(1)
        app.buttons["Models and setup"].tap(); sleep(5); shot("87-setup")
        XCTAssertTrue(app.webViews.firstMatch.exists)
        app.buttons["Done"].firstMatch.tap()
    }

    /// Sent while its picture is still on its way: it stands in the chat, tries again when that is wanted, and goes out by itself.
    func testOutgoing() {
        app.terminate(); app.launchEnvironment["ONYX_PICTURE"] = "fails"
        app.launch(); XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Remove Picture"].waitForExistence(timeout: 12))
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        box.tap(); box.typeText("hello lighthouse")
        app.buttons.matching(NSPredicate(format: "label == 'Send' OR label == 'Add to the reply'")).firstMatch.tap(); sleep(1)
        XCTAssertFalse(app.buttons["Remove Picture"].exists, "it has left the box")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Uploading'")).firstMatch.exists)
        shot("88-going")
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 15)); shot("89-failed")
        app.buttons["Try again"].tap()
        let cancel = app.buttons["Cancel"]
        for _ in 0..<20 where cancel.exists { usleep(900_000) }
        sleep(1); XCTAssertFalse(cancel.exists, "it went out by itself"); XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "hello lighthouse")).firstMatch.exists, "it never leaves the screen"); sleep(5); shot("90-there")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "hello lighthouse")).firstMatch.exists, "and the chat has it")
    }

    /// A picture of the chat opens inside the app, and a swipe brings the next one.
    func testGallery() {
        let tiles = app.buttons.matching(NSPredicate(format: "label == 'Sent picture'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        tiles.element(boundBy: tiles.count - 1).tap()
        let count = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ of [0-9]+'")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 6)); sleep(2); shot("91-gallery")
        let was = count.label
        app.swipeRight(); sleep(1)
        XCTAssertNotEqual(count.label, was, "another picture"); shot("92-other")
        let now = count.label
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.doubleTap(); sleep(1); shot("93-close")
        app.swipeLeft(); sleep(1)
        XCTAssertEqual(count.label, now, "enlarged, a swipe moves the picture and not the row")
        middle.doubleTap(); sleep(1)
        app.swipeLeft(); sleep(1); XCTAssertEqual(count.label, was)
        middle.tap(); sleep(1); shot("94-bare"); middle.tap(); sleep(1)
        app.buttons["Close"].tap(); sleep(1)
        XCTAssertFalse(count.exists); XCTAssertTrue(app.buttons["Chats"].exists)
        tiles.element(boundBy: tiles.count - 1).tap(); XCTAssertTrue(count.waitForExistence(timeout: 6)); sleep(1)
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)), low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        high.press(forDuration: 0.05, thenDragTo: low); sleep(2); shot("95-pulled")
        XCTAssertFalse(count.exists, "pulling down closes it")
    }

    func testDictate() {
        app.terminate()
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = (1...70).map { "longerword\($0)" }.joined(separator: " ")
        app.launch(); XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20)); sleep(2)
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        let send = app.buttons.matching(NSPredicate(format: "label == 'Send' OR label == 'Add to the reply'")).firstMatch
        for typing in [false, true] {
            if typing { box.tap(); sleep(1) }
            app.buttons["Talk"].firstMatch.tap(); sleep(9); shot(typing ? "83-typing" : "82-said")
            send.tap()  // while it still listens
            for wait in 0..<5 { print("BOX after \(wait)", (box.value as? String ?? "").prefix(60)); usleep(400_000) }
            shot(typing ? "85-sent" : "84-sent")
            XCTAssertFalse((box.value as? String ?? "").contains("word"), "the box is empty")
            sleep(4)
        }
    }

    func testCamera() {
        app.buttons["Attach"].firstMatch.tap(); app.buttons["Camera"].firstMatch.tap(); sleep(2); shot("54-camera")
        XCTAssertTrue(app.buttons["Take a picture"].firstMatch.exists); app.buttons["Close"].firstMatch.tap(); sleep(1); XCTAssertTrue(app.buttons["Attach"].firstMatch.isHittable)
    }

    func testServers() {
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        box.tap(); box.typeText("/mcp"); sleep(1); shot("50-command")
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'MCP servers'")).firstMatch.tap(); sleep(3); shot("51-list")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Toy'")).firstMatch.tap(); sleep(2); shot("52-toy")
        XCTAssertTrue(app.staticTexts["Adds two numbers"].exists || app.staticTexts["add"].exists)
        app.navigationBars.buttons.firstMatch.tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Locked'")).firstMatch.tap(); sleep(2); shot("53-key")
        XCTAssertTrue(app.buttons["Save and connect"].exists); XCTAssertFalse(app.buttons["Save and connect"].isEnabled)
        app.navigationBars.buttons.firstMatch.tap(); sleep(1)
        app.buttons["Add an MCP server"].firstMatch.tap(); sleep(2); shot("54-add")
    }

    /// Holding the stop button asks: pause or stop. A tap on the paused one goes on.
    func testPause() {
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        box.tap(); box.typeText("Write VERY SLOWLY"); app.buttons["Send"].tap()
        let stop = app.buttons["Stop"].firstMatch; XCTAssertTrue(stop.waitForExistence(timeout: 12)); sleep(1)
        stop.press(forDuration: 1.0); shot("40-hold")
        let pause = app.buttons["Pause"].firstMatch; XCTAssertTrue(pause.waitForExistence(timeout: 3), "holding asks"); pause.tap()
        let go = app.buttons["Continue"].firstMatch; XCTAssertTrue(go.waitForExistence(timeout: 5), "the button continues"); sleep(2); shot("41-paused")
        XCTAssertFalse(app.buttons["Stop"].firstMatch.isHittable)
        go.tap(); XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForExistence(timeout: 5)); shot("42-on"); app.buttons["Stop"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForNonExistence(timeout: 8), "a tap stops"); shot("43-stopped")
    }

    func testPhone() {
        shot("30-phone")
        app.buttons["Chats"].tap(); sleep(2); shot("31-drawer")
        chat("boat").tap(); sleep(1); app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap(); sleep(2); shot("32-chat")
        XCTAssertFalse(app.textFields["Search"].isHittable)
        app.coordinate(withNormalizedOffset: .init(dx: 0.05, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.5))); sleep(2)
        XCTAssertTrue(app.textFields["Search"].isHittable, "a swipe opens the list")
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap(); sleep(2)
        app.buttons["Browser"].firstMatch.tap(); sleep(3); shot("33-browser")
        app.buttons["Close"].firstMatch.tap(); sleep(2); shot("34-back"); XCTAssertTrue(app.buttons["Attach"].isHittable)
    }

    func testKeys() {
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
        chat("boat").tap(); sleep(3)
        let box = app.textFields.matching(NSPredicate(format: "placeholderValue == nil OR placeholderValue != %@", "Search")).firstMatch
        box.tap(); sleep(1); shot("20-keyboard")
        box.typeText("first"); 
        app.typeText("\n"); sleep(1); shot("22-sent")  // the Return of a real keyboard cannot be sent from a test
        XCTAssertEqual(box.value as? String, "first\n", "Return of the keyboard on the screen is a new line")
        app.typeKey("s", modifierFlags: [.command, .control]); sleep(2); shot("23-folded")
        XCTAssertFalse(app.textFields["Search"].isHittable)
        app.typeKey("s", modifierFlags: [.command, .control]); sleep(1)
        app.typeKey(",", modifierFlags: .command); sleep(2); XCTAssertTrue(app.buttons["Done"].exists, "Command and comma opens the settings"); shot("24-settings")
    }
}
