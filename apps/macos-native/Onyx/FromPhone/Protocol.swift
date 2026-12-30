// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// What the PC sends, turned into plain Swift values. Parsing is loose on purpose:
// an item type this app does not know becomes a generic row instead of breaking the chat.
import Foundation

typealias JSON = [String: Any]

struct Chat: Identifiable, Equatable {
    let id: String
    var name: String
    let folder: String
    var path = ""            // of that folder, on the computer the chat is on
    let updated: Date
    var home: Home?          // nil on a server that knows only the PC
    var since: Date?  // when it began to work, while it does
    var found: String?  // the place where the words of a search were said
}

/// The computer on which a chat's files and commands live.
struct Home: Equatable {
    let id: String, name: String
    let online: Bool
    var steer = true
    var isPC: Bool { id == "pc" }

    init?(_ raw: Any?) {
        guard let raw = raw as? [String: Any], let id = raw["id"] as? String else { return nil }
        self.id = id
        name = raw["name"] as? String ?? "Computer"
        online = raw["online"] as? Bool ?? true
        steer = raw["steer"] as? Bool ?? true
    }
}

struct Item: Identifiable, Equatable {
    enum Part: Equatable {
        case text(String), picture, media(Media), skill(String)
        var isText: Bool { if case .text = self { true } else { false } }
    }
    enum Kind: Equatable {
        case user([Part])
        case agent(String)
        case tool(icon: String, title: String, detail: String)
    }
    let id: String
    var kind: Kind
    var media: [Media] = []      // what a tool looked at or made
    var cut = false              // the PC has more of its output
    var running = false          // a command or tool that is at work now
    var turn: String?            // the turn it belongs to, which an edit goes back to
    var later = false            // a message added while the turn ran; only the first one can be edited
    var versions: Versions?
    var found: [Found] = []      // pictures from the web
}

struct Usage: Equatable {
    var context = 0, lastOut = 0, totalIn = 0, totalOut = 0
    var window: Int?
    var fraction: Double { window.map { $0 > 0 ? min(1, Double(context) / Double($0)) : 0 } ?? 0 }
}

struct Ask: Identifiable, Equatable {
    let id: String
    let thread: String?
    let itemID: String?
    let isQuestion: Bool
    let isFileChange: Bool
    let what: String
    let notes: [String]
    let headline: String      // short form for alerts: "Wants to run a command"
    let brief: String         // and what exactly
    var questions: [Question] = []

    /// All of it, when that is short enough for an alert. A file change is not: its lines are only in the app.
    var whole: String? {
        let all = ([what] + notes).joined(separator: "\n")
        return isFileChange || all.count > 300 ? nil : all
    }
}

struct Directory: Equatable {
    let path: String
    let parent: String?
    let folders: [String]
    let shortcuts: [String]
    var home: Home?
}

struct Conversation {
    let id: String
    let title: String
    let cwd: String
    let items: [Item]
    let busy: Bool
    let usage: Usage?
    let mode: String?
    var earlier: String?         // where older turns go on, when only the newest came
    var home: Home?
    var readOnly = false, offline = false, temporary = false
    var think: Think?
}

/// What stays on top on every device.
struct Pins: Equatable { var chats: [String] = [], folders: [String] = [], files: [String] = [] }

struct ModelChoice: Identifiable, Equatable { let id: String, label: String }

