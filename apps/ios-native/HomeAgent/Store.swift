// The app's state and its connection to the PC.
import AVFAudio
import Foundation
import Observation
import Security
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// The one connection, shared by the screens and by buttons pressed outside the app.
@MainActor let sharedStore = Store()

enum Session {  // the sign-in token, kept in the Keychain on this phone only
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: "session"]

    static var token: String? {
        get {
            #if DEBUG
            if let test = ProcessInfo.processInfo.environment["HOME_AGENT_SESSION"] { return test }  // the simulator's keyboard loses letters
            #endif
            var out: AnyObject?
            let ask = query.merging([kSecReturnData as String: true]) { $1 }
            guard SecItemCopyMatching(ask as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            SecItemAdd(query.merging([kSecValueData as String: Data(newValue.utf8),
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
    }
}

struct Attachment: Identifiable, Equatable {
    enum Kind: Equatable { case sending, sendingFile, picture(String), file(String), library(String, picture: Bool), media(Media) }
    let id = UUID()
    var kind: Kind  // `sending` and `sendingFile`: not on the PC yet
    let label: String
    var thumbnail: UIImage?
    var share = 0.0      // how much of it is there
    var failed: String?  // why it did not get there, for a message that has left the box
    var going: Bool { kind == .sending || kind == .sendingFile }
    var isPicture: Bool { kind == .sending || thumbnail != nil }
}

struct PCStats: Decodable {
    var busy: Bool?, task: Int?, generated: Double?
    var gpu, vramUsed, vramTotal, temperature, power, cpu, ramUsed, ramTotal: Double?
}

@MainActor @Observable
final class Store {
    enum Phase { case starting, signIn(setup: Bool), ready }

    /// The computer that Onyx runs on. When it is empty, the sign-in page asks for the address.
    private static let home = ""
    static var address: String {
        get { UserDefaults.standard.string(forKey: "server") ?? home }
        set { UserDefaults.standard.set(newValue, forKey: "server") }
    }
    static var base: URL {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["HOME_AGENT_URL"], let url = URL(string: test) { return url }
        #endif
        return URL(string: address) ?? URL(string: "https://onyx.invalid")!
    }
    var touring = false

    /// Tries another computer, and keeps its address only when Onyx answers there. Returns what went wrong.
    func use(_ typed: String) async -> String? {
        var words = typed.trimmingCharacters(in: CharacterSet(charactersIn: " /\n"))
        if !words.contains("://") { words = "https://" + words }
        guard let url = URL(string: words), let host = url.host(), url.scheme == "https" || ["localhost", "127.0.0.1"].contains(host) else { return "That is not an address. It looks like https://name.something.ts.net" }
        do {
            let (data, _) = try await net.data(from: url.appending(path: "status"))
            guard let status = try JSONSerialization.jsonObject(with: data) as? JSON, status["loggedIn"] is Bool else { return "Onyx does not answer there." }
            if words != Self.address { Session.token = nil }  // the sign-in of one computer is never shown to another
            Self.address = words
            await start()
            return nil
        } catch { return "Nothing answers there. Is that computer on, and is Tailscale connected here?" }
    }

    var phase = Phase.starting
    var unreachable = false
    var power: Power?                  // set while Onyx on the PC is off, or on its way there or back
    var powerProblem: String?
    var powerPercent: Int?             // how far the start is
    var restarting = false             // it comes back by itself
    var notice = ""
    var chats: [Chat] = []
    var busy: Set<String> = []
    var waiting: Set<String> = []
    var unread: Set<String> = []
    var threadID: String?
    var title = "New chat"
    var cwd = ""
    private(set) var timeline = Timeline()
    var items: [Item] { timeline.items }
    var growingUp = false    // older messages are being added above
    @ObservationIgnored private(set) var grownUp = 0  // how often that was done
    var outputFile: URL?     // a long output, opened by itself
    @ObservationIgnored private var askedEarlier = false
    @ObservationIgnored private var olderChats: [Chat] = []
    @ObservationIgnored private var chatsNext: String?
    @ObservationIgnored private var forking = false
    @ObservationIgnored private let shelf = MediaShelf()
    var working = false
    var loadingChat = false
    var thinking = ""        // the end of what it is thinking, while nothing else is shown
    var usage: Usage?
    var doing: String?       // what is really going on, when that is known
    private(set) var paused: Set<String> = []  // chats held back by hand
    var voicePerson: String?           // "female" or "male", for all devices; nil until the PC says it can do both
    var defaultModel: String?          // "chat", "coding" or "last"; nil until the PC says it can keep one
    var think: Think?                  // how long the chat model takes in this chat; nil until the PC knows about it
    var defaultThink: Think?
    var pins: Pins?                    // nil on a PC that cannot pin, edit or delete yet
    /// The sign-in window on the PC. Its key goes only to the device that asked for the window.
    func signInFrame(_ key: String, after: Int) async throws -> (Data, URLResponse) {
        var r = request("signin/frame", query: [.init(name: "after", value: String(after))])
        r.setValue(key, forHTTPHeaderField: "X-Key")
        r.timeoutInterval = 30
        return try await net.data(for: r)
    }
    #if os(iOS)
    var pages: [String: LiveBrowser] = [:]
    @ObservationIgnored private var asked: [String: Int] = [:]
    var browsing = false                              // the browser of the chat is on the screen
    var ownPages = false                              // in it, your own pages instead of the AI's
    func frame(_ thread: String, after: Int) async throws -> (Data, URLResponse) {
        var r = request("browser/frame", query: [.init(name:"threadId", value:thread), .init(name:"after", value:String(after))])
        r.timeoutInterval = 30
        return try await net.data(for:r)
    }
    #endif
    /// Chats that have a page open in the browser on the PC, and what the AI is doing there.
    var surfing: [String: String] = [:]
    /// Chats that are being deleted right now. True once the PC has said so itself.
    var leaving: [String: Bool] = [:]
    @ObservationIgnored lazy var vault: Vault = {
        #if os(macOS)
        let name = Host.current().localizedName ?? "Mac"
        #else
        let name = UIDevice.current.name
        #endif
        let value = Vault(name: name) { [weak self] message in self?.send(message) }
        #if os(macOS)
        value.computer = Hub.deviceID
        #endif
        value.browse = { [weak self] thread, url in self?.takeBrowser(thread, url) }
        return value
    }()
    @ObservationIgnored lazy var places = Whereabouts(id: Self.device) { [weak self] in self?.send($0) }
    var memory: Memory?
    @ObservationIgnored lazy var more = More(self)
    @ObservationIgnored lazy var desk = Desk(self)
    @ObservationIgnored lazy var projects = Projects(self)
    @ObservationIgnored lazy var selecting = Selecting(self)
    @ObservationIgnored var pastes = Pastes()
    var rights: Rights?  // what every chat may do; nothing when the PC does not know these settings
    var remembered: [Remembered] = []  // what this chat saved to memory, with Undo
    var editing: Editing?
    var waitingLines: [String: Waiting] = [:]
    var sentCount = 0                  // goes up with every message sent, so that the chat shows its end
    var foundAnswer: FoundAnswer?
    var savedMedia: Set<String> = []
    var wantedPictures = ""            // what /pictures was typed with
    @ObservationIgnored private var sentEdit: Editing?       // until the PC has taken the chat back
    @ObservationIgnored private var editRound = 0
    let typing = Typing()
    let spark = Spark()
    var devices: [Device] = []
    var saved: String?                 // why this chat can only be read right now
    var remote: (device: String, text: String)?      // what a command on another computer prints
    @ObservationIgnored private var home: Home?
    var personal: Personal?            // nil until the PC has sent it
    var asks: [Ask] = []
    var openAsks: [Ask] = []                          // the same of all chats, for the card that drops down
    var laidBy: Set<String> = []                      // of these, the ones you have pushed away
    @ObservationIgnored private var readingLine: String?
    var models: [ModelChoice] = []
    var model: String?
    var switching: String?
    var directory: Directory?
    var draft = ""
    var temporary = false        // the open chat is not saved anywhere
    var attachments: [Attachment] = []
    var uploading = 0
    /// A message that goes out as soon as its pictures are on the PC: its chat, and whether it waits for the end of the reply.
    @ObservationIgnored private var sendWhenReady: (chat: String?, later: Bool)?
    var sendingPictures: Bool { attachments.contains(where: \.going) }
    var outgoing: [Outgoing] = []
    #if DEBUG
    @ObservationIgnored private var failedOnce = false
    #endif
    @ObservationIgnored private var loads: [UUID: @MainActor () async -> String?] = [:]  // how each one gets to the PC, also a second time
    private(set) var found: (words: String, chats: [Chat])?
    private(set) var titleBegan: [String: Date] = [:]  // chats whose new title is being written
    @ObservationIgnored private var searching = ""
    @ObservationIgnored private var foundNext: String?
    @ObservationIgnored private var searchWait: Task<Void, Never>?
    var fullAccess = false
    var showImages = false
    @ObservationIgnored private var freshFor: String?   // the empty chat on screen restarts once this model is loaded
    var pictures: [Picture] = []
    var imagesReady = true
    var library: [LibraryItem]?        // nil until the PC has answered
    var libraryHits: LibraryHits?
    @ObservationIgnored private var librarySeq = 0
    var shape = "square"

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var generation = 0       // which connection a callback belongs to
    @ObservationIgnored private var pendingOpens = 0     // only the last chat asked for is shown
    @ObservationIgnored private var deltas: [String: String] = [:]
    @ObservationIgnored private var outputs: [String: String] = [:]
    @ObservationIgnored private var thoughts = ""
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var active = true
    private(set) var caughtUp = 0            // goes up when an open chat came anew from the PC with other messages in it
    @ObservationIgnored private var heard = false       // the current connection has answered
    @ObservationIgnored private var lastReply: [String: String] = [:]
    @ObservationIgnored private var toolTitles: [String: String] = [:]
    @ObservationIgnored private let cache = NSCache<NSString, UIImage>()
    @ObservationIgnored let background = Background()
    @ObservationIgnored private let net: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    var otherUnread: Bool { chats.contains { $0.id != threadID && unread.contains($0.id) } }
    /// Said in the message box, which waits until the model is there. Pictures do not need it.
    var loadingModel: String? { switching != nil && !showImages ? "Loading " + modelLabel + "…" : nil }
    var modelLabel: String { models.first { $0.id == (switching ?? model) }?.label ?? "Onyx" }

    // MARK: connection

    /// Tells the PC which connection belongs to this app, so that it notices when iOS has paused it.
    private static let device: String = {
        if let known = UserDefaults.standard.string(forKey: "deviceMark") { return known }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: "deviceMark")
        return new
    }()

    private func request(_ path: String, method: String = "GET", type: String? = nil, query: [URLQueryItem] = []) -> URLRequest {
        var url = Self.base.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var r = URLRequest(url: url)
        r.httpMethod = method
        if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        if let token = Session.token { r.setValue("session=" + token, forHTTPHeaderField: "Cookie") }
        return r
    }

    /// A sentence in the voice that the PC makes. Nothing when the PC cannot, or takes too long to be a conversation.
    func voice(_ words: String) async -> Data? {
        var r = request("say", method: "POST", type: "application/json")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["text": words])
        r.timeoutInterval = 12
        guard let (data, answer) = try? await net.data(for: r), (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    func start() async {
        #if DEBUG
        let given = ProcessInfo.processInfo.environment["HOME_AGENT_URL"] != nil
        #else
        let given = false
        #endif
        if Self.address.isEmpty, !given { phase = .signIn(setup: false); return }
        retry?.cancel()
        do {
            let (data, _) = try await net.data(for: request("status"))
            guard let status = try JSONSerialization.jsonObject(with: data) as? JSON else { throw URLError(.cannotParseResponse) }
            if status["loggedIn"] as? Bool == true, let now = (status["power"] as? String).flatMap(Power.init) {
                withAnimation(.snappy) {
                    power = now
                    powerPercent = status["percent"] as? Int
                    restarting = status["restart"] as? Bool ?? false
                    (unreachable, phase) = (true, .ready)
                }
                powerProblem = (status["problem"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                wait(now == .off ? 2 : 1)
                return
            }
            unreachable = false
            if power != nil { withAnimation(.snappy) { power = nil; powerPercent = nil; restarting = false } }
            if status["loggedIn"] as? Bool == true { connect() } else { phase = .signIn(setup: status["needsSetup"] as? Bool ?? false) }
        } catch is CancellationError {
        } catch { lost() }
    }

    func signIn(code: String, passcode: String) async -> String? {
        do {
            var r = request("login", method: "POST", type: "application/json")
            r.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "passcode": passcode])
            let (data, response) = try await net.data(for: r)
            let body = try JSONSerialization.jsonObject(with: data) as? JSON ?? [:]
            if let error = body["error"] as? String { return error }
            guard let http = response as? HTTPURLResponse, let header = http.value(forHTTPHeaderField: "Set-Cookie"),
                  let pair = header.split(separator: ";").first(where: { $0.hasPrefix("session=") }) else { return "The PC did not sign you in." }
            Session.token = String(pair.dropFirst("session=".count))
            WidgetBridge.share()
            if case .signIn(setup: true) = phase { touring = true }  // the first time
            await start()
            return nil
        } catch { return "Can't reach your PC. Is Tailscale connected?" }
    }

    private func connect() {
        socket?.cancel(with: .goingAway, reason: nil)
        generation += 1
        heard = false
        pendingOpens = 0
        var parts = URLComponents(url: Self.base.appending(path: "ws"), resolvingAgainstBaseURL: false)!
        parts.scheme = Self.base.scheme == "http" ? "ws" : "wss"
        var r = request("ws")
        parts.queryItems = [.init(name: "device", value: Self.device)]
        r.url = parts.url
        let task = net.webSocketTask(with: r)
        task.maximumMessageSize = 256 * 1024 * 1024  // long chats arrive as one message
        socket = task
        task.resume()
        listen(task, generation)
        phase = .ready
        send(["op": "visible", "on": active])
        send(["op": "list"])
        send(["op": "images"])
        send(["op": "personal"])
        vault.connected()
        places.tell()
        if let id = threadID ?? UserDefaults.standard.string(forKey: "thread") { open(id, keepScreen: threadID == id) } else { newChat(in: nil) }
    }

    nonisolated private func listen(_ task: URLSessionWebSocketTask, _ mine: Int) {
        task.receive { [weak self] result in  // runs off the main thread, so big chats are read there
            switch result {
            case .success(let message):
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let raw): data = raw
                @unknown default: data = Data()
                }
                let parsed = Parser.parse(data)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.generation == mine else { return }
                        self.unreachable = false
                        if !self.heard { self.heard = true; self.sendComplete() }
                        #if DEBUG
                        if Storm.on { return }
                        #endif
                        if let parsed { self.receive(parsed) }
                    }
                }
                self?.listen(task, mine)
            case .failure:
                DispatchQueue.main.async { MainActor.assumeIsolated { if self?.generation == mine { self?.lost() } } }
            }
        }
    }

    /// Looks again a little later, while Onyx is off or starting.
    private func wait(_ seconds: Double) {
        retry = Task {
            try? await Task.sleep(for: .seconds(active ? seconds : 20))
            guard !Task.isCancelled else { return }
            retry = nil
            await start()
        }
    }

    /// What is running on the PC now, by name.
    func atWork() async -> [String] { await askPower(["on": false, "when": "ask"])?["busy"] as? [String] ?? [] }

    /// Starts Onyx on the PC or shuts it down. Returns what went wrong.
    @discardableResult func setPower(_ on: Bool, when: String = "now", restart: Bool = false) async -> String? {
        guard let answer = await askPower(["on": on, "when": when, "restart": restart]) else { return "Can't reach your PC." }
        if let error = answer["error"] as? String { return error }
        withAnimation(.snappy) {
            power = (answer["power"] as? String).flatMap(Power.init)
            powerPercent = nil
            restarting = restart
        }
        if socket == nil { retry?.cancel(); wait(1) }
        return nil
    }

    private func askPower(_ body: JSON) async -> JSON? {
        var r = request("power", method: "POST", type: "application/json")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await net.data(for: r) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? JSON
    }

    private func lost() {
        socket = nil
        #if os(iOS)
        pages.removeAll()
        #endif
        generation += 1
        retry?.cancel()
        retry = Task {
            try? await Task.sleep(for: .seconds(active ? 1 : background.running.isEmpty ? 20 : 5))
            guard !Task.isCancelled else { return }
            if active { unreachable = true }
            retry = nil  // start() cancels a waiting retry, which must not be this one
            await start()
        }
    }

    #if DEBUG
    /// A made-up message of the PC, for tests.
    func feed(_ message: JSON) {
        if let data = try? JSONSerialization.data(withJSONObject: message), let parsed = Parser.parse(data) { receive(parsed) } else { print("STORM not understood:", message["type"] ?? "-") }
    }
    #endif

    func send(_ message: JSON) {
        #if DEBUG
        if Storm.on { return }
        #endif
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    func sceneChanged(_ now: ScenePhase) {
        switch now {
        case .active:
            active = true
            background.returned()
            send(["op": "visible", "on": true])
            send(["op": "list"])  // what other devices started meanwhile
            if let threadID { send(["op": "seen", "threadId": threadID]) }
            check()
        case .background:
            active = false
            WidgetBridge.share()  // a new color or alert setting reaches the widgets
            send(["op": "visible", "on": false])
            background.left()
        default: break
        }
    }

    /// After a pause the connection may be dead without saying so.
    private func check() {
        guard case .ready = phase else { Task { await start() }; return }
        guard let socket else { Task { await start() }; return }
        let mine = generation
        let answered = Flag()
        socket.sendPing { error in if error == nil { answered.set() } }
        Task {
            try? await Task.sleep(for: .seconds(2))
            if !answered.isSet && mine == generation { await start() }
        }
    }

    #if os(iOS)
    /// A chat that another device has just started is busy before it is in the list. Helpers never get there, so this asks only three times.
    private func lookAgain(_ unknown: Set<String>) {
        asked = asked.filter { unknown.contains($0.key) }
        let fresh = unknown.filter { asked[$0, default: 0] < 3 }
        guard !fresh.isEmpty else { return }
        fresh.forEach { asked[$0, default: 0] += 1 }
        Task { try? await Task.sleep(for: .seconds(1)); send(["op": "list"]) }
    }
    #endif

    // MARK: messages from the PC

    private func receive(_ message: Incoming) {
        switch message {  // the widgets show these; approvals and endings are worth a refresh while the app is away
        case .ask, .answered, .turnCompleted, .imageDone, .imageFailed: WidgetBridge.learned(important: true)
        case .chats, .model, .turnStarted, .renamed, .archived, .images: WidgetBridge.learned()
        default: break
        }
        switch message {
        case let .chats(list, next, page, busy, waiting, unread):
            if page != nil {  // an older part of the list
                olderChats += list.filter { new in !olderChats.contains { $0.id == new.id } }
                chatsNext = next
            } else if olderChats.isEmpty { chatsNext = next }
            let newest = page == nil ? list : chats, ids = Set(newest.map(\.id))
            withAnimation(.snappy) { chats = newest + olderChats.filter { !ids.contains($0.id) }; self.busy = busy; self.waiting = waiting; self.unread = unread }
            if title == "New chat", let name = list.first(where: { $0.id == threadID })?.name { title = name }
            for id in background.missed(busy: busy) where !active { alert(.complete, "Reply ready", lastReply[id] ?? "Your chat finished.", id) }
            #if os(iOS)
            background.follow(chats.filter { busy.contains($0.id) }.map { ($0.id, $0.name, waiting.contains($0.id), $0.since) })  // helpers are not in the list
            if page == nil { lookAgain(busy.subtracting(chats.map(\.id))) }
            #endif
        case let .model(current, available, switching):
            models = available; model = current; self.switching = switching
            if let wanted = freshFor, switching == nil, current == wanted {
                freshFor = nil
                if items.isEmpty, !showImages, !temporary { newChat(in: nil) }
            }
        case let .directory(value): directory = value
        case let .conversation(value):
            pendingOpens = max(0, pendingOpens - 1)
            guard pendingOpens == 0 else { return }
            arrived(with: value.items, in: value.id)
            let same = threadID == value.id
            threadID = value.id
            UserDefaults.standard.set(value.id, forKey: "thread")
            title = value.title; cwd = value.cwd; working = value.busy; usage = value.usage; temporary = value.temporary
            deltas = [:]; outputs = [:]; quietThoughts()
            let first = timeline.items.first?.id, count = timeline.items.count
            timeline.adopt(value.items, cursor: value.earlier, sameChat: same)
            if same, count > 0, first != timeline.items.first?.id || count != timeline.items.count { caughtUp += 1 }
            #if DEBUG
            SpeedMeter.shared.arrived(value.items.count)
            #endif
            askedEarlier = false
            asks = []; remote = nil; home = value.home
            let place = value.home?.name ?? "That computer"
            saved = !value.readOnly ? nil : value.offline ? place + " is offline. This is the last saved state." : place + " doesn't let other devices control its chats. You can switch that on there."
            think = value.think ?? defaultThink
            if !same { remembered = []; typing.clear(); leaveEdit(); more.chatChanged() }
            fullAccess = (value.mode ?? savedModes[value.id]) == "full"
            if value.mode == nil, savedModes[value.id] == nil, value.items.isEmpty, Pref.on(Pref.newFull) { setAccess(full: true) }
            if items.isEmpty { withAnimation(.easeOut(duration: 0.2)) { loadingChat = false } } else { loadingChat = false }
            send(["op": "list"])
        case let .earlier(id, older, cursor):
            askedEarlier = false
            guard id == threadID else { return }
            timeline.addEarlier(older, cursor: cursor)
            showEarlier()
        case let .fullOutput(id, item, text):
            guard id == threadID else { return }
            let file = FileManager.default.temporaryDirectory.appending(path: "Output \(item.suffix(8)).txt")
            if (try? Data(text.utf8).write(to: file)) != nil { outputFile = file }
        case let .forked(_, to):
            guard forking, !to.isEmpty else { return }
            forking = false
            drawerOpen = false
            open(to)
            notice = model == "coding" ? "Both chats work in the same folder." : ""
        case let .ask(ask):
            if ask.thread == threadID, !asks.contains(where: { $0.id == ask.id }) { withAnimation(.snappy) { asks.append(ask) } }
            guard !openAsks.contains(where: { $0.id == ask.id }) else { return }  // the PC tells it again after a new connection
            openAsks.append(ask)
            send(["op": "list"])
            if let id = ask.thread {
                let brief = ask.isFileChange ? ask.itemID.flatMap { toolTitles[$0] } ?? ask.brief : ask.brief
                background.show(id, brief, ask.isQuestion ? "questionmark.bubble" : "hand.raised.fill", ask: ask.isQuestion ? nil : ask.id)
                alert(ask.isQuestion ? .question : .approval, ask.headline, brief, id, ask: ask)
            }
        case let .answered(key):
            withAnimation(.snappy) { asks.removeAll { $0.id == key }; openAsks.removeAll { $0.id == key } }
            background.answered(key)
        case let .searched(words, chats, next, page):
            guard words == searching else { return }
            let before = page == nil ? [] : found?.chats ?? []
            withAnimation(.snappy) { found = (words, before + chats.filter { new in !before.contains { $0.id == new.id } }) }
            foundNext = next
        case let .renamed(id, name, made):
            if made { titled(id, name) }
            if id == threadID { title = name }
            send(["op": "list"])
        case let .browsing(open): withAnimation(.snappy) { surfing = open }
        case let .deleting(id, on): withAnimation(.snappy) { leaving[id] = on ? true : nil }
        case let .archived(id), let .deleted(id):
            withAnimation(.snappy) { leaving[id] = nil; chats.removeAll { $0.id == id } }
            olderChats.removeAll { $0.id == id }
            if id == threadID { newChat(in: nil) }
            send(["op": "list"])
        case .relist: send(["op": "list"])
        case let .turnStarted(id):
            if id == threadID { working = true; typing.clear() }
            send(["op": "list"])
        case let .turnCompleted(id, error, interrupted):
            openAsks.removeAll { $0.thread == id }
            if id == threadID {
                flush()
                doing = nil; remote = nil
                quietThoughts()
                withAnimation(.snappy) { working = false; asks = [] }
                if let error { notice = error } else if !interrupted { suggestReplies() }
                if active { send(["op": "seen", "threadId": id]) }
            }
            if !interrupted { alert(error == nil ? .complete : .error, error == nil ? "Reply ready" : "Stopped with an error", error ?? lastReply[id] ?? "Your chat finished.", id) }
            lastReply[id] = nil
            toolTitles = [:]
            background.finished(id)
            send(["op": "list"])
        case let .ideas(mode, greetings, ideas, words): spark.add(mode, greetings: greetings, ideas: ideas, words: words)
        case let .personal(value): personal = value
        case let .devices(list):
            withAnimation(.snappy) { devices = list }
            if saved != nil, let threadID, let now = list.first(where: { $0.id == home?.id }), now.online, now.steer { open(threadID, keepScreen: true) }
        case let .locate(ask): places.answer(ask)
        case let .deviceOutput(id, device, text):
            guard id == threadID else { return }
            remote = (device, String(((remote?.device == device ? remote!.text : "") + text).suffix(600)))
        case let .reflex(news): sharedReflex.heard(news)
        case let .settings(model, way, person, allowed):
            voicePerson = person ?? voicePerson
            Narrator.male = voicePerson == "male"
            rights = allowed ?? rights
            defaultModel = model ?? defaultModel
            if let way { defaultThink = way; if think == nil || threadID == nil && !temporary { withAnimation(.snappy) { think = way } } }
        case let .pins(value): withAnimation(.snappy) { pins = value }
    #if os(iOS)
        case let .webPage(data):
            if let raw = try? JSONSerialization.jsonObject(with:data) as? JSON, let id = raw["threadId"] as? String {
                pages[id] = LiveBrowser(raw)
            }
    #endif
        case let .vault(data):
            let asking = vault.fill?.ask, waiting = vault.joins.count
            vault.receive(data)
            if let fill = vault.fill, fill.ask != asking {
                hideForBox()
                if !active { alert(.question, fill.isCode ? "Needs a code" : "Needs a sign-in", fill.want.isEmpty ? fill.address : fill.want, fill.thread) }
            }
            if vault.joins.count > waiting, vault.member, panel == nil, vault.fill == nil { panel = .vault }  // another device of yours asks to come in
        case let .more(data): more.receive(data)
        case let .memory(value):
            memory = value
            let known = Set(value.notes.map(\.id))
            if remembered.contains(where: { !$0.forgot && !known.contains($0.id) }) { withAnimation(.snappy) { remembered.removeAll { !$0.forgot && !known.contains($0.id) } } }
        case .remembered(let id, var note):
            guard id == threadID else { return }  // the PC sends it again when that chat is opened
            note.turn = note.turn ?? timeline.items.last { if case .user = $0.kind { $0.turn != nil } else { false } }?.turn
            withAnimation(.snappy) { remembered.removeAll { $0.id == note.id }; remembered.append(note) }
        case let .suggestion(id, text): if id == threadID, !working { typing.offer(text) }
        case let .think(id, way): if id == threadID { withAnimation(.snappy) { think = way } }
        case let .foundPictures(answer): foundAnswer = answer
        case let .librarySaved(id): withAnimation(.snappy) { _ = savedMedia.insert(id) }
        case let .reverted(id, turn):
            guard id == threadID else { return }
            sentEdit = nil
            if !withAnimation(.snappy, { timeline.cut(from: turn) }) { open(id, keepScreen: true) }
            sentCount += 1
        case let .modelWait(id, why):
            let words = why.map { $0 == "picture" ? "Waiting until the picture is done" : $0 == "loading" ? "Loading the model" : "Waiting for another chat" }
            background.show(id, words ?? "Thinking", why == nil ? "ellipsis" : "hourglass")
            guard id == threadID, working else { return }
            doing = words
        case let .waiting(id, line):
            withAnimation(.snappy) {
                if id.isEmpty { waitingLines = [:] }  // just connected: what still waits comes next
                else { waitingLines[id] = line.messages.isEmpty ? nil : line }
                if !line.messages.isEmpty { arrived(in: id) }
            }
        case let .reading(id, percent, words):
            let line = words.map { words in percent.map { "\(words), \($0)%" } ?? words }
            background.show(id, line ?? "Thinking", "ellipsis")
            if id == threadID, working, line != nil || doing == readingLine { (doing, readingLine) = (line, line) }
        case let .openAsks(keys):
            withAnimation(.snappy) { openAsks.removeAll { !keys.contains($0.id) } }
        case let .item(id, item, started):
            if case .user = item.kind { arrived(in: id) }
            describe(item, id)
            guard id == threadID else { return }
            if case let .tool(icon, title, _) = item.kind, started { doing = icon == Parser.compacted ? "Making room" : icon == "terminal" ? "Running a command" : title } else { doing = nil }
            deltas[item.id] = nil
            outputs[item.id] = nil
            quietThoughts()
            if started, case .tool(Parser.compacted, _, _) = item.kind { return }  // its line comes when it is over
            if items.contains(where: { $0.id == item.id }) { timeline.put(item) } else { withAnimation(.snappy(duration: 0.3)) { timeline.put(item) } }
        case let .delta(id, item, text):
            guard id == threadID else { return }
            if !thoughts.isEmpty { quietThoughts() }
            if doing != nil { doing = nil }
            deltas[item, default: ""] += text
            scheduleFlush()
        case let .output(id, item, text):
            guard id == threadID else { return }
            outputs[item, default: ""] += text
            scheduleFlush()
        case let .thought(id, text): background.thinks(id, text)
        case let .thinking(id, text):
            guard id == threadID, working else { return }
            thoughts = String((thoughts + text).suffix(600))
            background.thinks(id, text)
            scheduleFlush()
        case let .usage(id, value): if id == threadID { withAnimation { usage = value } }
        case let .libraryHits(value): if value.seq == librarySeq { withAnimation(.snappy) { libraryHits = value } }
        case let .library(items): withAnimation(.snappy) { library = items }
        case let .failure(id, text):
            guard id == nil || id == threadID else { return }
            if let sent = sentEdit { undoEdit(sent) }  // the chat is still as it was
            if id == nil, pendingOpens > 0 {
                pendingOpens -= 1
                loadingChat = pendingOpens > 0
                // a chat that was never used is not saved, so it cannot be reopened
                if text.range(of: "not found|no rollout|is archived", options: [.regularExpression, .caseInsensitive]) != nil {
                    newChat(in: nil)
                    return
                }
            }
            notice = text
        case let .images(ready, all):
            imagesReady = ready
            withAnimation(.snappy) { pictures = all }
            for job in all where job.percent != nil { background.began("image:" + job.id, title: job.prompt.isEmpty ? "Changing a picture" : job.prompt, status: "Drawing", symbol: "photo") }
            background.onlyPictures(Set(all.filter { $0.percent != nil }.map { "image:" + $0.id }))
        case let .imageJob(id, percent, stage, preview):
            guard let place = pictures.firstIndex(where: { $0.id == id }) else { return }
            pictures[place].percent = percent; pictures[place].stage = stage; pictures[place].preview = preview
            background.show("image:" + id, stage, "photo", percent: percent)
        case let .transfer(from, stage, to, problem):
            if let to {
                notice = ""
                background.began(to, title: "Transferred chat")
                if threadID == from, !showImages { open(to) }
                if !active { background.notify(.complete, "Transferred", "The new chat has started working.", chat: to) } else { background.play(.complete) }
            } else if let problem { notice = problem } else { notice = stage + "…" }
        case let .mode(id, mode): if id == threadID { withAnimation(.snappy) { fullAccess = mode == "full" } }
        case let .imageDone(id):
            if looking(at: "image:" + id) { background.play(.complete); return }
            let prompt = pictures.first { $0.id == id }?.prompt ?? ""
            Task {
                let image = await picture(id)
                background.notify(.complete, "Picture ready", prompt.isEmpty ? "Your changes are done." : prompt, chat: "image:" + id, picture: image?.pngData())
            }
        case let .imageFailed(id, text):
            notice = text
            if looking(at: "image:" + id) { background.play(.error) } else { background.notify(.error, "Picture failed", text, chat: "image:" + id) }
        }
    }

    /// What the chat is doing right now, for the Live Activity; its last words, for the alert.
    private func describe(_ item: Item, _ chat: String) {
        switch item.kind {
        case .user: background.show(chat, "Thinking", "ellipsis")
        case .agent(let text):
            if !text.isEmpty { lastReply[chat] = String(text.replacing(/[#*`>_]/, with: "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)) }
            background.show(chat, "Writing the reply", "text.alignleft")
        case let .tool(icon, title, _):
            toolTitles[item.id] = title
            background.show(chat, icon == "terminal" ? "Running " + title : title, icon)
        }
    }

    /// Whether you see this chat, or for "image:..." the pictures, right now.
    func looking(at id: String) -> Bool { active && (id.hasPrefix("image:") ? showImages : id == threadID && !showImages) }

    /// The next thing that waits for your yes and that you cannot see, because another chat or the browser is in front of it.
    var drop: Ask? {
        openAsks.first { ask in !laidBy.contains(ask.id) && (ask.thread != threadID || covered) && (ask.thread == threadID || chats.contains { $0.id == ask.thread }) }
    }
    private var covered: Bool {
        #if os(iOS)
        if browsing { return true }
        #endif
        return panel != nil || showImages
    }
    private var dropsShow: Bool {
        #if os(iOS)
        active
        #else
        active && panel == nil
        #endif
    }

    /// Shows the chat of a request, with everything else out of the way.
    func see(_ ask: Ask) {
        #if os(iOS)
        browsing = false
        #endif
        (panel, showImages) = (nil, false)
        if let id = ask.thread, id != threadID { show(id) }
    }

    private func alert(_ chime: Chime, _ headline: String, _ body: String, _ thread: String, ask: Ask? = nil) {
        // helper agents are not in the list, so they stay quiet
        guard chats.contains(where: { $0.id == thread }) || thread == threadID || background.running.contains(thread) else { return }
        if looking(at: thread) || ask != nil && dropsShow { background.play(chime); return }  // the card in the app is enough
        if sharedTalk.speaks(for: thread), ask == nil { return }  // you hear the answer
        background.notify(chime, headline, body, chat: thread, name: chats.first { $0.id == thread }?.name ?? "", ask: ask)
    }

    // MARK: buttons on alerts and Live Activities

    /// These can arrive while iOS had paused the app, so the connection is checked first.
    func control(_ action: LiveAction) async {
        if UIApplication.shared.applicationState == .background { active = false }
        guard await connected() else {
            background.notify(.error, "Could not reach your PC", "Open Onyx and try again.", chat: "")
            return
        }
        switch action {
        case .stop(let id):
            if id.hasPrefix("image:") { send(["op": "imagineStop", "id": String(id.dropFirst(6))]) } else { send(["op": "stop", "threadId": id]) }
            background.show(id, "Stopping", "stop.fill")
        case let .answer(chat, key, ok):
            send(["op": "answer", "key": key, "ok": ok, "text": ""])
            withAnimation(.snappy) { asks.removeAll { $0.id == key } }
            background.show(chat, ok ? "Approved" : "Denied", ok ? "checkmark" : "xmark")
        }
        try? await Task.sleep(for: .milliseconds(600))  // let it leave before iOS pauses the app again
    }

    private func connected() async -> Bool {
        if let socket {
            let answered = Flag()
            socket.sendPing { error in if error == nil { answered.set() } }
            for _ in 0..<20 where !answered.isSet { try? await Task.sleep(for: .milliseconds(100)) }
            if answered.isSet { return true }
        }
        await start()
        for _ in 0..<80 where !heard { try? await Task.sleep(for: .milliseconds(100)) }
        return heard
    }

    #if os(iOS)
    /// Something started outside the app: Control Center, the Lock Screen, the Action button, Siri.
    func begin(_ what: Outside) async -> String? {
        let hidden = UIApplication.shared.applicationState == .background
        if hidden { active = false; background.left() }
        if what == .talk, sharedTalk.shown { sharedTalk.stop(); return nil }
        if what == .type, sharedVoice.state != .off { await sharedVoice.finish(); return nil }
        if what != .card, AVAudioApplication.shared.recordPermission != .granted { return "Open Onyx once and allow the microphone." }
        background.invite(keep: what == .card)
        guard await connected() else { return "Your PC can't be reached. Is Tailscale connected?" }
        if what == .card { send(["op": "list"]); return nil }
        showImages = false
        if what == .talk, hidden, !timeline.items.isEmpty || threadID == nil { newChat(in: nil) }
        for _ in 0..<80 where threadID == nil || loadingChat { try? await Task.sleep(for: .milliseconds(100)) }
        guard threadID != nil else { return "No chat could be opened." }
        if what == .talk { sharedTalk.start(self) } else { await sharedVoice.start(self) }
        for _ in 0..<40 where !OpenMic.shared.on { try? await Task.sleep(for: .milliseconds(100)) }  // iOS counts it as pressed only until this returns
        return OpenMic.shared.on ? nil : notice.isEmpty ? "The microphone did not start." : notice
    }

    /// iOS woke the app because a chat has ended on the PC, or because the PC has not heard from this app for a while (see Waker).
    /// The list of chats that comes now ends the Live Activities or brings them up to date.
    func woken() async {
        guard UIApplication.shared.applicationState != .active else { return }
        active = false
        background.left()  // a run that began in the background was never told that it is there
        guard await connected() else { return }
        send(["op": "list"])
        try? await Task.sleep(for: .seconds(4))
        for _ in 0..<16 where !background.running.isEmpty && !active { try? await Task.sleep(for: .seconds(1)) }  // some news even if iOS does not let the app stay
    }

    func ending(of chats: Set<String>) -> URLRequest {
        var r = request("ended", query: [.init(name: "chats", value: chats.sorted().joined(separator: ",")), .init(name: "device", value: Self.device)])
        r.timeoutInterval = 90
        return r
    }
    #endif

    func link(_ url: URL) {
        WidgetBridge.go(url, self)  // waits for the connection when the app was not running
    }

    /// From an alert: "image:…" goes to the pictures, anything else is a chat.
    func show(_ id: String) {
        drawerOpen = false
        if id.hasPrefix("image:") { showImages = true } else if !id.isEmpty { open(id) }
    }

    func signOut() {
        vault.close()
        (openAsks, laidBy) = ([], [])
        #if os(iOS)
        pages.removeAll()
        #endif
        Session.token = nil
        WidgetBridge.share()
        retry?.cancel()
        generation += 1
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        background.endAll()
        cache.removeAllObjects()
        Task { await shelf.empty() }
        threadID = nil; timeline.clear(); chats = []; olderChats = []; chatsNext = nil; pictures = []; library = nil; personal = nil; memory = nil; pins = nil; think = nil; defaultThink = nil; remembered = []; typing.clear(); leaveEdit(); devices = []; saved = nil; remote = nil; panel = nil; drawerOpen = false; showImages = false
        phase = .signIn(setup: false)
    }

    // MARK: library

    /// A PC that does not know the library yet says nothing useful, so after a moment it counts as empty.
    func loadLibrary() async {
        send(["op": "library"])
        try? await Task.sleep(for: .seconds(6))
        if !Task.isCancelled, library == nil { library = [] }
    }

    func searchLibrary(_ query: String) {
        librarySeq += 1
        send(["op": "librarySearch", "query": query, "seq": librarySeq])
    }

    func libraryThumb(_ item: LibraryItem) async -> UIImage? {
        let key = "library:" + item.id as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let (data, response) = try? await net.data(for: request("library/" + item.id, query: [URLQueryItem(name: "thumb", value: "1")])),
              (response as? HTTPURLResponse)?.statusCode == 200, let image = await UIImage(data: data)?.byPreparingForDisplay() else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// Fetched into a temporary folder under its own name, for looking at it and for sharing.
    func fileRequest(_ thread: String, _ path: String) -> URLRequest { request("look/file", query: [.init(name: "threadId", value: thread), .init(name: "path", value: path)]) }
    func download(_ ask: URLRequest) async throws -> (URL, URLResponse) { try await net.download(for: ask) }

    func libraryFile(_ item: LibraryItem) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "library/" + item.id)
        let file = folder.appending(path: item.name.replacing(/[\/:]/, with: "-"))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard let (loaded, response) = try? await net.download(for: request("library/" + item.id)), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try FileManager.default.moveItem(at: loaded, to: file) } catch { return nil }
        return file
    }

    func attach(_ item: LibraryItem, _ thumbnail: UIImage?) -> Bool {
        let same = attachments.filter { if case .library = $0.kind { true } else { false } }
        guard same.count < 8 else { notice = "Eight things from the library at most."; return false }
        if !same.contains(where: { $0.kind == .library(item.id, picture: item.isImage) }) {
            withAnimation(.snappy) { attachments.append(Attachment(kind: .library(item.id, picture: item.isImage), label: item.name, thumbnail: thumbnail)) }
        }
        drawerOpen = false
        return true
    }

    // MARK: pictures

    @discardableResult
    func imagine(_ text: String, parent: String? = nil, marks: [Mark] = [], source: String? = nil, library: String? = nil) -> Bool {
        guard socket != nil else { notice = "Not connected to your PC yet."; return false }
        var message: JSON = ["op": "imagine", "prompt": text.trimmingCharacters(in: .whitespacesAndNewlines), "shape": shape,
                             "marks": marks.map { ["x": $0.x, "y": $0.y, "text": $0.text] }]
        message["parent"] = parent
        message["source"] = source
        if let library { message["library"] = [library] }
        send(message)
        notice = ""
        return true
    }

    func picture(_ name: String, keep: Bool = true) async -> UIImage? {
        if let known = cache.object(forKey: name as NSString) { return known }
        guard let (data, response) = try? await net.data(for: request("image/" + name)), (response as? HTTPURLResponse)?.statusCode == 200,
              let image = await UIImage(data: data)?.byPreparingForDisplay() else { return nil }
        if keep { cache.setObject(image, forKey: name as NSString) }
        return image
    }

    /// Images sits next to the chat models in the menu, though the PC loads it only when a picture is asked for.
    func choose(_ name: String) {
        withAnimation(.snappy) { showImages = name == "images" }
        if name == "images" { send(["op": "images"]) } else if name != model {
            if items.isEmpty { freshFor = name }
            send(["op": "model", "name": name])
        }
    }

    /// Streaming text is added a few times a second instead of for every word.
    private func scheduleFlush() {
        guard !flushing else { return }
        flushing = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            flushing = false
            flush()
        }
    }

    private func flush() {
        for (id, text) in deltas { timeline.write(text, to: id) }
        deltas = [:]
        for (id, text) in outputs { timeline.print(text, from: id) }
        outputs = [:]
        let line = thoughts.split(whereSeparator: \.isNewline).last.map { $0.replacing(/[*#`]/, with: "").trimmingCharacters(in: .whitespaces) } ?? ""
        if thinking != line { thinking = line }
    }

    private func quietThoughts() { thoughts = ""; if !working { doing = nil }; if !thinking.isEmpty { withAnimation(.easeOut(duration: 0.2)) { thinking = "" } } }

    // MARK: things you do

    func open(_ id: String, keepScreen: Bool = false) {
        if !keepScreen {
            withAnimation(.snappy) { showImages = false }
            guard id != threadID || items.isEmpty else { return }
            if let chat = chats.first(where: { $0.id == id }) { title = chat.name }
            threadID = id
            saved = nil; remote = nil; remembered = []; typing.clear(); leaveEdit(); more.chatChanged()
            #if DEBUG
            SpeedMeter.shared.asked()
            #endif
            temporary = false; timeline.clear(); asks = []; usage = nil; working = busy.contains(id); notice = ""; loadingChat = true; doing = nil; quietThoughts()
        }
        pendingOpens += 1
        var message: JSON = ["op": "open", "threadId": id, "limit": 30]
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_WHOLE"] != nil { message["limit"] = nil }
        #endif
        send(message)
    }

    // MARK: long chats, forks and media

    /// Scrolling up: what is already here first, then the PC is asked.
    func showEarlier() {
        guard !growingUp, !loadingChat else { return }
        guard timeline.reserve.isEmpty else {
            growingUp = true
            grownUp += 1
            _ = timeline.showEarlier()
            Task { try? await Task.sleep(for: .milliseconds(120)); growingUp = false }
            return
        }
        guard let threadID, let cursor = timeline.cursor, !askedEarlier else { return }
        askedEarlier = true
        send(["op": "earlier", "threadId": threadID, "cursor": cursor])
    }

    /// The list is about to be made anew at its end.
    func toEnd() { timeline.shorten() }

    func backAtBottom() { timeline.trim() }

    func askOutput(_ item: String) { if let threadID { send(["op": "output", "threadId": threadID, "itemId": item]) } }

    /// Looks on the PC for chats with these words in their name or in what was said, a moment after the last letter.
    func search(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != searching else { return }
        searching = words
        foundNext = nil
        if words.isEmpty { found = nil }
        searchWait?.cancel()
        guard !words.isEmpty else { return }
        searchWait = Task {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { send(["op": "list", "search": words]) }
        }
    }

    /// The loaded chats that fit at once, and what the PC has found. Those also say where the words were said.
    func matching(_ fits: (Chat) -> Bool) -> [Chat] {
        let hits = found.map { $0.words == searching ? $0.chats : [] } ?? []
        return hits + chats.filter { chat in fits(chat) && !hits.contains { $0.id == chat.id } }
    }

    /// Writes a title that the AI made letter by letter, wherever it is shown.
    private func titled(_ id: String, _ name: String) {
        let began = Date.now
        titleBegan[id] = began
        for list in [\Store.chats, \Store.olderChats] {
            if let n = self[keyPath: list].firstIndex(where: { $0.id == id }) { self[keyPath: list][n].name = name }
        }
        Task {
            try? await Task.sleep(for: .seconds(Double(name.count + 4) * ChatTitle.pace))
            if titleBegan[id] == began { titleBegan[id] = nil }
        }
    }

    func moreChats() {
        if !searching.isEmpty {
            guard let next = foundNext else { return }
            foundNext = nil
            send(["op": "list", "search": searching, "cursor": next])
            return
        }
        guard let next = chatsNext else { return }
        chatsNext = nil
        send(["op": "list", "cursor": next])
    }

    func fork(_ id: String) {
        guard socket != nil else { notice = "Not connected to your PC yet."; return }
        forking = true
        notice = "Making a copy…"
        send(["op": "fork", "threadId": id])
        Task {
            try? await Task.sleep(for: .seconds(20))
            if forking { forking = false; notice = "The copy could not be made. Your PC may need the newest version of Onyx." }
        }
    }

    /// The model writes a handoff, and a fresh chat goes on from it. Only when you ask for it; the old chat stays as it is.
    func continueInNew(_ id: String, with target: String) {
        guard socket != nil else { notice = "Not connected to your PC yet."; return }
        guard let choice = models.first(where: { $0.id == target }) else { notice = "Use /transfer coding or /transfer chat."; return }
        background.began(id, title: chats.first { $0.id == id }?.name ?? title, status: "Writing the handoff", symbol: "arrow.left.arrow.right")
        send(["op": "transfer", "threadId": id, "to": choice.id, "mode": (id == threadID ? fullAccess : savedModes[id] == "full") ? "full" : "safe"])
        notice = "Handing over to " + choice.label + "…"
    }

    func media(_ media: Media, thumb: Bool) async -> MediaShelf.Result {
        let r = request("media/" + media.id, query: thumb ? [URLQueryItem(name: "thumb", value: "1")] : []), net = net
        return await shelf.file(media.id + (thumb ? "-small" : ""), name: thumb ? "small.jpg" : media.name) {
            guard let (loaded, response) = try? await net.download(for: r), let code = (response as? HTTPURLResponse)?.statusCode else { return .failed }
            return code == 200 ? .here(loaded) : code == 404 ? .gone : .failed
        }
    }

    /// Only with the chat model; the PC keeps nothing of it and leaves the memory alone.
    func newTemporary() {
        showImages = false; drawerOpen = false; panel = nil
        newChat(in: nil, temporary: true)
    }

    /// The button at the top: on, and off again.
    func toggleTemporary() { if temporary { newChat(in: nil) } else { newTemporary() } }

    func newChat(in folder: String?, on computer: String? = nil, temporary: Bool = false, project: String? = nil) {
        self.temporary = temporary
        saved = nil; remote = nil; remembered = []; think = defaultThink; typing.clear(); leaveEdit(); more.chatChanged()
        pendingOpens += 1
        threadID = nil
        timeline.clear(); asks = []; usage = nil; working = false; notice = ""; title = "New chat"; quietThoughts()
        var message: JSON = ["op": "new"]
        message["cwd"] = folder
        message["home"] = computer
        if temporary { message["temporary"] = true }
        message["project"] = project
        send(message)
    }

    var waitingLine: Waiting? { threadID.flatMap { waitingLines[$0] } }
    func waiting(_ id: String, _ what: String) { if let threadID { send(["op": "queue", "threadId": threadID, "id": id, "do": what]) } }

    /// While the AI works it reads a message at its next step and judges how it belongs to that; with `later` the message waits until the reply is done.
    func submit(later: Bool = false) {
        MessageBox.shared.settle()
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if attachments.isEmpty, runCommand(text) { return }
        guard loadingModel == nil else { return }  // what was typed stays in the box
        if sendingPictures, showImages || editing != nil || threadID == nil { sendWhenReady = (threadID, later); notice = "Sending when everything is there."; return }
        if showImages {
            guard uploading == 0 else { return }
            var source: String?, stored: String?
            for kind in attachments.map(\.kind) {
                if case let .picture(name) = kind { source = source ?? name }
                if case let .library(id, true) = kind { stored = stored ?? id }
            }
            guard !text.isEmpty else { notice = "Say what to draw or change."; return }
            if imagine(Pastes.plain(pastes.unfold(text)), source: source, library: source == nil ? stored : nil) { MessageBox.shared.empty(self); withAnimation(.snappy) { attachments = [] } }
            return
        }
        guard let threadID, uploading == 0, saved == nil else { return }
        if editing != nil, working { notice = "The reply is still stopping. Send your change in a moment."; return }
        guard !text.isEmpty || !attachments.isEmpty else { return }
        guard socket != nil else { notice = "Not connected to your PC yet."; return }
        var message: JSON = ["op": "send", "threadId": threadID, "text": pastes.unfold(text), "mode": fullAccess ? "full" : "safe"]
        Self.parts(attachments, into: &message)
        if model == "chat" { message["think"] = more.research ? "deep" : think?.rawValue }
        let skills = more.take()
        if !skills.isEmpty { message["skills"] = skills }
        typing.clear()
        if let change = editing {
            message["op"] = "edit"
            message["turnId"] = change.turn
            sendEdit(message, Editing(item: change.item, turn: change.turn, draft: text, attachments: attachments))
            return
        }
        if later, working { message["when"] = "next" }
        if sendingPictures || outgoingHere.contains(where: { !$0.sent }) {
            sentCount += 1
            let one = Outgoing(chat: threadID, title: title == "New chat" ? String(text.prefix(40)) : title, text: pastes.unfold(text), message: message, attachments: attachments)
            MessageBox.shared.empty(self); notice = ""; pastes.clear()
            withAnimation(.snappy) { attachments = []; outgoing.append(one) }
            return
        }
        send(message)
        places.answer()
        sentCount += 1
        MessageBox.shared.empty(self); notice = ""; pastes.clear()
        withAnimation(.snappy) { attachments = []; working = true }
        background.began(threadID, title: title == "New chat" ? String(text.prefix(40)) : title)
    }

    func stop() { if let threadID { send(["op": "stop", "threadId": threadID]) } }

    /// Holds a chat back so that the others get the model, or lets it go on where it was.
    func pause(_ chat: String?, _ on: Bool) { if let chat { send(["op": "pause", "threadId": chat, "on": on]) } }
    var isPaused: Bool { threadID.map(paused.contains) ?? false }

    /// Buttons under a reply that wants something from you.
    var quickShown: Bool { !more.answers.isEmpty && draft.isEmpty && attachments.isEmpty && !working && !showImages && asks.isEmpty && editing == nil }

    func putFirst(_ chat: String, _ on: Bool) { send(["op": "priority", "threadId": chat, "on": on]) }

    func took(paused now: Set<String>) {
        #if os(iOS)
        background.paused = now  // no Live Activity for them
        #endif
        for id in now.symmetricDifference(paused) where busy.contains(id) || id == threadID && working {
            background.show(id, now.contains(id) ? "Paused" : "Thinking", now.contains(id) ? "pause.fill" : "ellipsis")
        }
        withAnimation(.snappy) { paused = now }
    }

    // MARK: changing a sent message

    func beginEdit(_ item: Item) {
        guard case let .user(parts) = item.kind, let turn = item.turn, !item.later, saved == nil else { return }
        if working { stop() }
        editing = Editing(item: item, turn: turn, draft: editing?.draft ?? draft, attachments: editing?.attachments ?? attachments)
        draft = pastes.fold(parts.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n\n"))
        withAnimation(.snappy) { attachments = [] }
        for case let .media(media) in parts { attach(media) }
        if parts.contains(.picture) { notice = "Its picture is no longer here. Attach it again if it still matters." }
        else if !UserDefaults.standard.bool(forKey: "editExplained") {
            notice = "The chat goes on from your changed message. Files that were changed since then stay as they are."
            UserDefaults.standard.set(true, forKey: "editExplained")
        }
    }

    func cancelEdit() {
        guard let old = editing else { return }
        pastes.known = old.draft
        withAnimation(.snappy) { editing = nil; draft = old.draft; attachments = old.attachments }
        notice = ""
    }

    /// Another chat was opened: what was being written before the change comes back.
    private func leaveEdit() { sentEdit = nil; if editing != nil { cancelEdit() } }

    private func sendEdit(_ message: JSON, _ change: Editing) {
        send(message)
        sentEdit = change
        editRound += 1
        let mine = editRound
        MessageBox.shared.empty(self)
        withAnimation(.snappy) { editing = nil; attachments = []; working = true }
        notice = ""
        if let threadID { background.began(threadID, title: title) }
        Task {
            try? await Task.sleep(for: .seconds(20))
            guard let waiting = sentEdit, editRound == mine else { return }
            undoEdit(waiting)
            notice = "Your PC did not answer. Your change is back in the message box."
        }
    }

    /// The PC did not take it: your words go back into the message box.
    private func undoEdit(_ change: Editing) {
        sentEdit = nil
        if let threadID, !busy.contains(threadID) { background.finished(threadID) }
        working = threadID.map(busy.contains) ?? false
        guard draft.isEmpty, attachments.isEmpty else { return }
        editing = Editing(item: change.item, turn: change.turn, draft: "", attachments: [])
        withAnimation(.snappy) { draft = change.draft; attachments = change.attachments }
    }

    /// Something that is on the PC already: from an earlier message, or found on the web.
    func attach(_ media: Media) {
        guard !attachments.contains(where: { $0.kind == .media(media) }) else { return }
        let new = Attachment(kind: .media(media), label: media.name)
        withAnimation(.snappy) { attachments.append(new) }
        guard media.isImage else { return }
        Task {
            guard case let .here(url) = await self.media(media, thumb: true), let small = await Task.detached(operation: { MediaShelf.small(url, 160) }).value,
                  let place = attachments.firstIndex(where: { $0.id == new.id }) else { return }
            attachments[place].thumbnail = UIImage(cgImage: small)
        }
    }

    // MARK: thinking, pins, memory

    /// Goes to the PC at once, so that every device shows the same. Before a chat has begun it is the choice for new chats.
    func setThink(_ way: Think) {
        withAnimation(.snappy) { think = way }
        if let threadID { send(["op": "think", "threadId": threadID, "think": way.rawValue]) } else if !temporary { setDefaultThink(way) }
    }

    func setDefaultThink(_ way: Think) {
        defaultThink = way
        if threadID == nil { think = way }
        send(["op": "settings", "think": way.rawValue])
    }

    /// `kind` is "chat", "folder" or "file".
    func pin(_ kind: String, _ id: String, _ on: Bool) { send(["op": "pin", "kind": kind, "id": id, "on": on]) }

    /// The row turns grey at once and goes when the PC is done. Without an answer it comes back.
    func delete(_ id: String) {
        guard leaving[id] == nil else { return }
        withAnimation(.snappy) { leaving[id] = false }
        send(["op": "delete", "threadId": id])
        Task {
            try? await Task.sleep(for: .seconds(45))
            if leaving[id] != nil { withAnimation(.snappy) { leaving[id] = nil }; notice = "The chat could not be deleted. Try again." }
        }
    }

    /// The box in the chat must not hide behind something else.
    private func hideForBox() {
        #if os(iOS)
        browsing = false
        #endif
        if panel != .vault { panel = nil }
        drawerOpen = false; showImages = false
    }

    /// The browser of a chat, with the controls in your hands. `url` is opened first.
    func takeBrowser(_ thread: String?, _ url: String?) {
        let covered = panel != nil
        panel = nil
        guard let id = thread ?? threadID else { notice = "Open a chat first. Its browser is used for signing in."; return }
        if id != threadID { open(id) }
        #if os(iOS)
        Task { if covered { try? await Task.sleep(for: .milliseconds(600)) }; browsing = true }  // one sheet has to be gone before the next
        #else
        sharedBrowser.mine = false; sharedBrowser.shown = true
        #endif
        guard let url else { return }
        send(["op": "browser", "threadId": id, "do": "open", "url": url])
        Task { try? await Task.sleep(for: .seconds(4)); send(["op": "browser", "threadId": id, "do": "take"]) }
    }

    /// What was saved to memory because of this message.
    func notes(under item: Item) -> [Remembered] {
        guard !remembered.isEmpty, !item.later, let turn = item.turn, case .user = item.kind else { return [] }
        return remembered.filter { $0.turn == turn }
    }

    func undo(_ note: Remembered) {
        send(note.forgot ? ["op": "memorySet", "text": note.text] : ["op": "memoryForget", "id": note.id])
        withAnimation(.snappy) { remembered.removeAll { $0.id == note.id } }
    }

    /// Runs while the message box is being looked at. Suggestions come only after a few seconds without a word.
    func waitForWords(_ idle: Bool) async {
        typing.waited = false
        guard idle, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
        if typing.replies.isEmpty, let threadID { send(["op": "suggest", "threadId": threadID]) }
        typing.waited = true
    }

    private func suggestReplies() {
        guard let threadID, looking(at: threadID), draft.isEmpty, case let .agent(answer)? = items.last?.kind else { return }
        var asked = ""
        if case let .user(parts)? = items.last(where: { if case .user = $0.kind { true } else { false } })?.kind {
            asked = parts.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n")
        }
        typing.suggest(after: asked, answer)
    }

    func answer(_ ask: Ask, ok: Bool) { answer(ask, ["ok": ok, "text": ""]) }
    /// What was picked or written on a card, by question. An empty list is a skipped one.
    func answer(_ ask: Ask, with answers: [String: [String]]) { answer(ask, ["ok": true, "answers": answers]) }

    private func answer(_ ask: Ask, _ said: JSON) {
        guard socket != nil else { notice = "Not connected to your PC yet."; return }
        send(said.merging(["op": "answer", "key": ask.id]) { $1 })
        withAnimation(.snappy) { asks.removeAll { $0.id == ask.id }; openAsks.removeAll { $0.id == ask.id } }
    }

    private var savedModes: [String: String] { UserDefaults.standard.dictionary(forKey: "modes") as? [String: String] ?? [:] }

    func setAccess(full: Bool) {
        withAnimation(.snappy) { fullAccess = full }
        guard let threadID else { return }
        var modes = savedModes
        modes[threadID] = full ? "full" : "safe"
        UserDefaults.standard.set(modes, forKey: "modes")
        send(["op": "mode", "threadId": threadID, "mode": full ? "full" : "safe"])
    }

    // MARK: attachments

    /// Shows the picture at once and brings it to the PC meanwhile. `load` may take a moment too, for a photo that is still in iCloud.
    func addPicture(_ load: @escaping @MainActor () async -> Data?) {
        let there = attachments.count { switch $0.kind { case .picture, .sending: true; default: false } }
        guard there < 4 else { notice = "Four pictures at most."; return }
        let new = Attachment(kind: .sending, label: "Picture")
        withAnimation(.snappy) { attachments.append(new) }
        loads[new.id] = { [weak self] in
            guard let self, let data = await load() else { self?.notice = "Could not open that picture."; return nil }
            if let small = await Shrink.preview(data) { change(new.id) { $0.thumbnail = UIImage(cgImage: small) } }
            guard let small = await Shrink.jpeg(data) else { notice = "Could not open that picture."; return nil }
            guard known(new.id) else { return nil }
            return await upload(small, type: "image/jpeg", of: new.id)
        }
        Task { await bring(new.id) }
    }

    private func change(_ id: UUID, _ how: (inout Attachment) -> Void) {
        if let n = attachments.firstIndex(where: { $0.id == id }) { how(&attachments[n]) }
        for m in outgoing.indices { if let n = outgoing[m].attachments.firstIndex(where: { $0.id == id }) { how(&outgoing[m].attachments[n]) } }
    }
    private func known(_ id: UUID) -> Bool { attachments.contains { $0.id == id } || outgoing.contains { $0.attachments.contains { $0.id == id } } }

    /// Brings one picture or file to the PC. Its message may have left the box meanwhile and then goes out by itself.
    func bring(_ id: UUID) async {
        guard let load = loads[id] else { return }
        change(id) { ($0.share, $0.failed) = (0, nil) }
        #if os(iOS)
        let grace = UIApplication.shared.beginBackgroundTask()  // finished also when the app is left right after sending
        defer { UIApplication.shared.endBackgroundTask(grace) }
        #endif
        let before = notice, name = await load()
        if name != nil || !known(id) { loads[id] = nil }
        guard known(id) else { return }
        let boxed = attachments.contains { $0.id == id }
        withAnimation(.snappy) {
            if let name { change(id) { $0.kind = $0.kind == .sending ? .picture(name) : .file(name) } }
            else if boxed { attachments.removeAll { $0.id == id }; loads[id] = nil }
            else {
                let trouble = notice.isEmpty || notice == before ? "The upload did not go through." : notice
                notice = ""
                change(id) { $0.failed = trouble }
            }
        }
        guard boxed else { sendComplete(); return }
        guard !sendingPictures, let wanted = sendWhenReady else { return }
        sendWhenReady = nil
        if name != nil, wanted.chat == threadID { notice = ""; submit(later: wanted.later) }
    }

    func addPicture(_ image: UIImage) {
        #if os(macOS)
        let data = image.tiffRepresentation
        addPicture { data }
        #else
        addPicture { await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.9) }.value }
        #endif
    }

    func addFile(_ url: URL) async {
        guard attachments.filter({ if case .file = $0.kind { true } else { $0.kind == .sendingFile } }).count < 4 else { notice = "Four files at most."; return }
        let new = Attachment(kind: .sendingFile, label: url.lastPathComponent)
        withAnimation(.snappy) { attachments.append(new) }
        loads[new.id] = { [weak self] in await self?.uploadFile(url, of: new.id) }
        await bring(new.id)
    }

    /// Straight from the disk, so that a long video does not have to fit into memory. Returns its name on the PC.
    func uploadFile(_ url: URL, of id: UUID? = nil) async -> String? {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent, type = UTType(filenameExtension: url.pathExtension)
        let film = type?.conforms(to: .audiovisualContent) == true
        guard ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= (film ? 1024 : 24) * 1024 * 1024 else { notice = name + (film ? " is over 1 GB." : " is over 24 MB."); return nil }
        guard FileManager.default.isReadableFile(atPath: url.path) else { notice = "Could not read " + name; return nil }
        return await upload(nil, from: url, type: "application/octet-stream", name: name, of: id)
    }

    private func upload(_ data: Data?, from file: URL? = nil, type: String, name: String? = nil, of id: UUID? = nil) async -> String? {
        if id == nil { uploading += 1 }
        defer { if id == nil { uploading -= 1 } }
        let watch = id.map { id in UploadWatch { share in Task { @MainActor [weak self] in self?.change(id) { $0.share = share } } } }
        #if DEBUG
        if let id, let test = ProcessInfo.processInfo.environment["ONYX_PICTURE"] {
            for n in 1...12 { try? await Task.sleep(for: .seconds(1)); change(id) { $0.share = Double(n) / 13 } }
            if test == "fails", !failedOnce { failedOnce = true; notice = "The upload did not go through."; return nil }
        }
        #endif
        do {
            var r = request("upload", method: "POST", type: type, query: name.map { [URLQueryItem(name: "name", value: $0)] } ?? [])
            r.timeoutInterval = file == nil ? 120 : 1800
            let (reply, _) = if let file { try await net.upload(for: r, fromFile: file, delegate: watch) } else { try await net.upload(for: r, from: data ?? Data(), delegate: watch) }
            let body = try JSONSerialization.jsonObject(with: reply) as? JSON ?? [:]
            if let error = body["error"] as? String { notice = error }
            return body["name"] as? String
        } catch { notice = "The upload did not go through."; return nil }
    }

    func stats() async -> PCStats? {
        guard let (data, _) = try? await net.data(for: request("stats")) else { return nil }
        return try? JSONDecoder().decode(PCStats.self, from: data)
    }

    /// Nothing when the PC does not know this yet, or the chat has not been used.
    func contextUse() async -> ContextUse? {
        guard let threadID else { return nil }
        var r = request("context", query: [URLQueryItem(name: "threadId", value: threadID)])
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["ONYX_CONTEXT_URL"] { r.url = URL(string: test) }
        #endif
        guard let (data, response) = try? await net.data(for: r), (response as? HTTPURLResponse)?.statusCode == 200,
              let use = try? JSONDecoder().decode(ContextUse.self, from: data), use.window > 0, !use.parts.isEmpty else { return nil }
        return use
    }

    #if DEBUG
    /// Ten seconds of a made-up reply through the same path as a real one, 40 pieces a second.
    private func streamTest() {
        guard let threadID else { return }
        SpeedMeter.shared.mark("stream")
        working = true
        Task {
            for n in 0..<400 {
                receive(.delta(threadID, item: "speed-test", text: n % 40 == 39 ? "\n\n" : n % 12 == 5 ? "**bold words** " : "some more words of `text` "))
                try? await Task.sleep(for: .milliseconds(25))
            }
            flush(); working = false
            SpeedMeter.shared.mark("stream over")
        }
    }
    #endif

    // MARK: slash commands

    enum Panel: String, Identifiable { case stats, settings, folders, library, personal, reflex, memory, vault, pictures, skills, apps, schedule; var id: String { rawValue } }
    var panel: Panel?
    var drawerOpen = false
    /// On a wide window (iPad) the chat list stays beside the chat until it is folded away.
    var wide = false
    var docked = UserDefaults.standard.object(forKey: "docked") as? Bool ?? true { didSet { UserDefaults.standard.set(docked, forKey: "docked") } }
    var listShown: Bool { wide ? docked : drawerOpen }
    func toggleList() { if wide { docked.toggle() } else { drawerOpen.toggle() } }

    static let commands: [(name: String, about: String)] = [
        ("new", "Start a chat in a folder you pick"), ("temporary", "A chat that is not saved"), ("resume", "Open an earlier chat"),
        ("permissions full", "Whole PC, never asks"), ("permissions folder", "Edits stay in the chat folder"),
        ("fork", "Copy this chat and go on in the copy"),
        ("transfer coding", "Continue in a new chat with the coding model"), ("transfer chat", "Continue in a new chat with the chat model"),
        ("model", "Switch between the models"), ("image", "Make pictures"), ("library", "Your files and pictures"), ("settings", "Alerts, access and colors"),
        ("mcp", "MCP servers: more tools and your other apps"), ("skills", "Instructions for special jobs"), ("scheduled", "Tasks the AI does by itself"),
        ("research", "Look into something thoroughly and write a report"), ("talk", "Talk hands-free"), ("export", "Save this chat as a file"), ("reflex", "Control a computer by voice"), ("instructions", "Your name and own instructions"), ("pictures", "Find pictures on the web"), ("memory", "What it remembers about you"), ("context", "What fills the context"), ("stats", "Tokens, speed and PC load"), ("theme", "Change the colors"),
        ("compact", "Summarize the chat to free context"), ("rename", "Type a new name after it"),
        ("status", "Folder, model and access"), ("stop", "Stop the current reply")]

    var suggestions: [(name: String, about: String)] {
        guard draft.hasPrefix("/"), !draft.contains("\n") else { return [] }
        let typed = draft.dropFirst().lowercased()
        return Self.commands.filter { $0.name.hasPrefix(typed) }
    }

    /// The model a new chat will get.
    var newModel: String? { defaultModel == "chat" || defaultModel == "coding" ? defaultModel : model }

    func savePersonal(_ value: Personal) {
        personal = value
        send(value.message)
    }

    func setDefault(_ name: String) {
        defaultModel = name
        send(["op": "settings", "defaultModel": name])
    }

    func setVoice(_ name: String) {
        withAnimation(.snappy) { voicePerson = name }
        Narrator.male = name == "male"
        send(["op": "settings", "voice": name])
    }

    /// Chat mode needs no folder; coding starts by picking one.
    func startNew() {
        if newModel == "chat", !showImages { drawerOpen = false; newChat(in: nil) } else { chooseFolder() }
    }

    /// Computers on which a chat can live and that can be reached now.
    var homes: [Device] { devices.filter { $0.home && $0.online && ($0.steer || $0.id == "pc") } }

    func chooseFolder(on computer: String? = nil) { browse("", on: computer); panel = .folders }

    func browse(_ path: String, on computer: String?) {
        if path.isEmpty { directory = nil }
        var message: JSON = ["op": "dirs", "path": path]
        message["home"] = computer
        send(message)
    }

    /// Sends words into the chat on screen without touching the message box.
    func say(_ text: String, reflex: JSON? = nil) -> Bool {
        guard let threadID, socket != nil, saved == nil else { return false }
        var message: JSON = ["op": "send", "threadId": threadID, "text": text, "images": [String](), "files": [String](), "mode": fullAccess ? "full" : "safe"]
        if model == "chat" { message["think"] = think?.rawValue }
        message["reflex"] = reflex  // what was already done goes to the AI, not into the chat
        send(message)
        withAnimation(.snappy) { working = true }
        background.began(threadID, title: title == "New chat" ? String(text.prefix(40)) : title)
        return true
    }

    /// True when the text was a command, so it is not sent to the model.
    func runCommand(_ text: String) -> Bool {
        guard text.hasPrefix("/"), !text.contains("\n") else { return false }
        let words = text.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        guard let name = words.first?.lowercased(), !name.contains("/") else { return false }
        let rest = words.count > 1 ? words[1].trimmingCharacters(in: .whitespaces) : ""
        draft = ""
        notice = ""
        switch name {
        case "new": startNew()
        case "temporary": newTemporary()
        case "transfer":
            guard let threadID, !items.isEmpty else { notice = "There is nothing to transfer yet."; break }
            let wanted = rest.lowercased().isEmpty ? (model == "chat" ? "coding" : "chat") : rest.lowercased()
            continueInNew(threadID, with: wanted)
        case "fork":
            if let threadID, !items.isEmpty { fork(threadID) } else { notice = "There is nothing to copy yet." }
        case "resume": drawerOpen = true
        case "permissions":
            if rest.lowercased().contains("full") { setAccess(full: true); notice = "Access: Full PC" }
            else if rest.lowercased().contains("folder") { setAccess(full: false); notice = "Access: Folder" }
            else { draft = "/permissions " }
        case "model":
            if let other = models.first(where: { $0.id != model }) { send(["op": "model", "name": other.id]) }
        case "stats", "context": panel = .stats
        case "theme", "settings": panel = .settings
        case "library": panel = .library
        #if os(iOS)
        case "reflex": sharedReflex.begin(self)
        #else
        case "reflex": sharedSpeech.toggle()
        #endif
        case "instructions": panel = .personal
        case "passwords": panel = .vault
        case "memory": panel = .memory
        case "skills": panel = .skills
        case "mcp", "apps": panel = .apps
        case "scheduled": panel = .schedule
        case "research": withAnimation(.snappy) { more.research = true }; draft = rest
        case "talk": sharedTalk.start(self)
        case "export": if let threadID, !items.isEmpty { send(["op": "export", "threadId": threadID]); notice = "Saving…" } else { notice = "There is nothing to save yet." }
        case "pictures": wantedPictures = rest; panel = .pictures
        case "image": showImages = true
            if !rest.isEmpty { imagine(rest) }
        case "compact": if let threadID { send(["op": "compact", "threadId": threadID]); notice = "Compacting…" }
        case "rename":
            if rest.isEmpty { draft = "/rename " } else if let threadID { send(["op": "rename", "threadId": threadID, "name": rest]) }
        case "status": notice = [cwd, modelLabel, fullAccess ? "Full PC" : "Folder", working ? "working" : "idle"].joined(separator: " · ")
        case "stop": stop()
        #if DEBUG
        case "mark": SpeedMeter.shared.mark(rest)
        case "streamtest": streamTest()
        #endif
        default: notice = "Unknown command. Type / to see the list."
        }
        return true
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}
