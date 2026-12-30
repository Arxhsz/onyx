import XCTest

/// Needs no server: the app shows a made-up chat.
final class ClimbTests: XCTestCase {
    /// A finger goes up through a long chat, slowly and fast, and rests: the app prints how far the text jumped.
    func testClimb() {
        let app = XCUIApplication(); app.launchEnvironment["ONYX_CLIMB"] = "1"; app.launch()
        sleep(6)
        let middle = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3)), low = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.75))
        for n in 0..<15 {
            if n % 3 == 0 { middle.press(forDuration: 0.05, thenDragTo: low, withVelocity: .slow, thenHoldForDuration: 0.3) } else { app.swipeDown(velocity: n % 3 == 1 ? .default : .fast) }
        }
        sleep(12)
    }
}
