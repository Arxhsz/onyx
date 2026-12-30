// Only in test builds: screens and checks for the simulator tests. Nothing of this is in the app on the phone.
#if DEBUG
import SwiftUI
import UserNotifications

/// For looking at the animations by themselves.
struct FigureSheet: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 26) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 26) {
                    ForEach(Figure.allCases, id: \.self) { ThinkingMark(size: 70, only: $0) }
                }
                ThinkingMark(size: 120)
                OnyxSpinner(size: 60)
                WorkingLine(words: ["Pondering", "Tinkering", "Simmering"])
                WorkingLine(words: [], known: "Running a command")
                HStack(spacing: 20) { OnyxSpinner(size: 14); OnyxSpinner(size: 16); OnyxSpinner(size: 22) }
            }
            .padding(20)
        }
    }
}

/// Posts one alert of each kind and writes down which sound iOS kept with it.
@MainActor func soundCheck() async {
    let center = UNUserNotificationCenter.current(), alerts = sharedStore.background
    _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    center.removeAllDeliveredNotifications()
    func ask(_ id: String, _ what: String, question: Bool = false) -> Ask {
        Ask(id: id, thread: "t", itemID: nil, isQuestion: question, isFileChange: false, what: what, notes: ["In C:\\Test"], headline: "", brief: what)
    }
    alerts.notify(.complete, "Reply ready", "Done.", chat: "complete", name: "Test chat"); try? await Task.sleep(for: .seconds(3))
    alerts.notify(.error, "Stopped with an error", "It broke.", chat: "error", name: "Test chat"); try? await Task.sleep(for: .seconds(3))
    alerts.notify(.question, "Has a question for you", "Which one?", chat: "question", name: "Test chat", ask: ask("q", "Which one?", question: true)); try? await Task.sleep(for: .seconds(3))
    alerts.notify(.approval, "Wants to run a command", "Get-Process", chat: "approval", name: "Test chat", ask: ask("a", "Get-Process")); try? await Task.sleep(for: .seconds(3))
    // together: only the approval may be heard; and what is too long to show in full has no Approve button
    alerts.notify(.complete, "Together, first", "quiet", chat: "both", name: "Test chat"); try? await Task.sleep(for: .milliseconds(300))
    alerts.notify(.approval, "Together, second and long", "loud", chat: "both2", name: "Test chat", ask: ask("b", String(repeating: "long ", count: 80)))
    try? await Task.sleep(for: .seconds(3))
    let lines = await center.deliveredNotifications().map { "\($0.request.content.title) | \($0.request.content.categoryIdentifier) | \($0.request.content.sound.map { (one: UNNotificationSound) -> String in Chime.allCases.first { $0.alertSound == one }?.file ?? "another sound" } ?? "no sound")" }
    let files = Chime.allCases.map { "\($0.file) in the app: \(Bundle.main.url(forResource: "onyx-" + $0.rawValue, withExtension: "wav") != nil)" }
    try? FileManager.default.createDirectory(atPath: "/tmp/homeagent", withIntermediateDirectories: true)
    try? (lines + files).joined(separator: "\n").write(toFile: "/tmp/homeagent/sounds.txt", atomically: true, encoding: .utf8)
}
#endif