enum Incoming {
    case chats([Chat], next: String?, page: String?, busy: Set<String>, waiting: Set<String>, unread: Set<String>)
    case model(current: String?, available: [ModelChoice], switching: String?)
    case directory(Directory)
    case conversation(Conversation)
    case earlier(String, [Item], String?)
    case fullOutput(String, item: String, text: String)
    case forked(from: String, to: String)
    case ask(Ask)
    case answered(String)
    /// The answer to a search: for which words, and which page of it.
    case searched(String, [Chat], next: String?, page: String?)
    case renamed(String, String, made: Bool)
    case archived(String)
    case relist
    case turnStarted(String)
    case turnCompleted(String, error: String?, interrupted: Bool)
    case item(String, Item, started: Bool)
    case ideas(String, greetings: [String], ideas: [String], words: [String])
    case settings(model: String?, think: Think?, voice: String?, rights: Rights?)
    case reverted(String, turn: String)
    case deleted(String)
    case deleting(String, on: Bool)
    case browsing([String: String])
    case pins(Pins)
    #if os(iOS)
    case webPage(Data)
    #endif
    case vault(Data)
    case memory(Memory)
    case more(Data)
    case remembered(String, Remembered)
    case suggestion(String, String)
    case think(String, Think)
    case foundPictures(FoundAnswer)
    case librarySaved(String)
    case personal(Personal)
    case devices([Device])
    case deviceOutput(String, device: String, text: String)
    case reflex(ReflexNews)
    case locate(String)                   // the AI wants to know where this device is
    case modelWait(String, String?)
    case waiting(String, Waiting)         // messages that were written while the AI works
    case reading(String, Int?, String?)   // how far the model is with reading a long chat or summing it up, and what it is called; nothing when it is through
    case openAsks(Set<String>)            // everything that waits for a yes, in all chats
    case delta(String, item: String, text: String)
    case output(String, item: String, text: String)     // what a running command prints
    case thinking(String, String)
    case thought(String, String)          // the same, now and then, of a chat that is not open here
    case usage(String, Usage)
    case failure(String?, String)
    case images(ready: Bool, [Picture])
    case imageJob(String, percent: Int, stage: String, preview: Int)
    case transfer(String, stage: String, to: String?, problem: String?)
    case mode(String, String)
    case imageDone(String)
    case imageFailed(String, String)
    case library([LibraryItem])
    case libraryHits(LibraryHits)
}

enum Parser {
    static let compacted = "arrow.down.right.and.arrow.up.left"

    static func lastPart(_ path: String) -> String {
        path.split { $0 == "\\" || $0 == "/" }.last.map(String.init) ?? path
    }

