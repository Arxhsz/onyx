// Takes the pictures for the README, from the demo server (tools/demo): nothing real is in them.
import XCTest

final class PhotoTests: XCTestCase {
    func testPhotos() throws {
        let told = ProcessInfo.processInfo.environment
        guard let session = told["DEMO_SESSION"] else { throw XCTSkip("no demo") }
        let app = XCUIApplication(), pad = UIDevice.current.userInterfaceIdiom == .pad
        app.launchEnvironment["HOME_AGENT_URL"] = "http://localhost:18820"
        app.launchEnvironment["HOME_AGENT_SESSION"] = session
        app.launchArguments = ["-docked", "YES"]
        func shot(_ name: String) {
            try? FileManager.default.createDirectory(atPath: "/tmp/ph", withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/ph/\(pad ? "ipad" : "iphone")-\(name).png"))
        }
        func chat(_ name: String) {
            if !pad { app.buttons["Chats"].tap(); sleep(2) }
            if name == "Lighthouses", !pad { shot("list") }
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch.tap(); sleep(3)
            if !pad { app.swipeLeft(); sleep(2) }  // the list stays open until it is pushed away
        }
        if pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].waitForExistence(timeout: 20)); sleep(2)
        chat("Tea shop"); shot("code")
        chat("Lighthouses"); shot("chat")
        if !app.buttons["Sent picture"].firstMatch.isHittable { app.swipeDown(); sleep(1) }
        app.buttons.matching(NSPredicate(format: "label == 'Sent picture'")).element(boundBy: 1).tap(); sleep(2); shot("viewer")
        app.buttons["Close"].firstMatch.tap(); sleep(1)
    }
}
