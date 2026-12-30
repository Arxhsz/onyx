import XCTest

/// Needs no server: voice mode with a made-up answer (Talk.demo). It must go on while the app is not on the screen.
final class TalkTests: XCTestCase {
    let app = XCUIApplication(), board = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/homeagent/\(name).png"))
    }

    /// Holds the island until the big card is there: a busy simulator shows the island only after a few seconds.
    func openCard() -> Bool {
        for _ in 0..<6 {
            board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
            if board.buttons["End talking"].firstMatch.waitForExistence(timeout: 3) { return true }
        }
        return false
    }

    func testOutside() {
        app.launchEnvironment["ONYX_TALK"] = "1"
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "How did lighthouses work before electricity"
        app.launch()
        sleep(9); shot("T0-app")
        XCUIDevice.shared.press(.home); sleep(2); shot("T1-island")
        XCTAssertTrue(openCard(), "no card")
        shot("T2-open0")
        let skip = board.buttons["Interrupt and talk"]
        XCTAssertTrue(skip.waitForExistence(timeout: 30), "it never spoke")
        skip.tap(); sleep(1); shot("T4-interrupted") // tapped at once: the button is only there while it speaks
        board.buttons["End talking"].firstMatch.tap(); sleep(3); shot("T5-ended")
        app.activate(); sleep(2)
        XCTAssertFalse(app.buttons["End talking"].exists); shot("T6-back")
    }

    /// Closed in the middle of talking, as when a new version is installed: the card must not stay.
    func testKilled() {
        app.launchEnvironment["ONYX_TALK"] = "1"
        app.launchEnvironment["ONYX_SPEECH_SCRIPT"] = "How did lighthouses work before electricity"
        app.launch()
        XCTAssertTrue(app.buttons["Mute its voice"].waitForExistence(timeout: 25)); sleep(3); shot("K0-app")
        XCUIDevice.shared.press(.home); sleep(2)
        XCTAssertTrue(openCard(), "without a card this proves nothing"); shot("K0-up")
        XCUIDevice.shared.press(.home); sleep(1)
        app.terminate()
        app.launchEnvironment = [:]
        app.launch(); sleep(4)
        XCUIDevice.shared.press(.home); sleep(2); shot("K1-gone")
        board.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.03)).press(forDuration: 1.2); sleep(1); shot("K2-gone")
        XCTAssertFalse(board.buttons["End talking"].exists, "the card stayed")
    }
}
