// What the app and its widgets share, and how a widget talks to the PC. Both live in one Keychain group:
// free Apple accounts already get that right for every app, so no App Group has to be registered.
import Foundation
import Security

struct PCSummary: Codable, Equatable {
    struct Running: Codable, Equatable, Identifiable {
        var threadId: String, title: String
        var doing: String?, startedAt: Double?, percent: Double?, minutesLeft: Double?
        var id: String { threadId }
    }
    struct Waiting: Codable, Equatable, Identifiable {
        var threadId: String, title: String
        var headline: String?
        var id: String { threadId }
    }
    struct Recent: Codable, Equatable, Identifiable {
        var threadId: String, title: String
        var at: Double?
        var id: String { threadId }
    }
    struct Context: Codable, Equatable {
        var threadId: String?, used: Double?, window: Double?, compactsAt: Double?
        var fraction: Double { min(1, max(0, (used ?? 0) / max(1, window ?? 1))) }
        /// Tokens until the chat is summarized, or until it is full when the PC does not say.
        var left: Double? { used.map { max(0, (compactsAt ?? window ?? 0) - $0) } }
    }
    var model: String?
    var online: Bool?
    var running: [Running]?
    var waiting: [Waiting]?
    var recent: [Recent]?
    var context: Context?
    var idea: String?
}

struct Snapshot: Codable {
    var summary: PCSummary
    var at: Date
}

/// The sign-in and the few settings a widget needs.
struct WidgetLogin: Codable, Equatable {
    var token: String, base: String, theme: String, details: Bool
}

