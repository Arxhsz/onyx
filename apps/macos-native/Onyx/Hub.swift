// This Mac among the other devices: who is there, where each chat lives, and what the server asks this Mac to do.
// The protocol is in LINK.md, Part 1.
import ApplicationServices
import Foundation
import Observation

struct Device: Identifiable, Equatable {
    let id: String, name: String, system: String
    var control = "off", online = false, home = false, steer = false, you = false
}

extension Device {
    init?(_ raw: JSON?) {
        guard let raw, let id = raw["id"] as? String else { return nil }
        self.id = id
        name = raw["name"] as? String ?? "Computer"
        system = raw["system"] as? String ?? ""
        online = raw["online"] as? Bool ?? false
        home = raw["home"] as? Bool ?? false
        steer = raw["steer"] as? Bool ?? false
        you = raw["you"] as? Bool ?? false
        control = raw["control"] as? String ?? "off"
    }
}

/// The messages only this app understands. Read off the main thread, next to the shared ones.
enum HubMessage {
    case ok(key: String?), devices([Device]), homes([String: Device])
    case opened(thread: String, home: Device?)
    case wait(thread: String, why: String?)
    case job(req: String, msg: JSON), wanted([String])
    case use(call: String, tool: String, args: JSON, approved: Bool, chat: String), halt(call: String?)
    case browser(thread: String, LiveBrowser?)
    case spoken(session: String, text: String, last: Bool), confirmed(session: String, ok: Bool)

    init?(_ data: Data) {
        if data.prefix(20).elementsEqual(#"{"type": "event", "m"#.utf8.prefix(20)) { return nil }  // the most frequent kind, and never one of these
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return nil }
        switch raw["type"] as? String {
        case "deviceOk": self = .ok(key: raw["key"] as? String)
        case "devices": self = .devices((raw["devices"] as? [JSON] ?? []).compactMap { Device($0) })
        case "threads":
            var homes: [String: Device] = [:]
            for thread in raw["threads"] as? [JSON] ?? [] { if let id = thread["id"] as? String { homes[id] = Device(thread["home"] as? JSON) } }
            self = .homes(homes)
        case "thread":
            guard let id = (raw["thread"] as? JSON)?["id"] as? String else { return nil }
            self = .opened(thread: id, home: Device(raw["home"] as? JSON))
        case "modelWait": self = .wait(thread: raw["threadId"] as? String ?? "", why: raw["why"] as? String)
        case "homeDo":
            guard let req = raw["req"].map({ "\($0)" }), let msg = raw["msg"] as? JSON else { return nil }
            self = .job(req: req, msg: msg)
        case "homeWant": self = .wanted(raw["threads"] as? [String] ?? [])
        case "deviceCall":
            self = .use(call: raw["call"] as? String ?? "", tool: raw["tool"] as? String ?? "", args: raw["args"] as? JSON ?? [:],
                        approved: raw["approved"] as? Bool == true, chat: raw["chat"] as? String ?? "")
        case "reflex": self = .spoken(session: raw["session"] as? String ?? "", text: raw["text"] as? String ?? "", last: raw["final"] as? Bool == true)
        case "reflexAnswer": self = .confirmed(session: raw["session"] as? String ?? "", ok: raw["ok"] as? Bool == true)
        case "browser": self = .browser(thread: raw["threadId"] as? String ?? "", LiveBrowser(raw))
        case "deviceStop": self = .halt(call: raw["call"] as? String)
        default: return nil
        }
    }
}

@MainActor @Observable
final class Hub {
    private(set) var devices: [Device] = []
    private(set) var homes: [String: Device] = [:]      // by chat
    private(set) var waits: [String: String] = [:]      // chats waiting for the model, and why
    private(set) var openHome: Device?                  // of the chat on screen
    private(set) var linked = false                     // the PC knows this Mac as a home
    /// Where new chats start and whose folders are shown.
    var place: String { didSet { UserDefaults.standard.set(place, forKey: "newChatPlace") } }
    @ObservationIgnored private(set) var key: String?           // lets this Mac's agent use the model and the PC's tools, and nothing else
    @ObservationIgnored private var mine: Set<String> = []
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var awake: NSObjectProtocol?    // macOS slows down apps in the background; news would come late then

