// Alerts while you are in another app, and what each chat is doing right now for the menu bar.
import AppKit
import UserNotifications

enum Pref {
    static let approvals = "alertApprovals", replies = "alertReplies", details = "alertDetails"
    static let newFull = "newChatFull", steer = "steerFromOthers"

    static func setDefaults() {
        UserDefaults.standard.register(defaults: [approvals: true, replies: true, details: true, newFull: false, steer: false, Typing.key: true, Chime.on: true, Chime.inApp: true, Cue.key: true])
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: Chime.allCases.map { ($0.key, true) }))
    }
    static func on(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
}

@MainActor @Observable
final class Background: NSObject, UNUserNotificationCenterDelegate {
    @ObservationIgnored var openChat: ((String) -> Void)?
    private(set) var status: [String: String] = [:]
    var running: Set<String> { Set(status.keys) }
    @ObservationIgnored var microphone: () -> Bool = { false }
    @ObservationIgnored var looking: (String) -> Bool = { _ in false }       // is this chat on the screen in front of you?
    @ObservationIgnored var heard: (chime: Chime, at: Date)?
    @ObservationIgnored var soon: UNNotificationRequest?                     // an alert whose sound can still give way to a more important one
    @ObservationIgnored private var seenBusy: Set<String> = []

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let approve = UNNotificationAction(identifier: "approve", title: "Approve once", options: .authenticationRequired)
        let deny = UNNotificationAction(identifier: "deny", title: "Deny")
        center.setNotificationCategories([UNNotificationCategory(identifier: "ask", actions: [approve, deny], intentIdentifiers: [])])
    }

    func began(_ id: String, title: String, status now: String = "Thinking", symbol: String = "ellipsis") {
        status[id] = now
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    func thinks(_ id: String, _ text: String) {}  // for Live Activities, which a Mac does not have
    func show(_ id: String, _ now: String, _ symbol: String, ask: String? = nil, percent: Int? = nil) { status[id] = percent.map { "\(now), \($0)%" } ?? now }
    func finished(_ id: String) { status[id] = nil }
    func onlyPictures(_ ids: Set<String>) { for id in status.keys where id.hasPrefix("image:") && !ids.contains(id) { status[id] = nil } }
    func endAll() { status = [:] }
    func returned() {}
    func left() {}

    /// Chats that ended while the connection was away.
    func missed(busy: Set<String>) -> [String] {
        defer { seenBusy = busy }
        let ended = seenBusy.subtracting(busy).filter { status[$0] != nil }
        for id in ended { status[id] = nil }
        return Array(ended)
    }
}