enum OnyxShare {
    /// Filled in while building, for example "TEAM.app.onyx.shared". An app that was signed again later has another team: then it is
    /// put together from the team the Keychain names. Without a shared group the app keeps its own, and only the widgets see nothing.
    private static let group: String? = {
        let built = (Bundle.main.object(forInfoDictionaryKey: "OnyxShareGroup") as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let built, allowed(built) { return built }
        let probe = query("probe", in: nil)
        SecItemAdd(probe.merging([kSecValueData as String: Data([1]), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        var out: AnyObject?
        guard SecItemCopyMatching(probe.merging([kSecReturnAttributes as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess,
              let own = (out as? [String: Any])?[kSecAttrAccessGroup as String] as? String, let team = own.split(separator: ".").first else { return nil }
        let shared = "\(team).app.onyx.shared"
        return allowed(shared) ? shared : nil
    }()

    private static func allowed(_ group: String) -> Bool {
        SecItemCopyMatching(query("probe", in: group) as CFDictionary, nil) != errSecMissingEntitlement
    }

    private static func query(_ name: String) -> [String: Any] { query(name, in: group) }

    private static func query(_ name: String, in group: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "onyx.widgets",
                                kSecAttrAccount as String: name, kSecUseDataProtectionKeychain as String: true]
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    static func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        var out: AnyObject?
        guard SecItemCopyMatching(query(name).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    static func write<T: Encodable>(_ name: String, _ value: T?) -> OSStatus {
        guard let value, let data = try? JSONEncoder().encode(value) else { return SecItemDelete(query(name) as CFDictionary) }
        let new: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query(name) as CFDictionary, new as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        let first = query(name).merging(new) { $1 }.merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        return SecItemAdd(first as CFDictionary, nil)
    }

    static var login: WidgetLogin? {
        get { read("login", WidgetLogin.self) }
        set { write("login", newValue) }
    }
    static var snapshot: Snapshot? {
        get { read("summary", Snapshot.self) }
        set { write("summary", newValue) }
    }
}

enum OnyxTrouble: Error, CustomLocalizedStringResourceConvertible {
    case signedOut, unreachable, old
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .signedOut: "Open Onyx and sign in first."
        case .unreachable: "Can't reach your PC. Is it on, and is Tailscale connected?"
        case .old: "The Onyx server on your PC needs an update."
        }
    }
}

/// Short errands for widgets, controls and Siri. The app keeps its own lasting connection.
struct OnyxLine {
    private let login: WidgetLogin
    private let net: URLSession

    init(patience: Double = 8) throws {
        guard let login = OnyxShare.login else { throw OnyxTrouble.signedOut }
        self.login = login
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = patience
        config.waitsForConnectivity = false
        net = URLSession(configuration: config)
    }

    private func request(_ path: String, web: Bool = false) throws -> URLRequest {
        let base = web ? login.base.replacing(/^http/, with: "ws") : login.base
        guard let url = URL(string: base + "/" + path) else { throw OnyxTrouble.unreachable }
        var r = URLRequest(url: url)
        r.setValue("session=" + login.token, forHTTPHeaderField: "Cookie")
        return r
    }

    /// The newest summary; it is kept for the next time the PC cannot be reached.
    func summary() async throws -> Snapshot {
        let reply: (Data, URLResponse)
        do { reply = try await net.data(for: request("summary")) } catch { throw OnyxTrouble.unreachable }
        switch (reply.1 as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401: throw OnyxTrouble.signedOut
        case 404: throw OnyxTrouble.old
        default: throw OnyxTrouble.unreachable
        }
        guard let summary = try? JSONDecoder().decode(PCSummary.self, from: reply.0) else { throw OnyxTrouble.old }
        let fresh = Snapshot(summary: summary, at: .now)
        OnyxShare.snapshot = fresh
        return fresh
    }

    typealias Message = [String: Any]

    /// Opens a connection, sends, and hands over every answer until `done` says enough or the time is up.
    private func talk(_ first: [Message], seconds: Double, done: @escaping (Message, (Message) async throws -> Void) async throws -> Bool) async throws {
        let socket = net.webSocketTask(with: try request("ws", web: true))
        socket.maximumMessageSize = 64 << 20
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let send: (Message) async throws -> Void = { message in
            try await socket.send(.string(String(decoding: JSONSerialization.data(withJSONObject: message), as: UTF8.self)))
        }
        do { for message in first { try await send(message) } } catch { throw OnyxTrouble.unreachable }
        let limit = Task { try await Task.sleep(for: .seconds(seconds)); socket.cancel(with: .goingAway, reason: nil) }
        defer { limit.cancel() }
        let until = Date.now + seconds
        while true {
            let raw: URLSessionWebSocketTask.Message
            do { raw = try await socket.receive() } catch {
                if Date.now >= until - 0.5 { return }  // time is up, which is not a failure
                throw OnyxTrouble.unreachable
            }
            guard case .string(let text) = raw, let message = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Message else { continue }
            if try await done(message, send) {
                try? await Task.sleep(for: .milliseconds(250))  // let the last message leave
                return
            }
        }
    }

    /// Stops one chat or picture ("image:…"), or everything that runs. Returns how many were stopped.
    func stop(_ only: String? = nil) async throws -> Int {
        var chats: Set<String>?, pictures: [String]?, count = 0
        try await talk([["op": "list"], ["op": "images"]], seconds: 8) { message, send in
            if message["type"] as? String == "threads" { chats = Set(message["busy"] as? [String] ?? []) }
            if message["type"] as? String == "images" { pictures = (message["jobs"] as? [Message] ?? []).compactMap { $0["id"] as? String } }
            guard let chats, let pictures else { return false }
            for id in chats where only == nil || only == id { try await send(["op": "stop", "threadId": id]); count += 1 }
            for id in pictures where only == nil || only == "image:" + id || only == id { try await send(["op": "imagineStop", "id": id]); count += 1 }
            return true
        }
        guard chats != nil else { throw OnyxTrouble.unreachable }
        return count
    }

    /// After a stop: gives the PC a moment, then keeps what it says, so every widget shows the same.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(700))
        _ = try? await summary()
    }

    enum Reply { case words(String), working(String?), approval(String?), failed(String) }

    /// Asks in a new chat and waits a moment for the answer. Longer work goes on without us.
    func ask(_ question: String, seconds: Double) async throws -> Reply {
        var chat: String?, words = "", result: Reply?
        try await talk([["op": "new"]], seconds: seconds) { message, send in
            let kind = message["type"] as? String
            if chat == nil {
                if kind == "thread", let id = (message["thread"] as? Message)?["id"] as? String {
                    chat = id
                    try await send(["op": "send", "threadId": id, "text": question, "images": [String](), "files": [String](), "mode": "safe"])
                } else if kind == "error" { result = .failed(message["message"] as? String ?? "Something went wrong."); return true }
                return false
            }
            let params = message["params"] as? Message ?? [:]
            guard params["threadId"] as? String == chat || message["threadId"] as? String == chat else { return false }
            if kind == "ask" { result = .approval(chat); return true }
            guard kind == "event" else { return false }
            switch message["method"] as? String {
            case "item/completed":
                let item = params["item"] as? Message ?? [:]
                if item["type"] as? String == "agentMessage", let text = item["text"] as? String, !text.isEmpty { words = text }
            case "turn/completed":
                let turn = params["turn"] as? Message ?? [:]
                if let problem = (turn["error"] as? Message)?["message"] as? String { result = .failed(problem) } else { result = .words(words) }
                return true
            default: break
            }
            return false
        }
        if let result { return result }
        guard chat != nil else { throw OnyxTrouble.unreachable }
        return .working(chat)
    }
}