    static let deviceID: String = {
        if let known = UserDefaults.standard.string(forKey: "device") { return known }
        let fresh = UUID().uuidString.lowercased()
        UserDefaults.standard.set(fresh, forKey: "device")
        return fresh
    }()
    static let secret: String = {
        #if DEBUG
        return "test-" + deviceID
        #else
        if let known = Keychain.read("device") { return known }
        let fresh = UUID().uuidString + UUID().uuidString
        Keychain.write("device", fresh)
        return fresh
        #endif
    }()
    static let name = Host.current().localizedName ?? "Mac"

    init() { place = UserDefaults.standard.string(forKey: "newChatPlace") ?? "mac" }

    var onMac: Bool { place != "pc" }
    func isMine(_ chat: String?) -> Bool { chat.flatMap { homes[$0]?.id } == Self.deviceID || (openHome?.id == Self.deviceID && chat == sharedStore.threadID) }

    func waitText(_ chat: String?) -> String? {
        guard let chat, let why = waits[chat] else { return nil }
        return switch why {
        case "picture": "Waiting for the model: a picture is being drawn"
        case "loading": "Waiting for the model to load"
        default: "Waiting for the model: another chat is using it"
        }
    }

    // MARK: connection

    func connected() {
        awake = awake ?? ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Notifications and work for your other devices")
        announce()
    }

    func announce() {
        sharedStore.send(["op": "device", "id": Self.deviceID, "secret": Self.secret, "name": Self.name, "system": "mac", "home": true,
                          "steer": Pref.on(Pref.steer), "control": sharedControl.level.rawValue, "abilities": RemoteControl.abilities,
                          "act": AXIsProcessTrusted(), "see": CGPreflightScreenCaptureAccess()])
    }

    func disconnected() { linked = false; waits = [:]; sharedControl.disconnected() }

    func signedOut() {
        disconnected()
        key = nil
        devices = []; homes = [:]; openHome = nil
        sharedBrowser.reset()
        sharedAgent.stop()
    }

    /// Marks what this window sends. Only marked requests may act on this Mac while steering is off.
    func stamp(_ message: JSON) -> JSON {
        var message = message
        guard let op = message["op"] as? String, !["device", "homeReply", "homeSay", "homeSync", "deviceResult", "deviceOutput", "reflex", "reflexAnswer", "reflexDid"].contains(op) else { return message }
        if op == "new" || op == "dirs", message["home"] == nil { message["home"] = onMac && message["temporary"] == nil ? Self.deviceID : "pc" }  // temporary chats are the PC's
        let mark = UUID().uuidString
        mine.insert(mark); order.append(mark)
        if order.count > 500 { mine.remove(order.removeFirst()) }
        message["local"] = mark
        return message
    }

    /// Each mark counts once.
    func isLocal(_ message: JSON) -> Bool { (message["local"] as? String).map { mine.remove($0) != nil } ?? false }

    func receive(_ message: HubMessage) {
        switch message {
        case .ok(let key):
            linked = true
            self.key = key
            sharedAgent.connected()
        case .devices(let all): devices = all
        case .homes(let all): homes = all
        case let .opened(thread, home): openHome = home ?? homes[thread]
        case let .wait(thread, why): waits[thread] = why
        case let .job(req, msg): sharedAgent.job(req, msg)
        case .wanted(let ids): sharedAgent.copies(ids)
        case let .use(call, tool, args, approved, chat): sharedControl.call(call, tool, args, approved: approved, chat: chat)
        case let .browser(thread, state): sharedBrowser.receive(thread, state)
        case .halt(let call): sharedControl.stop(call)
        case let .spoken(session, text, last): sharedControl.hear(session, text, last: last, remote: true)
        case let .confirmed(session, ok): sharedControl.confirm(session, ok)
        }
    }
}