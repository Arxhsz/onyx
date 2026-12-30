// What happens while the app is not on screen: staying connected, Live Activities and alerts.
// A free Apple account cannot get alerts pushed from outside, so the app itself has to stay awake. It does that by
// playing silence, only while a reply or picture is unfinished, or all the time with "Follow all chats" on. Other apps' sound is not affected.
import AVFoundation
import UIKit
import UserNotifications

enum Pref {
    static let approvals = "alertApprovals", replies = "alertReplies", details = "alertDetails"
    static let live = "liveActivity", follow = "followAllChats", stay = "stayConnected", newFull = "newChatFull"

    static func setDefaults() {
        UserDefaults.standard.register(defaults: [approvals: true, replies: true, details: true, live: true, follow: false, stay: true, newFull: false, Typing.key: true, Chime.on: true, Chime.inApp: true, Cue.key: true])
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: Chime.allCases.map { ($0.key, true) }))
    }
    static func on(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
}

@MainActor
final class Background: NSObject, UNUserNotificationCenterDelegate {
    var openChat: ((String) -> Void)?
    var microphone: () -> Bool = { false }               // in use: it keeps the app awake by itself and must not be disturbed
    var watch: (Set<String>) -> Void = { _ in }          // told whenever the work in progress changes
    private(set) var running: Set<String> = [] { didSet { if running != oldValue { watch(running) } } }  // chats that are working, started here or elsewhere, and pictures being made
    private var seenBusy: Set<String> = []
    private var away = false
    private var invited = false                          // you pressed a button outside the app, so iOS allows a card although the app is not on the screen
    private var grace = UIBackgroundTaskIdentifier.invalid
    private var player: AVAudioPlayer?
    private let card = OneCard()
    private var shown: String?                           // the chat or picture that the card is about
    /// Voice mode or voice typing: while it is on, the card is about that.
    var voice: ReplyActivity.ContentState? {
        didSet {
            guard voice != oldValue else { return }
            if oldValue == nil { card.welcome() }
            refresh()
        }
    }
    /// How many sub-agents each chat has at work.
    var agents: [String: Int] = [:] { didSet { if agents != oldValue { refresh() } } }
    /// Chats that were paused by hand: nothing happens in them, so they have no card and do not keep the app awake.
    var paused: Set<String> = [] {
        didSet {
            guard paused != oldValue else { return }
            if !oldValue.subtracting(paused).isDisjoint(with: running) { card.welcome() }
            refresh()
            if resting { quietSoon() } else { keepAwake(); moving() }
        }
    }
    private var resting: Bool { running.isSubset(of: paused) }
    private var kept = false                             // you asked for the card from outside: it waits for the next work, and goes with its end
    private var names: [String: (title: String, since: Date)] = [:]
    private var ended: [String: Date] = [:]
    private var wanted: [String: ReplyActivity.ContentState] = [:]
    private var beat = 0
    private var pulse: Task<Void, Never>?
    private var holding: Task<Void, Never>?
    private var thoughts: [String: String] = [:]         // what the AI thought and the card has not shown yet
    private var thinking: Set<String> = []               // chats whose lines are being written on the card
    private let lineWidth = min(UIScreen.main.bounds.width, 430) - 92  // the card is no wider on an iPad
    private var heard: (chime: Chime, at: Date)?
    private var soon: UNNotificationRequest?             // an alert whose sound can still give way to a more important one
    var looking: (String) -> Bool = { _ in false }       // is this chat on the screen in front of you?

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let deny = UNNotificationAction(identifier: "deny", title: "Deny", options: [.authenticationRequired])
        let approve = UNNotificationAction(identifier: "approve", title: "Approve once", options: [.authenticationRequired])
        center.setNotificationCategories([UNNotificationCategory(identifier: "ask", actions: [approve, deny], intentIdentifiers: [])])
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in OneCard.closing() }
        let last = card.recover()  // from a run that iOS ended
        if last?.voice != nil { card.show(nil, may: false) }  // nobody listens any more
        if let last, last.voice == nil, let chat = last.chat {
            wanted[chat] = last
            names[chat] = (last.title ?? "Chat", last.since ?? .now)
            shown = chat
        }
        card.lost = { [weak self] in if let self, self.resting { self.quiet() } }
        for news in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {  // a phone call ended, or iOS began its sound anew
            NotificationCenter.default.addObserver(forName: news, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.player = nil; self?.keepAwake(); self?.holdOn() }
            }
        }
    }

    // MARK: work in progress

    /// Work that is going on, wherever it was started. The card shows it as soon as iOS allows one.
    func began(_ id: String, title: String, status: String = "Thinking", symbol: String = "ellipsis") {
        guard running.insert(id).inserted else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
        var since = Date.now
        #if DEBUG
        if let age = ProcessInfo.processInfo.environment["ONYX_AGE"].flatMap(Double.init) { since -= age }  // to look at long timers
        #endif
        names[id] = (title.isEmpty ? "New chat" : title, since)
        wanted[id] = dressed(id, state(id, status, symbol))
        card.welcome()
        refresh()
        moving()
    }

    /// Every chat that is working now, whichever device started it.
    func follow(_ chats: [(id: String, title: String, waiting: Bool, since: Date?)]) {
        for chat in chats {
            seenBusy.insert(chat.id)
            if !running.contains(chat.id) { began(chat.id, title: chat.title, status: chat.waiting ? "Needs your approval" : "Working", symbol: chat.waiting ? "hand.raised.fill" : "ellipsis") }
            if let since = chat.since { count(chat.id, from: since) }
        }
        prepare()
        if !resting { keepAwake() }
    }

    /// The clock shows how long the chat has really been working, not since when this phone knows about it.
    private func count(_ id: String, from since: Date) {
        guard let known = names[id], abs(known.since.timeIntervalSince(since)) > 3, since < .now else { return }
        names[id] = (known.title, since)
        wanted[id]?.since = since
        refresh()
    }

    private func state(_ id: String, _ status: String, _ symbol: String, ask: String? = nil, percent: Int? = nil) -> ReplyActivity.ContentState {
        .init(status: status, symbol: symbol, ask: ask, percent: percent, chat: id, title: names[id]?.title, since: names[id]?.since)
    }

    /// Now and then the card is told that work goes on. Dots and words are moved by iOS (see Dots): an app that updates its card
    /// every second or two is slowed down, and then everything on it stood still.
    private func moving() {
        guard pulse == nil, !resting else { return }
        pulse = Task { [weak self] in
            while let self, self.card.here, !self.resting {
                self.beat += 1
                if self.away, self.player?.isPlaying != true { self.keepAwake(); self.holdOn() }  // another app's sound may have ended ours
                if self.voice == nil, let id = self.shown, let now = self.wanted[id], now.ask == nil {
                    self.wanted[id] = self.dressed(id, now)
                    self.refresh()
                }
                try? await Task.sleep(for: .seconds(20))
            }
            self?.pulse = nil
        }
    }

    private func dressed(_ id: String, _ state: ReplyActivity.ContentState) -> ReplyActivity.ContentState {
        var state = state
        state.beat = state.ask == nil ? beat : nil
        state.word = state.ask == nil && ["Thinking", "Working", "Writing the reply"].contains(state.status) ? "Working" : nil
        return state
    }

    /// More of what the AI is thinking. iOS takes a second or more to draw a card, and starts again when the next update comes too
    /// early: with an update every two seconds a card could stand still for good. So an update brings up to six lines, which then write themselves
    /// page by page for six seconds (see Thought in the card). Where the AI is faster, some lines are left out.
    func thinks(_ id: String, _ more: String) {
        guard running.contains(id), id == shown, voice == nil, Pref.on(Pref.details), Pref.on(Pref.live) else { thoughts[id] = nil; return }
        thoughts[id, default: ""] += more.replacing(/[#*`_]/, with: "")
        guard thinking.insert(id).inserted else { return }
        Task {
            var still = 0
            while running.contains(id), id == shown, voice == nil, let text = thoughts[id], still < 20 {
                let over = still >= 5  // nothing has come for a while: the last line will not grow any more
                var lines = Self.lines(of: text, width: lineWidth)
                let open = over ? "" : lines.popLast() ?? ""
                guard lines.count > (over ? 0 : 1), var now = wanted[id], now.ask == nil else {
                    still += 1
                    try? await Task.sleep(for: .milliseconds(300))
                    if thoughts[id] != text { still = 0 }
                    continue
                }
                still = 0
                if lines.count > 8 { lines.removeFirst(lines.count - 6) }
                let count = min(6, over ? lines.count : lines.count / 2 * 2)
                var last = now.pages?.last?.split(separator: "\n").last.map(String.init) ?? "", pages: [String] = []
                for start in stride(from: 0, to: count, by: 2) {
                    let new = lines[start..<min(start + 2, count)]
                    pages.append(([last] + new).joined(separator: "\n"))
                    last = new.last ?? last
                }
                thoughts[id] = (lines.dropFirst(count) + [open]).joined(separator: " ") + (text.last?.isWhitespace == true ? " " : "")
                (now.pages, now.typed) = (pages, .now)
                wanted[id] = now
                refresh()
                try? await Task.sleep(for: .seconds(max(2 * pages.count, 3)))
            }
            thinking.remove(id)
        }
    }

    private static func lines(of text: String, width: CGFloat) -> [String] {
        let font = UIFont.systemFont(ofSize: 12.5)
        var lines: [String] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            let longer = lines.last.map { $0 + " " + word } ?? String(word)
            if !lines.isEmpty, (longer as NSString).size(withAttributes: [.font: font]).width <= width { lines[lines.count - 1] = longer } else { lines.append(String(word)) }
        }
        return lines
    }

    /// What the card is about now: the microphone, else whatever waits for you, else the work it already shows, else the newest.
    private func refresh() {
        var next: ReplyActivity.ContentState?
        let wanted = wanted.filter { !paused.contains($0.key) || $0.value.ask != nil }
        if let voice {
            next = voice
            count(others: wanted.filter { $0.key != voice.chat || voice.voice?.typing == true }, on: &next)
        } else {
            func waits(_ id: String) -> Bool { wanted[id]?.ask != nil }
            let newest = wanted.keys.max { (names[$0]?.since ?? .distantPast, $0) < (names[$1]?.since ?? .distantPast, $1) }
            if shown.map({ wanted[$0] == nil || !waits($0) && wanted.keys.contains(where: waits) }) != false { shown = wanted.keys.filter(waits).min() ?? newest }
            if let shown {
                next = wanted[shown]
                count(others: wanted.filter { $0.key != shown }, on: &next)
            } else if self.wanted.isEmpty, kept || Pref.on(Pref.follow), Pref.on(Pref.stay) { next = Self.ready }  // stays for whatever another device starts next
        }
        if let chat = next?.chat, let count = agents[chat], count > 0 { next?.agents = count }
        card.show(Pref.on(Pref.live) ? next : nil, may: !away || invited)
        if card.here { moving() }
    }

    private func count(others: [String: ReplyActivity.ContentState], on state: inout ReplyActivity.ContentState?) {
        guard !others.isEmpty else { return }
        state?.more = others.count
        state?.waits = others.values.contains { $0.ask != nil } ? true : nil
    }

    private static let ready = ReplyActivity.ContentState(status: "Ready", symbol: "circle.dotted")
    /// The card waits for work of other devices, and the app has to stay awake for that.
    private var following: Bool { card.here && (kept || Pref.on(Pref.follow)) && Pref.on(Pref.live) && Pref.on(Pref.stay) }

    /// While a button that you pressed outside the app is being carried out.
    func invite(keep: Bool) {
        invited = true
        kept = kept || keep
        card.welcome()
        refresh()
        keepAwake()
        Task { try? await Task.sleep(for: .seconds(25)); invited = false }
    }

    func prepare() {
        refresh()
        if resting, !following { quietSoon() }
    }

    func show(_ id: String, _ status: String, _ symbol: String, ask: String? = nil, percent: Int? = nil) {
        guard running.contains(id) || wanted[id] != nil else { return }
        var next = dressed(id, state(id, Pref.on(Pref.details) ? String(status.prefix(110)) : ask == nil ? "Working" : "Needs your approval", symbol, ask: ask, percent: percent))
        if next.word != nil, let now = wanted[id], now.word != nil { (next.pages, next.typed) = (now.pages, now.typed) }  // still at the same work: the line stays
        wanted[id] = next
        refresh()
    }

    /// Work that ended while the connection was down, so its ending was never heard.
    func missed(busy: Set<String>) -> Set<String> {
        for id in Array(wanted.keys) where !id.hasPrefix("image:") && !running.contains(id) {  // from a run that iOS ended
            if busy.contains(id) { running.insert(id) } else { forget(id) }
        }
        refresh()
        seenBusy.formUnion(running.intersection(busy))
        let done = seenBusy.subtracting(busy)
        let news = done.filter { (ended[$0]?.timeIntervalSinceNow ?? -60) < -5 }  // a list that was on its way when the reply ended
        done.forEach(finished)
        return news
    }

    func finished(_ id: String) {
        running.remove(id)
        seenBusy.remove(id)
        ended = ended.filter { $0.value.timeIntervalSinceNow > -60 }
        ended[id] = .now
        forget(id)
        if running.isEmpty { kept = false }
        refresh()
        if resting, !following { quietSoon() }
    }

    private func quietSoon() {
        Task {
            try? await Task.sleep(for: .seconds(4))  // the ending and its alert go out first
            if resting, !following { quiet() }
        }
    }

    private func forget(_ id: String) {
        wanted[id] = nil
        names[id] = nil
        thoughts[id] = nil
    }

    /// Pictures that are no longer being made.
    func onlyPictures(_ ids: Set<String>) {
        for id in Set(wanted.keys).union(running) where id.hasPrefix("image:") && !ids.contains(id) { finished(id) }
    }

    func endAll() {
        Set(wanted.keys).union(running).forEach(finished)
        voice = nil
        card.show(nil, may: false)
    }

    // MARK: staying awake

    func left() {
        away = true
        if grace == .invalid {  // short trips away: about half a minute in which the connection simply stays up
            grace = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.endGrace() } }
        }
        keepAwake()
    }

    func returned() {
        away = false
        endGrace()
        quiet()
        refresh()
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    func keepAwake() {
        guard away, !microphone(), !resting || following, Pref.on(Pref.stay) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
        }
        player?.play()
    }

    /// A call or another app took the sound away, and without it iOS pauses the app within seconds. iOS grants about half a minute more,
    /// in which the sound is tried again until it plays.
    private func holdOn() {
        guard away, !resting, holding == nil else { return }
        var time = UIBackgroundTaskIdentifier.invalid
        func done() { UIApplication.shared.endBackgroundTask(time); time = .invalid }
        time = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { self.holding?.cancel(); done() } }
        holding = Task {
            while !Task.isCancelled, away, !resting, player?.isPlaying != true {
                keepAwake()
                try? await Task.sleep(for: .seconds(1))
            }
            if time != .invalid { done() }
            holding = nil
        }
    }

    private func quiet() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        guard !microphone() else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Ten seconds of nothing, as a WAV file.
    private static let silence: Data = {
        let size = 160_000
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var wav = Data("RIFF".utf8)
        wav += bytes(UInt32(36 + size))
        wav += Data("WAVEfmt ".utf8)
        wav += bytes(UInt32(16))
        for value in [1, 1] as [UInt16] { wav += bytes(value) }
        for value in [8000, 16000] as [UInt32] { wav += bytes(value) }
        for value in [2, 16] as [UInt16] { wav += bytes(value) }
        wav += Data("data".utf8)
        wav += bytes(UInt32(size))
        wav += Data(count: size)
        return wav
    }()

    // MARK: alerts

    /// For something you are looking at anyway: no alert, only its sound.
    func play(_ chime: Chime) {
        guard Pref.on(Chime.inApp), !microphone(), comesFirst(chime) else { return }
        chime.play()
    }

    /// One sound per event: whatever is not more important than a sound of the last two seconds stays quiet.
    private func comesFirst(_ chime: Chime) -> Bool {
        guard chime.wanted else { return false }
        if let heard, heard.at.timeIntervalSinceNow > -2 {
            guard chime.weight > heard.chime.weight else { return false }
            if let soon, let quiet = soon.content.mutableCopy() as? UNMutableNotificationContent {
                quiet.sound = nil
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [soon.identifier])
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: soon.identifier, content: quiet, trigger: nil))
            }
        }
        soon = nil
        heard = (chime, .now)
        return true
    }

    func notify(_ chime: Chime, _ title: String, _ body: String, chat: String, name: String = "", ask: Ask? = nil, picture: Data? = nil) {
        guard Pref.on(ask == nil ? Pref.replies : Pref.approvals) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        let whole = Pref.on(Pref.details) ? ask?.whole : nil   // Approve is offered only next to everything that it allows
        content.body = Pref.on(Pref.details) ? whole ?? body : "Open Onyx to see it."
        if Pref.on(Pref.details) { content.subtitle = name }
        content.sound = comesFirst(chime) ? chime.alertSound : nil
        content.threadIdentifier = chat
        content.userInfo = ["chat": chat, "ask": ask?.id ?? ""]
        if let ask, !ask.isQuestion, whole != nil { content.categoryIdentifier = "ask" }
        if let picture, Pref.on(Pref.details) {
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
            if (try? picture.write(to: file)) != nil, let shown = try? UNNotificationAttachment(identifier: "picture", url: file) { content.attachments = [shown] }
        }
        // iOS delivers the less urgent ones a moment later, so that an approval right after them is the one you hear
        let later = content.sound != nil && ask == nil
        let request = UNNotificationRequest(identifier: ask.map { "ask-" + $0.id } ?? "done-" + chat, content: content,
                                            trigger: later ? UNTimeIntervalNotificationTrigger(timeInterval: 0.4, repeats: false) : nil)
        if later { soon = request }
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let chat = notification.request.content.userInfo["chat"] as? String ?? ""
        return await MainActor.run { looking(chat) } ? [] : [.banner, .list, .sound]
    }

    func answered(_ key: String) { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["ask-" + key]) }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let chat = info["chat"] as? String else { return }
        let action = response.actionIdentifier, key = info["ask"] as? String ?? ""
        if action == "approve" || action == "deny" { await LiveControl.handle?(.answer(chat: chat, key: key, ok: action == "approve")) }
        else if action == UNNotificationDefaultActionIdentifier { await MainActor.run { openChat?(chat) } }
    }
}