    static func pretty(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .withoutEscapingSlashes])
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    static func chats(_ threads: [JSON], since: JSON = [:]) -> [Chat] {
        threads.compactMap { t in
            guard let id = t["id"] as? String else { return nil }
            return Chat(id: id, name: title(t), folder: lastPart(t["cwd"] as? String ?? ""), path: t["cwd"] as? String ?? "",
                        updated: Date(timeIntervalSince1970: (t["updatedAt"] as? NSNumber)?.doubleValue ?? 0), home: Home(t["home"]),
                        since: (since[id] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
                        found: (t["found"] as? String).map { Pastes.plain($0) })
        }
    }

    /// The row shows what was run; opening it shows the full command with its PowerShell wrapper.
    static func shortCommand(_ command: String) -> String {
        if let unix = command.wholeMatch(of: /(?s)\/\S*\/(?:zsh|bash|sh) -l?c (.+)/) { return unix.1.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n")) }
        guard let match = command.firstMatch(of: /(?i)^"?[^"]*?(?:powershell|pwsh)(?:\.exe)?"?\s+(?:-\w+\s+)*?-(?:Command|c)\s+/) else { return command }
        let inner = command[match.range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n"))
        return inner.isEmpty ? command : inner
    }

    /// "web fetch: example.com" instead of a bare tool name.
    static func toolTitle(_ name: String, _ arguments: Any?) -> String {
        let plain = name.replacingOccurrences(of: "_", with: " ")
        let given = arguments as? JSON ?? [:]
        if name == "remember", let note = given["note"] as? String { return "Memory: " + note }
        for key in ["url", "query", "path", "prompt", "text", "element"] {
            if let value = given[key] as? String, !value.isEmpty { return plain + ": " + value }
        }
        return plain
    }

    static func title(_ thread: JSON) -> String {
        for key in ["name", "preview"] {
            if let text = (thread[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return String(Pastes.plain(text).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first?.prefix(80) ?? "New chat")
            }
        }
        return "New chat"
    }

    static func usage(_ value: Any?) -> Usage? {
        guard let value = value as? JSON, let last = value["last"] as? JSON, let total = value["total"] as? JSON else { return nil }
        return Usage(context: last["totalTokens"] as? Int ?? 0, lastOut: last["outputTokens"] as? Int ?? 0,
                     totalIn: total["inputTokens"] as? Int ?? 0, totalOut: total["outputTokens"] as? Int ?? 0,
                     window: value["modelContextWindow"] as? Int)
    }

    static func oneMedia(_ raw: JSON) -> Media? {
        guard let id = raw["media"] as? String else { return nil }
        let width = (raw["width"] as? NSNumber)?.doubleValue ?? 0, type = raw["type"] as? String ?? ""
        return Media(id: id, name: raw["name"] as? String ?? (raw["path"] as? String).map(lastPart) ?? "Picture.jpg", isImage: width > 0 || type.lowercased().contains("image"),
                     width: width, height: (raw["height"] as? NSNumber)?.doubleValue ?? 0, size: (raw["size"] as? NSNumber)?.intValue ?? 0)
    }

    static func media(_ raw: JSON) -> [Media] {
        let inside = (raw["result"] as? JSON)?["content"] as? [JSON] ?? raw["contentItems"] as? [JSON] ?? []
        return ([raw] + inside).compactMap(oneMedia)
    }

    static func items(_ turns: Any?) -> [Item] {
        var items: [Item] = [], places: [String: Int] = [:], begun: Set<String> = []
        for item in (turns as? [JSON] ?? []).flatMap({ turn in (turn["items"] as? [JSON] ?? []).compactMap { item($0, turn: turn["id"] as? String) } }) {  // a repeated id replaces the earlier copy
            var item = item
            if case .user = item.kind, let turn = item.turn, places[item.id] == nil { item.later = !begun.insert(turn).inserted }
            if let place = places[item.id] { items[place] = item } else { places[item.id] = items.count; items.append(item) }
        }
        return items
    }

    static func item(_ raw: JSON, turn: String?) -> Item? {
        guard var made = item(raw) else { return nil }
        made.turn = turn
        made.running = raw["status"] as? String == "inProgress"
        made.versions = Versions(raw["versions"])
        made.found = Found.list(raw["found"])
        return made
    }

    private static func item(_ raw: JSON) -> Item? {
        guard let id = raw["id"] as? String, let type = raw["type"] as? String else { return nil }
        let state = raw["status"] as? String ?? "", status = state == "inProgress" ? "" : state
        func tool(_ icon: String, _ title: String, _ detail: String) -> Item {
            Item(id: id, kind: .tool(icon: icon, title: title, detail: String(detail.prefix(6000))), media: media(raw), cut: raw["outputCut"] as? Bool ?? false)
        }
        switch type {
        case "userMessage":
            let parts = (raw["content"] as? [JSON] ?? []).map { part -> Item.Part in
                if let sent = oneMedia(part) { return .media(sent) }
                if part["type"] as? String == "skill" { return .skill(part["name"] as? String ?? "Skill") }
                return part["type"] as? String == "text" ? .text(part["text"] as? String ?? "") : .picture
            }
            return Item(id: id, kind: .user(parts))
        case "agentMessage":
            return Item(id: id, kind: .agent(raw["text"] as? String ?? ""))
        case "reasoning":
            return nil
        case "commandExecution":
            let command = raw["command"] as? String ?? ""
            let output = raw["aggregatedOutput"] as? String ?? ""
            let said = raw["title"] as? String ?? "", first = said.split(separator: " ").first
            let icon = ["Editing", "Writing", "Creating", "Changing"].contains(first) ? "pencil" : first == "Reading" ? "doc.text" : first == "Searching" ? "magnifyingglass" : "hammer"
            return tool(said.isEmpty ? "terminal" : icon, said.isEmpty ? shortCommand(command) : said, shortCommand(command) + "\n\n" + (output.isEmpty ? status : output))
        case "mcpToolCall":
            let name = raw["tool"] as? String ?? "tool"
            let result = (raw["result"] as? JSON)?["content"] as? [JSON] ?? []
            let text = result.map { $0["text"] as? String ?? "[\($0["type"] as? String ?? "data")]" }.joined(separator: "\n")
            let failure = (raw["error"] as? JSON)?["message"] as? String
            let icon = name.contains("search") ? "magnifyingglass" : name.contains("web") || name.contains("browser") ? "globe" : "wrench"
            return tool(name == "edit_file" ? "pencil" : icon, raw["title"] as? String ?? toolTitle(name, raw["arguments"]),
                        pretty(raw["arguments"] ?? [:]) + "\n\n" + (text.isEmpty ? failure ?? status : text))
        case "fileChange":
            let changes = raw["changes"] as? [JSON] ?? []
            let names = changes.compactMap { ($0["path"] as? String).map(lastPart) }.joined(separator: ", ")
            return tool("pencil", names.isEmpty ? "File change" : "Edited " + names, changes.map {
                ($0["path"] as? String ?? "") + "\n" + ($0["diff"] as? String ?? "")
            }.joined(separator: "\n\n"))
        case "collabAgentToolCall":
            let task = (raw["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let first = task.split(separator: "\n").first.map(String.init) ?? ""
            let what = switch raw["tool"] as? String ?? "" { case "spawnAgent": "Sub-agent: "; case "wait": "Waiting for the sub-agents"; case "closeAgent": "Sub-agent closed"; default: "Message to a sub-agent: " }
            return tool("person.2", what.hasSuffix(": ") ? what + (first.isEmpty ? "started" : String(first.prefix(90))) : what, task.isEmpty ? status : task)
        case "contextCompaction":
            return tool(compacted, "Older messages were summarized to make room", "")
        default:
            return tool("circle.dotted", type, pretty(raw))
        }
    }

    static func ask(_ raw: JSON) -> Ask? {
        guard let key = raw["key"] as? String, let method = raw["method"] as? String else { return nil }
        let p = raw["params"] as? JSON ?? [:]
        let question = method == "item/tool/requestUserInput"
        var what = "", notes: [String] = [], headline = "Has a question for you", brief = ""
        if question {
            what = (p["questions"] as? [JSON] ?? []).compactMap { $0["question"] as? String }.joined(separator: "\n")
            brief = what
        } else {
            let command = p["command"] as? String ?? (p["command"] as? [String])?.joined(separator: " ")
            what = command ?? p["message"] as? String ?? p["reason"] as? String ?? method
            if command != nil, let reason = p["reason"] as? String { notes.append(reason) }
            if let cwd = p["cwd"] as? String { notes.append("In " + cwd) }
            let meta = (p["_meta"] as? JSON)?["tool_params"]
            brief = what
            headline = "Needs your approval"
            if let command { headline = "Wants to run a command"; brief = shortCommand(command) }
            else if method.contains("fileChange") || method == "applyPatchApproval" { headline = "Wants to change files" }
            else if method.contains("permissions") { headline = "Wants more access" }
            else if method.hasPrefix("mcpServer") {
                headline = "Wants to use a tool"
                if let tool = what.firstMatch(of: /tool "([^"]+)"/) { brief = toolTitle(String(tool.1), meta) }
            }
            // everything that is about to be allowed has to be visible
            for extra in [meta, p["permissions"], p["networkApprovalContext"], p["changes"]] {
                if let extra, !(extra is NSNull) { notes.append(pretty(extra)) }
            }
        }
        return Ask(id: key, thread: p["threadId"] as? String, itemID: p["itemId"] as? String, isQuestion: question,
                   isFileChange: method == "item/fileChange/requestApproval", what: what, notes: notes, headline: headline, brief: brief,
                   questions: question ? (p["questions"] as? [JSON] ?? []).compactMap(Question.init) : [])
    }

    static func picture(_ p: JSON) -> Picture? {
        guard let id = p["id"] as? String else { return nil }
        let marks = (p["marks"] as? [JSON] ?? []).map { Mark(x: ($0["x"] as? NSNumber)?.doubleValue ?? 0, y: ($0["y"] as? NSNumber)?.doubleValue ?? 0, text: $0["text"] as? String ?? "") }
        return Picture(id: id, prompt: p["prompt"] as? String ?? "", parent: p["parent"] as? String, marks: marks,
                       width: (p["width"] as? NSNumber)?.doubleValue ?? 1, height: (p["height"] as? NSNumber)?.doubleValue ?? 1,
                       seconds: p["seconds"] as? Int, percent: p["percent"] as? Int, stage: p["stage"] as? String ?? "", preview: p["preview"] as? Int ?? 0,
                       from: p["from"] as? String, looked: p["looked"] as? String)
    }

    static func parse(_ data: Data) -> Incoming? {
        guard let msg = (try? JSONSerialization.jsonObject(with: data)) as? JSON, let type = msg["type"] as? String else { return nil }
        let ids = { (key: String) in Set((msg[key] as? [Any] ?? []).compactMap { $0 as? String }) }
        switch type {
        case "threads":
            let since = msg["since"] as? JSON ?? [:]
            let chats = chats(msg["threads"] as? [JSON] ?? [], since: since)
            if let words = msg["search"] as? String { return .searched(words, chats, next: msg["next"] as? String, page: msg["cursor"] as? String) }
            return .chats(chats, next: msg["next"] as? String, page: msg["cursor"] as? String, busy: ids("busy"), waiting: ids("waiting"), unread: ids("unread"))
        case "model":
            let available = (msg["available"] as? [String: String] ?? [:]).map { ModelChoice(id: $0.key, label: $0.value) }
            return .model(current: msg["current"] as? String, available: available.sorted { $0.label > $1.label },
                          switching: msg["switching"] as? String)
        case "dirs":
            return .directory(Directory(path: msg["path"] as? String ?? "", parent: msg["parent"] as? String,
                                        folders: msg["folders"] as? [String] ?? [], shortcuts: msg["shortcuts"] as? [String] ?? [], home: Home(msg["home"])))
        case "thread":
            guard let t = msg["thread"] as? JSON, let id = t["id"] as? String else { return nil }
            return .conversation(Conversation(id: id, title: title(t), cwd: t["cwd"] as? String ?? "", items: items(t["turns"]),
                                              busy: msg["busy"] as? Bool ?? false, usage: usage(msg["usage"]), mode: msg["mode"] as? String, earlier: msg["earlier"] as? String,
                                              home: Home(msg["home"]), readOnly: msg["readOnly"] as? Bool ?? false, offline: msg["offline"] as? Bool ?? false,
                                              temporary: msg["temporary"] as? Bool ?? false, think: (msg["think"] as? String).flatMap(Think.init)))
        case "devices":
            return .devices((msg["devices"] as? [JSON] ?? []).compactMap { d in
                guard let id = d["id"] as? String else { return nil }
                let yes = { (key: String) in d[key] as? Bool ?? false }
                return Device(id: id, name: d["name"] as? String ?? "Computer", system: d["system"] as? String ?? "", control: d["control"] as? String ?? "off",
                              online: yes("online"), home: yes("home"), steer: yes("steer"), you: yes("you"))
            })
        case "locate": return (msg["ask"] as? String).map(Incoming.locate)
        case "deviceOutput": return .deviceOutput(msg["threadId"] as? String ?? "", device: msg["device"] as? String ?? "", text: msg["text"] as? String ?? "")
        case "reflexDid":
            return .reflex(ReflexNews(device: msg["device"] as? String ?? "", session: msg["session"] as? String ?? "", state: msg["state"] as? String ?? "", words: msg["words"] as? String ?? "",
                                      careful: msg["careful"] as? Bool ?? false, did: msg["did"] as? [String] ?? (msg["did"] as? String).map { [$0] } ?? []))
        case "earlier": return .earlier(msg["threadId"] as? String ?? "", items(msg["turns"]), msg["earlier"] as? String)
        case "output": return .fullOutput(msg["threadId"] as? String ?? "", item: msg["itemId"] as? String ?? "", text: msg["output"] as? String ?? msg["text"] as? String ?? "")
        case "forked": return .forked(from: msg["from"] as? String ?? "", to: msg["to"] as? String ?? "")
        case "ask": return ask(msg).map(Incoming.ask)
        case "answered": return (msg["key"] as? String).map(Incoming.answered)
        case "renamed": return .renamed(msg["threadId"] as? String ?? "", msg["name"] as? String ?? "", made: msg["made"] as? Bool ?? false)
        case "archived": return .archived(msg["threadId"] as? String ?? "")
        case "relist": return .relist
        case "error": return .failure(nil, msg["message"] as? String ?? "Something went wrong.")
        case "images":
            let all = (msg["pictures"] as? [JSON] ?? []) + (msg["jobs"] as? [JSON] ?? [])
            return .images(ready: msg["ready"] as? Bool ?? false, all.compactMap(picture))
        case "imageJob":
            return .imageJob(msg["id"] as? String ?? "", percent: msg["percent"] as? Int ?? 0, stage: msg["stage"] as? String ?? "", preview: msg["preview"] as? Int ?? 0)
        case "mode": return .mode(msg["threadId"] as? String ?? "", msg["mode"] as? String ?? "")
        case "transfer":
            return .transfer(msg["threadId"] as? String ?? "", stage: msg["stage"] as? String ?? "", to: msg["to"] as? String, problem: msg["message"] as? String)
        case "libraryResults":
            let hits = (msg["items"] as? [JSON] ?? []).compactMap { h in
                (h["id"] as? String).map { LibraryHits.Hit(id: $0, why: h["why"] as? String ?? "", snippet: (h["snippet"] as? String ?? "").replacing("\n", with: " ")) }
            }
            return .libraryHits(LibraryHits(seq: (msg["seq"] as? NSNumber)?.intValue ?? 0, query: msg["query"] as? String ?? "", hits: hits, indexing: (msg["indexing"] as? NSNumber)?.intValue ?? 0))
        case "library":
            return .library((msg["items"] as? [JSON] ?? []).compactMap { i in
                guard let id = i["id"] as? String else { return nil }
                return LibraryItem(id: id, name: i["name"] as? String ?? "File", isImage: i["kind"] as? String == "image", generated: i["source"] as? String == "generated",
                                   size: (i["size"] as? NSNumber)?.intValue ?? 0, at: Date(timeIntervalSince1970: (i["at"] as? NSNumber)?.doubleValue ?? 0), chat: i["threadId"] as? String)
            })
        case "ideas":
            return .ideas(msg["mode"] as? String ?? "chat", greetings: msg["greetings"] as? [String] ?? [], ideas: msg["ideas"] as? [String] ?? [], words: msg["words"] as? [String] ?? [])
        case "personal":
            let given = { (key: String) in msg[key] as? String ?? "" }
            return .personal(Personal(name: given("name"), about: given("about"), all: given("all"), chat: given("chat"), coding: given("coding")))
        case "settings": return .settings(model: msg["defaultModel"] as? String, think: (msg["think"] as? String).flatMap(Think.init), voice: msg["voice"] as? String, rights: Rights(msg["rights"]))
        case "reverted": return .reverted(msg["threadId"] as? String ?? "", turn: msg["turnId"] as? String ?? "")
        case "deleted": return .deleted(msg["threadId"] as? String ?? "")
        case "deleting": return .deleting(msg["threadId"] as? String ?? "", on: msg["on"] as? Bool == true)
        case "browsing":
            let open = (msg["chats"] as? [JSON] ?? []).compactMap { one in (one["threadId"] as? String).map { ($0, one["doing"] as? String ?? "") } }
            return .browsing(Dictionary(open) { $1 })
        case "signins", "signinView": return .vault(data)
        case "pins": return .pins(Pins(chats: msg["chats"] as? [String] ?? [], folders: msg["folders"] as? [String] ?? [], files: msg["files"] as? [String] ?? []))
    #if os(iOS)
        case "browser": return .webPage(data)
    #endif
        case let name where name.hasPrefix("vault"): return .vault(data)
        case "memory": return .memory(Memory(msg))
        case let name where More.kinds.contains(name): return .more(data)
        case "suggestion": return .suggestion(msg["threadId"] as? String ?? "", msg["text"] as? String ?? "")
        case "remembered", "forgot": return .remembered(msg["threadId"] as? String ?? "", Remembered(id: msg["id"] as? String ?? "", text: msg["text"] as? String ?? "", forgot: type == "forgot", turn: msg["turnId"] as? String))
        case "think": return (msg["think"] as? String).flatMap(Think.init).map { .think(msg["threadId"] as? String ?? "", $0) }
        case "pictures": return .foundPictures(FoundAnswer(seq: (msg["seq"] as? NSNumber)?.intValue ?? 0, found: Found.list(msg["found"]), message: msg["message"] as? String ?? ""))
        case "librarySaved": return .librarySaved(msg["media"] as? String ?? "")
        case "queued": return .waiting(msg["threadId"] as? String ?? "", Waiting(msg))
        case "thought": return .thought(msg["threadId"] as? String ?? "", msg["text"] as? String ?? "")
        case "reading": return .reading(msg["threadId"] as? String ?? "", msg["percent"] as? Int, msg["words"] as? String ?? (msg["percent"] is Int ? "Reading the chat" : nil))
        case "openAsks": return .openAsks(ids("keys"))
        case "modelWait": return .modelWait(msg["threadId"] as? String ?? "", msg["why"] as? String)
        case "imageDone": return .imageDone(msg["id"] as? String ?? "")
        case "imageFailed": return .imageFailed(msg["id"] as? String ?? "", msg["message"] as? String ?? "The picture could not be made.")
        case "event":
            let p = msg["params"] as? JSON ?? [:]
            guard let thread = p["threadId"] as? String else { return nil }
            switch msg["method"] as? String {
            case "turn/started": return .turnStarted(thread)
            case "turn/completed":
                let turn = p["turn"] as? JSON ?? [:]
                return .turnCompleted(thread, error: (turn["error"] as? JSON)?["message"] as? String,
                                      interrupted: turn["status"] as? String == "interrupted")
            case "item/started", "item/completed": return (p["item"] as? JSON).flatMap { item($0, turn: p["turnId"] as? String) }.map { .item(thread, $0, started: msg["method"] as? String == "item/started") }
            case "item/agentMessage/delta":
                return .delta(thread, item: p["itemId"] as? String ?? "", text: p["delta"] as? String ?? "")
            case "item/commandExecution/outputDelta":
                return .output(thread, item: p["itemId"] as? String ?? "", text: p["delta"] as? String ?? "")
            case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta": return .thinking(thread, p["delta"] as? String ?? "")
            case "item/reasoning/summaryPartAdded": return .thinking(thread, "\n")
            case "thread/tokenUsage/updated": return usage(p["tokenUsage"]).map { .usage(thread, $0) }
            case "error" where p["willRetry"] as? Bool == true: return .reading(thread, nil, "Connecting to the model again")  // Codex tries again by itself
            case "error": return .failure(thread, (p["error"] as? JSON)?["message"] as? String ?? "Error")
            default: return nil
            }
        default: return nil
        }
    }
}
