// Pictures, settings, transfer, and what shows outside the app. The model starts as "Chat", so no folder is asked for.
import XCTest

final class FeatureTests: XCTestCase {
    let app = XCUIApplication()
    let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    override func setUp() {
        continueAfterFailure = false
        app.launchEnvironment["HOME_AGENT_URL"] = name.contains("Library") || name.contains("LongChat") || name.contains("Fork") || name.contains("Personal") || name.contains("Computers") || name.contains("Reflex") || name.contains("MakingRoom") || name.contains("Round3") ? "http://localhost:8791" : "http://localhost:8797"
        app.launchEnvironment["ONYX_CLEAR_ALERTS"] = "1"  // an old alert must not pass for a new one
        app.launch()
        if app.secureTextFields.firstMatch.waitForExistence(timeout: 4) {
            app.secureTextFields.firstMatch.tap()
            app.secureTextFields.firstMatch.typeText("local-test-only-1")
            app.buttons["Continue"].tap()
        }
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        if name.contains("LongChat") { return }
        choose("Chat (9B)")
    }

    /// The test server only pretends to switch, so either model can be picked.
    func choose(_ name: String) {
        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chat (9B)' OR label BEGINSWITH 'Coding (35B)' OR label BEGINSWITH 'Images'")).firstMatch
        guard menu.waitForExistence(timeout: 5), !menu.label.hasPrefix(name) else { return }
        menu.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).allElementsBoundByIndex.last?.tap()
        sleep(3)
    }

    func box() -> XCUIElement { (app.textViews.allElementsBoundByIndex + app.textFields.allElementsBoundByIndex).first { $0.isHittable } ?? app.textFields.firstMatch }

    func say(_ text: String) {
        box().tap()
        box().typeText(text)
        app.buttons["Send"].tap()
        for name in ["Allow", "OK"] where board.buttons[name].firstMatch.waitForExistence(timeout: 2) { board.buttons[name].firstMatch.tap() }
    }

    func newChat() {
        app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertFalse(app.buttons["Start chat here"].waitForExistence(timeout: 2), "chat mode asks for no folder")
        sleep(1)
    }

    func testPictures() {
        app.buttons["Chats"].tap()
        app.buttons["Images"].firstMatch.tap()
        sleep(1)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()
        sleep(1)
        shot("30-images")
        say("A golden sun over a green hill")
        sleep(4)
        shot("31-drawing")
        sleep(18)
        let done = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Picture: '")).allElementsBoundByIndex.last { $0.isHittable }!
        shot("32-done")
        done.tap()
        sleep(2)
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.42)).tap()
        XCTAssertTrue(app.textFields["What should change here?"].waitForExistence(timeout: 4))
        app.textFields["What should change here?"].typeText("make the sun red")
        shot("33-comment")
        app.buttons["Keep comment"].tap()
        sleep(1)
        app.buttons["Save to Photos"].tap()
        for name in ["Allow", "OK", "Allow Full Access"] where board.buttons[name].firstMatch.waitForExistence(timeout: 2) { board.buttons[name].firstMatch.tap() }
        XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 6), "saves to Photos")
        shot("34-pins")
        app.buttons["Make the changes"].tap()
        sleep(9)
        shot("35-changing")
    }

    func testVoice() {
        app.terminate()
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "Build me a small website about lighthouses that is simple and fast and has a page for every single lighthouse on the coast"
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        app.buttons["Talk"].tap()
        sleep(3)
        shot("80-voice")
        XCTAssertTrue(app.buttons["Finish talking"].exists)
        sleep(6)
        shot("81-voice")
        XCUIDevice.shared.press(.home)
        sleep(2)
        shot("83-voice-island")
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        XCTAssertTrue(board.buttons["Finish"].waitForExistence(timeout: 5), "Finish on the island")
        shot("84-voice-expanded")
        board.buttons["Finish"].tap()
        sleep(2)
        app.activate()
        XCTAssertTrue(app.buttons["Talk"].waitForExistence(timeout: 15))
        let words = box().value as? String ?? ""
        print("HEARD", words)
        shot("82-voice")
        XCTAssertTrue(words.lowercased().contains("website"), words)
    }

    func testSounds() {
        app.terminate()
        app.launchEnvironment["ONYX_SOUNDS"] = "1"
        app.launch()
        for name in ["Allow", "OK"] where board.buttons[name].firstMatch.waitForExistence(timeout: 2) { board.buttons[name].firstMatch.tap() }
        sleep(22)
        app.launchEnvironment["ONYX_SOUNDS"] = nil
        let found = (try? String(contentsOfFile: "/tmp/homeagent/sounds.txt", encoding: .utf8)) ?? "nothing"
        for line in found.split(separator: "\n") { print("HEARD SOUND", line) }
        sleep(6)  // the last banner covers the button
        app.buttons["Chats"].tap()
        app.buttons["Settings"].tap()
        app.swipeUp()
        sleep(1)
        shot("D0-sound-settings")
    }

    func testFigures() {
        app.terminate()
        app.launchEnvironment["ONYX_FIGURES"] = "1"
        app.launch()
        for n in 0..<5 { usleep(1_300_000); shot("B\(n)-figures") }
        app.launchEnvironment["ONYX_FIGURES"] = nil
    }

    func testWelcome() {
        app.terminate()
        app.launchEnvironment["ONYX_IDEAS"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        usleep(600_000)
        shot("C0-typing")
        sleep(4)
        shot("C1-ideas")
        XCTAssertEqual(app.buttons.matching(identifier: "idea").count, 3)
        XCTAssertFalse(app.buttons["Delete my old files"].exists, "ideas that change things are left out")
        app.terminate()
        app.launchEnvironment["ONYX_IDEAS"] = nil
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(40)  // time for Apple's model, where the simulator has it
        app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        sleep(5)
        shot("C2-made")
        print("HEARD IDEAS", app.buttons.matching(identifier: "idea").allElementsBoundByIndex.map(\.label), app.staticTexts["greeting"].label)
    }

    func command(_ text: String) {
        box().tap()
        box().typeText(text)
        app.buttons["Send"].tap()
    }

    /// Opens a made-up chat, scrolls up and down, types and streams, while the app counts its own frames.
    func measure(_ chat: String) {
        app.terminate()
        app.launchEnvironment["ONYX_SPEED"] = chat.filter { $0.isLetter || $0.isNumber }
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20))
        sleep(2)
        app.buttons["Chats"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", chat)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        sleep(5)
        app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()
        sleep(1)
        shot("E0-" + chat)
        command("/mark scroll")
        app.swipeDown(); hideKeys()
        for _ in 0..<12 { app.swipeDown(velocity: .fast) }
        shot("E1-" + chat)
        if app.buttons["Scroll to latest"].exists { app.buttons["Scroll to latest"].tap() }
        sleep(2)
        command("/mark typing")
        box().typeText("This is a sentence to see how quickly letters show up here.")
        for _ in 0..<59 { box().typeText(XCUIKeyboardKey.delete.rawValue) }
        command("/mark rest")
        command("/streamtest")
        sleep(13)
        shot("E2-" + chat)
        command("/mark over")
        let found = (try? String(contentsOfFile: "/tmp/homeagent/speed-" + chat.filter { $0.isLetter || $0.isNumber } + ".txt", encoding: .utf8)) ?? "nothing"
        for line in found.split(separator: "\n") { print("HEARD SPEED", chat, "|", line) }
        app.launchEnvironment["ONYX_SPEED"] = nil
    }

    func hideKeys() { app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)).tap() }

    func testLongChatShort() { measure("Short 10") }
    func testLongChatLong() { measure("Long 2000") }
    func testLongChatWhole() {
        app.launchEnvironment["ONYX_WHOLE"] = "1"
        measure("Long 2000")
    }

    func testForkAndOutput() {
        app.buttons["Chats"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Short 10'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Fork"].waitForExistence(timeout: 4))
        shot("F0-menu")
        app.buttons["Fork"].tap()
        sleep(6)
        shot("F1-forked")
        let more = app.buttons["Show all of the output"].firstMatch
        let call = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Get-Part'")).firstMatch
        for _ in 0..<14 where !call.exists || !call.isHittable { app.swipeDown() }
        shot("F2-output")
        call.tap()
        for _ in 0..<6 where !more.isHittable { app.swipeUp() }
        XCTAssertTrue(more.isHittable, "a long output offers the rest")
        more.tap()
        sleep(4)
        shot("F3-whole")
        XCTAssertTrue(app.staticTexts["1501 lines"].exists || app.navigationBars["1501 lines"].exists || app.navigationBars["1500 lines"].exists)
    }

    func testPersonal() {
        sleep(1)
        command("/instructions")
        let field = app.textFields["Not given"].firstMatch
        XCTAssertTrue(app.staticTexts["About you"].waitForExistence(timeout: 6))
        shot("G0-personal")
        let about = app.textViews["Instructions for every chat"].exists ? app.textViews["Instructions for every chat"] : app.textFields["Instructions for every chat"]
        about.tap()
        about.typeText("Answer in short sentences.")
        shot("G1-typed")
        _ = field
        app.buttons["Done"].firstMatch.tap()
        sleep(2)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        command("/instructions")
        XCTAssertTrue(app.staticTexts["About you"].waitForExistence(timeout: 6))
        shot("G2-again")
        XCTAssertEqual((about.value as? String) ?? "", "Answer in short sentences.")
    }

    func testComputers() {
        app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.first { $0.isHittable }!.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["On MacBook"].waitForExistence(timeout: 5))
        shot("H0-menu")
        app.buttons["On MacBook"].tap()
        let listed = app.buttons["Projects"].waitForExistence(timeout: 6)
        shot("H1-folders")
        XCTAssertTrue(listed)
        app.buttons["Projects"].tap()
        XCTAssertTrue(app.buttons["boat"].waitForExistence(timeout: 6))
        app.buttons["Start chat here"].tap()
        XCTAssertTrue(app.staticTexts["New on the Mac"].waitForExistence(timeout: 6))
        shot("H2-chat")
        app.open(URL(string: "onyx://chat/offline-1")!)
        XCTAssertTrue(app.staticTexts["MacBook is offline. This is the last saved state."].waitForExistence(timeout: 8))
        shot("H3-offline")
    }

    func testMakingRoomAndOutput() {
        newChat()
        command("stub please")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Making room'")).firstMatch.waitForExistence(timeout: 4))
        shot("I0-room")
        XCTAssertTrue(app.buttons["Stop control"].waitForExistence(timeout: 9))
        sleep(2)
        shot("I1-output")
        app.buttons["Stop control"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'eight files'")).firstMatch.waitForExistence(timeout: 12))
        shot("I2-over")
        XCTAssertFalse(app.buttons["Stop control"].exists)
    }

    func testReflex() {
        app.terminate()
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "open notes and send it"
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        command("/reflex")
        shot("J0-reflex")
        for name in ["Allow", "OK"] where board.buttons[name].firstMatch.waitForExistence(timeout: 2) { board.buttons[name].firstMatch.tap() }
        XCTAssertTrue(app.staticTexts["Opened Notes"].waitForExistence(timeout: 8))
        shot("J1-opened")
        XCTAssertTrue(app.buttons["Yes"].waitForExistence(timeout: 8))
        shot("J2-ask")
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.staticTexts["Stopped because you moved the mouse"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["End talking"].exists, "only you end it")
        app.buttons["End talking"].tap()
        XCTAssertTrue(app.buttons["End talking"].waitForNonExistence(timeout: 5), "a hand on the mouse ends listening")
        shot("J3-stopped")
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = nil
    }

    func row(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }

    /// A copy of the short made-up chat with a name of its own, so that the original stays as it is.
    func copyOfShort(_ name: String) {
        app.buttons["Chats"].tap()
        XCTAssertTrue(row("Short 10").waitForExistence(timeout: 10))
        row("Short 10").press(forDuration: 1.2)
        app.buttons["Fork"].tap()
        sleep(5)
        command("/rename " + name)
        sleep(2)
        hideKeys()
    }

    func testRound3Edit() {
        copyOfShort("Edit me")
        let sent = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Question 10 of 10'")).firstMatch
        for _ in 0..<14 where !sent.exists || !sent.isHittable { app.swipeDown() }
        sent.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 4))
        shot("K0-hold")
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.buttons["Cancel editing"].waitForExistence(timeout: 4))
        sleep(1)
        shot("K1-editing")
        XCTAssertTrue(((box().value as? String) ?? "").hasPrefix("Question 10 of 10"))
        box().typeText(" refuse")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.buttons["Cancel editing"].waitForExistence(timeout: 6), "a refused change comes back")
        shot("K2-refused")
        for _ in 0..<7 { box().typeText(XCUIKeyboardKey.delete.rawValue) }
        box().typeText(" In one line.")
        app.buttons["Send"].tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'This answers your changed message'")).firstMatch
        let there = answer.waitForExistence(timeout: 10)
        shot("K3-changed")
        print("HEARD EDIT", app.staticTexts.allElementsBoundByIndex.suffix(14).map(\.label))
        XCTAssertTrue(there)
        XCTAssertTrue(app.buttons["Earlier version"].exists)
        XCTAssertTrue(app.staticTexts["2/2"].exists)
        app.buttons["Earlier version"].tap()
        sleep(4)
        shot("K4-earlier")
        XCTAssertFalse(answer.exists)
    }

    func testRound3PinsAndDelete() {
        copyOfShort("Throwaway")
        app.buttons["Chats"].tap()
        sleep(1)
        shot("L0-list")
        XCTAssertEqual(app.buttons.matching(identifier: "New chat").allElementsBoundByIndex.filter { $0.isHittable }.count, 1, "one New chat while the list is open")
        row("Long 2000").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 4))
        app.buttons["Pin"].tap()
        for _ in 0..<4 where !app.buttons["Library"].firstMatch.isHittable { app.scrollViews.firstMatch.swipeDown(velocity: .fast) }
        XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 5))
        shot("L1-pinned")
        // the empty right end of a row opens the chat as well
        row("Long 2000").coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.8)).tap()
        XCTAssertTrue(app.buttons["Chat (9B), Long 2000"].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["Chats"].tap()
        sleep(1)
        shot("L1b-opened")
        row("Long 2000").press(forDuration: 1.2)
        app.buttons["Unpin"].tap()
        XCTAssertTrue(app.staticTexts["Pinned"].waitForNonExistence(timeout: 5))
        row("Throwaway").press(forDuration: 1.2)
        shot("L2-menu")
        app.buttons["Delete"].firstMatch.tap()
        sleep(1)
        shot("L3-ask")
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(row("Throwaway").waitForNonExistence(timeout: 8))
        XCTAssertTrue(row("Long 2000").exists)
    }

    func testRound3Memory() {
        command("/memory")
        XCTAssertTrue(row("Has a dog called Biscuit").waitForExistence(timeout: 6))
        shot("M0-memory")
        row("Prefers short answers").tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 4))
        shot("M1-change")
        app.textFields["Note"].firstMatch.typeText(" always")
        app.buttons["Save"].tap()
        XCTAssertTrue(row("Prefers short answers always").waitForExistence(timeout: 5))
        row("Has a dog").swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(row("Has a dog").waitForNonExistence(timeout: 5))
        shot("M2-after")
    }

    func testRound3FoundThinkReplies() {
        app.terminate()
        app.launchEnvironment["ONYX_REPLIES"] = "Which one is the tallest?|Show me more|Thanks"
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        newChat()
        let think = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thinking: '")).firstMatch
        XCTAssertTrue(think.waitForExistence(timeout: 5))
        think.tap()
        sleep(1)
        shot("N0-think")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Deep'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Thinking: Deep"].waitForExistence(timeout: 4))
        say("found pictures of lighthouses")
        XCTAssertTrue(app.buttons["Web picture: Lighthouse number 1"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Undo remembering"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show me more"].waitForExistence(timeout: 5))
        sleep(2)
        shot("N1-found")
        app.buttons["Undo remembering"].tap()
        XCTAssertTrue(app.buttons["Undo remembering"].waitForNonExistence(timeout: 5))
        app.buttons["Web picture: Lighthouse number 1"].tap()
        XCTAssertTrue(app.buttons["Use in chat"].waitForExistence(timeout: 5))
        sleep(2)
        shot("N2-page")
        app.buttons["Use in chat"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove Lighthouse'")).firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot("N3-attached")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove Lighthouse'")).firstMatch.tap()
        app.buttons["Show me more"].tap()
        sleep(1)
        XCTAssertEqual(box().value as? String, "Show me more")
        shot("N4-reply")
        app.launchEnvironment["ONYX_REPLIES"] = nil
    }

    /// The system's own spelling help in the message box: corrected in a sentence, untouched in a command.
    func testRound3Typing() {
        newChat()
        box().tap()
        box().typeText("I recieve teh letter ")
        sleep(1)
        shot("O0-typed")
        print("HEARD TYPED", box().value as? String ?? "")
        for _ in 0..<30 { box().typeText(XCUIKeyboardKey.delete.rawValue) }
        box().typeText("/rename teh recieve ")
        sleep(1)
        print("HEARD COMMAND", box().value as? String ?? "")
        shot("O1-command")
    }

    func testVoiceCancel() {
        app.terminate()
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "These words are taken back"
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        box().tap()
        box().typeText("Typed")
        app.buttons["Talk"].tap()
        sleep(4)
        XCTAssertTrue((box().value as? String ?? "").contains("taken"))
        app.buttons["Cancel"].tap()
        sleep(1)
        XCTAssertEqual(box().value as? String, "Typed")
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = nil
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Talk"].waitForExistence(timeout: 15))
        app.buttons["Talk"].tap()  // the real path, on a device without a speech model
        for name in ["Allow", "OK"] where board.buttons[name].firstMatch.waitForExistence(timeout: 3) { board.buttons[name].firstMatch.tap() }
        sleep(5)
        shot("85-voice-real")
    }

    func testStreaming() {
        newChat()
        say("/permissions full")
        say("Run exactly this in the shell and nothing else: 1..12 | ForEach-Object { \"line $_\"; Start-Sleep 1 }")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'ForEach-Object'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 90))
        row.tap()
        sleep(3)
        shot("86-live")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'line 1'")).firstMatch.exists, "output shows while it runs")
        XCTAssertTrue(app.buttons["Stop"].exists, "still running")
        sleep(3)
        shot("87-live")
        XCTAssertTrue(app.buttons["Stop"].waitForNonExistence(timeout: 90))
        shot("88-live-done")
    }

    func testContext() {
        app.terminate()
        app.launchEnvironment["ONYX_CONTEXT_URL"] = "http://localhost:8798/context"
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        sleep(2)
        box().tap()
        box().typeText("/context")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Context"].waitForExistence(timeout: 6))
        sleep(3)
        shot("90-context")
        app.terminate()
        app.launchEnvironment["ONYX_CONTEXT_URL"] = nil
        app.launch()
        XCTAssertTrue(app.buttons["Stats"].waitForExistence(timeout: 15))
        sleep(2)
        app.buttons["Stats"].tap()
        sleep(4)
        shot("91-nocontext")
    }

    func testLockScreen() {
        newChat()
        say("Write a story of about 400 words about a lamp. No tools.")
        XCUIDevice.shared.press(.home)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(3)
        shot("95-lock")
        let banner = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Reply ready'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 120))
        shot("96-lock-alert")
    }

    func testLibrary() {
        app.buttons["Chats"].tap()
        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Lighthouse notes.txt"].waitForExistence(timeout: 10))
        sleep(2)
        shot("A0-library")
        app.buttons["Files"].firstMatch.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["A quiet sea at night.png"].exists)
        shot("A1-files")
        app.buttons["Lighthouse notes.txt"].tap()
        sleep(4)
        shot("A2-look")
        print("HEARD LOOK", app.buttons.allElementsBoundByIndex.map { $0.label + "/" + $0.identifier })
        let close = app.buttons.matching(NSPredicate(format: "label IN {'close', 'Close', 'Done'} OR identifier CONTAINS 'QLOverlayDone'")).allElementsBoundByIndex.first { $0.isHittable }
        if let close { close.tap() } else { app.coordinate(withNormalizedOffset: .init(dx: 0.11, dy: 0.097)).tap() }
        sleep(3)
        app.buttons["Pictures"].firstMatch.tap()
        sleep(1)
        shot("A8-pictures")
        app.buttons["A quiet sea at night.png"].tap()
        let opened = app.buttons["Save to Photos"].waitForExistence(timeout: 6)
        shot("A3-viewer")
        XCTAssertTrue(opened, "made pictures open with comments")
        app.buttons["Close"].firstMatch.tap()
        sleep(1)
        app.buttons["All"].firstMatch.tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("budget")
        sleep(1)
        XCTAssertFalse(app.buttons["Lighthouse notes.txt"].exists)
        shot("A4-search")
        app.buttons["More for Budget 2027.csv"].tap()
        sleep(1)
        shot("A5-menu")
        app.buttons["Remove"].firstMatch.tap()
        sleep(1)
        shot("A6-ask")
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Budget 2027.csv"].waitForNonExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 15))
        app.buttons["Chats"].tap()
        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["More for Lighthouse notes.txt"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Budget 2027.csv"].exists)
        app.buttons["More for Lighthouse notes.txt"].tap()
        app.buttons["Use in chat"].tap()
        sleep(2)
        shot("A7-attached")
        XCTAssertTrue(app.staticTexts["Lighthouse notes.txt"].exists)
    }

    func testSettings() {
        app.buttons["Chats"].tap()
        app.buttons["Settings"].tap()
        sleep(1)
        shot("40-settings")
        app.swipeUp()
        sleep(1)
        shot("41-settings2")
    }

    func testLongReplyOutside() {
        newChat()
        say("Write a story of about 1100 words about a lighthouse keeper. No tools.")
        let left = Date()
        XCUIDevice.shared.press(.home)
        sleep(6)
        shot("50-island")
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        sleep(1)
        shot("51-expanded")
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.8)).tap()
        let banner = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Reply ready'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 180))
        shot("52-ready")
        print("BACKGROUND SECONDS", Int(Date().timeIntervalSince(left)))
        XCTAssertGreaterThan(Date().timeIntervalSince(left), 35, "longer than iOS allows by itself")
    }

    func testControlsOutside() {
        newChat()
        say("Use the web_fetch tool on https://example.com and tell me its title.")
        XCUIDevice.shared.press(.home)
        let banner = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Wants to use a tool'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 90))
        shot("60-ask")
        sleep(7)
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        XCTAssertTrue(board.buttons["Approve"].waitForExistence(timeout: 5), "Approve on the island")
        shot("61-approve")
        board.buttons["Approve"].tap()
        let ready = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Reply ready'")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 90), "approving from the island lets it finish")
        shot("62-after")
    }

    func testStopOutside() {
        newChat()
        say("Count from 1 to 2000 in words. No tools.")
        XCUIDevice.shared.press(.home)
        sleep(6)
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        XCTAssertTrue(board.buttons["Stop"].waitForExistence(timeout: 5), "Stop on the island")
        board.buttons["Stop"].tap()
        sleep(4)
        app.activate()
        sleep(2)
        XCTAssertFalse(app.buttons["Stop"].exists, "the reply was stopped")
        shot("63-stopped")
    }

    func testTransfer() {
        newChat()
        say("Idea: a tiny Python script hello.py that prints a random greeting from a list of 5. Agreed? Answer in one line.")
        sleep(3)
        XCTAssertTrue(app.buttons["Stop"].waitForNonExistence(timeout: 60))
        say("/transfer coding")
        sleep(3)
        shot("70-transfer")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'You are taking over work'")).firstMatch.waitForExistence(timeout: 170))
        sleep(4)
        shot("71-coding")
    }
}
