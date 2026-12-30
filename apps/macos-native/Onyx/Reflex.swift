// Onyx Reflex: understands simple commands while they are still being spoken, without a language model.
//
// The rules are those of the Windows app (reflex.rs) and its tests are in tests/reflex_tests.swift; change both together.
// Speech arrives as "words so far", again and again, and earlier words can still change. Every time, the whole text is
// read anew into steps and compared with what was already done. That is why nothing is done twice, and why a changed word
// changes course. Only commands that are clear AND harmless run early. This file has no side effects.
import Foundation

enum Command: Equatable {
    /// An app: shows its window, or starts it. The number counts up with "no, the other one".
    case open(String, Int), switchTo(String, Int)
    case folder(String), browse(String), search(String)
    case scroll(down: Bool, amount: Int)                    // 1 a little, 2 usual, 3 a lot, 9 to the end
    case back, forward, reload, newTab, nextTab, previousTab, closeTab, closeWindow
    case media(String)                                      // play, pause, next, previous
    case volume(Int), volumeTo(Int), mute(Bool)             // steps up or down
    case window(String)                                     // minimize, maximize, restore, left, right, desktop
    case click(String, Int), type(String), key(String)
    case zoom(Int)                                          // 1 in, -1 out, 0 usual size
    case keys(String)                                       // keys together, such as "main+t"; main is Command here, Ctrl on a PC
    case point(String, Int)                                 // moves the mouse to a control, to show where it is; nothing is pressed
    case nothing                                            // "never mind"

    /// Can be done once more without a thought.
    var repeatable: Bool {
        switch self {
        case .scroll, .back, .forward, .reload, .newTab, .nextTab, .previousTab, .volume, .media("next"), .media("previous"), .zoom(1), .zoom(-1): true
        case .keys(let k): ["tab", "space", "up", "down", "left", "right", "pageup", "pagedown", "main+z", "main+y"].contains(k)
        default: false
        }
    }
}

enum Phase { case partial, pause, final }                   // words are still coming; none for half a second; the end

enum ReflexEvent: Equatable {
    case run(Command), change(undo: Command, with: Command), undo(Command)
    case confirm(Command)                                   // runs only after the person confirmed it
    /// For the language model: everything that was said and what was already done. `careful`: it must confirm first.
    case model(text: String, did: [Command], careful: Bool)
    case stop
}

/// What is on the computer right now. Filled in the background, so matching never waits for it.
struct Sight {
    struct Control { let name: String, harmless: Bool, plain: String }   // tabs, tree and list items only select something, so they may be chosen early
    struct App { let name: String, full: String, short: String }
    var apps: [App] = [], windows: [String] = [], controls: [Control] = []

    init() {}
    init(apps: [String], windows: [String], controls: [(String, Bool)]) {
        self.apps = apps.map { name in
            let full = Words.normal(name), parts = full.split(separator: " ", maxSplits: 1).map(String.init)
            return App(name: name, full: full, short: parts.count == 2 && Words.vendors.contains(parts[0]) ? parts[1] : full)
        }
        self.windows = windows.map(Words.normal)
        self.controls = controls.map { Control(name: $0.0, harmless: $0.1, plain: Words.normal($0.0)) }
    }
}

enum Words {
    static let polite: Set = ["please", "um", "uh", "hey", "ok", "okay", "now", "just", "so", "onyx", "alright", "well", "quickly", "also", "and", "then", "next"]
    static let verbs: Set = ["open", "launch", "start", "switch", "go", "scroll", "new", "search", "google", "play", "pause", "resume", "skip", "volume", "turn", "mute", "unmute", "minimize",
        "maximize", "restore", "snap", "show", "click", "press", "tap", "type", "write", "close", "reload", "refresh", "stop", "previous", "louder", "quieter", "set", "back", "zoom", "paste"]
    static let risky: Set = ["send", "post", "buy", "purchase", "order", "pay", "checkout", "delete", "remove", "erase", "submit", "publish", "tweet", "reply", "share", "uninstall", "format", "transfer",
        "confirm", "donate", "subscribe", "unsubscribe", "book", "bid", "sell", "trash", "discard", "empty", "accept", "agree", "allow", "install", "shutdown", "restart"]
    static let vendors: Set = ["google", "microsoft", "adobe", "mozilla", "apple"]
    static let aliases = ["vs code": "visual studio code", "vscode": "visual studio code", "explorer": "finder", "file explorer": "finder", "files": "finder", "my files": "finder",
        "cmd": "terminal", "command prompt": "terminal", "the terminal": "terminal", "the calculator": "calculator", "settings": "system settings"]
    static let sites = ["youtube": "youtube.com", "google": "google.com", "gmail": "mail.google.com", "github": "github.com", "reddit": "reddit.com", "wikipedia": "wikipedia.org",
        "netflix": "netflix.com", "twitter": "x.com", "amazon": "amazon.com", "twitch": "twitch.tv", "google maps": "maps.google.com", "chatgpt": "chatgpt.com"]
    static let folders: Set = ["downloads", "documents", "desktop", "pictures", "music", "videos"]

    static func plain(_ word: some StringProtocol) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." }).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    static func normal(_ text: String) -> String {
        text.split { $0.isWhitespace || "-_/|:,()".contains($0) }.map { plain($0) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func isRisky(_ text: String) -> Bool { normal(text).split(separator: " ").contains { risky.contains(String($0)) } }
    /// Are these words, whole and in this order, among the others? Asked for every button on screen, so it looks at plain bytes.
    static func has(_ all: String, _ part: String) -> Bool {
        let a = all.utf8, p = part.utf8
        guard p.count <= a.count, !p.isEmpty else { return false }
        if a.count == p.count { return all == part }
        return a.withContiguousStorageIfAvailable { a in p.withContiguousStorageIfAvailable { p in
            var from = 0
            while from + p.count <= a.count, let found = memmem(a.baseAddress! + from, a.count - from, p.baseAddress!, p.count) {
                let at = a.baseAddress!.distance(to: found.assumingMemoryBound(to: UInt8.self)), end = at + p.count
                if at == 0 || a[at - 1] == 32, end == a.count || a[end] == 32 { return true }
                from = at + 1
            }
            return false
        } ?? false } ?? (" " + all + " ").contains(" " + part + " ")
    }
}

private enum When { case now, pause, end
    var atMostPause: When { self == .now ? .pause : self }
}

private struct Reader {
    struct Step { var command: Command, when: When, risky: Bool }
    typealias One = (command: Command, when: When, end: Int, risky: Bool)

    let words: ArraySlice<String>, raw: ArraySlice<String>, scene: Sight, last: Command?
    private let tails: [String]     // the words from each place on, each followed by a space

    init(_ words: ArraySlice<String>, _ raw: ArraySlice<String>, _ scene: Sight, _ last: Command?) {
        self.last = last
        self.words = ArraySlice(Array(words)); self.raw = ArraySlice(Array(raw)); self.scene = scene
        var tails = [""]
        for word in words.reversed() { tails.append(word + " " + tails.last!) }
        self.tails = tails.reversed()
    }

    /// The length of the longest pattern the words at `at` start with.
    func any(_ at: Int, _ patterns: [String]) -> Int? {
        guard at < words.count else { return nil }
        let here = tails[at].utf8
        var most: Int?
        for pattern in patterns where here.starts(with: pattern.utf8) && here.dropFirst(pattern.utf8.count).first == 32 {
            most = max(most ?? 0, pattern.utf8.reduce(1) { $0 + ($1 == 32 ? 1 : 0) })
        }
        return most
    }

    private static let corrections = ["no", "no no", "no wait", "wait", "wait no", "actually", "sorry", "i mean", "no i mean", "not that", "no not that", "not that one", "no not that one", "oops"]
    private static let retakes = ["never mind", "nevermind", "cancel that", "undo that", "undo it", "again", "one more time", "do it again", "once more"]

    /// Something new begins here, so the words before it are complete.
    func begins(_ at: Int) -> Bool {
        guard at < words.count else { return false }
        if Words.verbs.contains(words[at]) || Words.risky.contains(words[at]) { return true }
        if ["and", "then", "also", "please", "now"].contains(words[at]) { return at + 1 == words.count || begins(at + 1) }
        return any(at, Self.corrections) != nil || any(at, Self.retakes) != nil
    }

    private func apps(_ said: String) -> (String?, Bool) {
        let heard = Words.aliases[said] ?? said
        if let found = scene.apps.first(where: { $0.full == heard }) ?? scene.apps.first(where: { $0.short == heard }) {
            // more words, or the rest of this word, could still turn it into another app
            return (found.name, !scene.apps.contains { $0.full != heard && $0.short != heard && ($0.full.utf8.starts(with: heard.utf8) || $0.short.utf8.starts(with: heard.utf8)) })
        }
        let holding = heard.count > 2 ? scene.apps.filter { Words.has($0.full, heard) } : []
        return (holding.count == 1 ? holding[0].name : nil, false)
    }

    /// The longest run of words from `at` for which `find` knows something, how sure it is, and where it ends.
    private func named<T>(_ at: Int, _ find: (String) -> (T, Bool)?) -> (T, When, Int)? {
        let start = at + (any(at, ["the", "my", "a", "up"]) ?? 0)
        for from in start == at ? [at] : [at, start] {
            for stop in stride(from: min(words.count, from + 7), to: from, by: -1) {
                guard let (what, sure) = find(words[from..<stop].joined(separator: " ")) else { continue }
                let end = stop + (any(stop, ["app", "window", "program", "for me", "website", "please"]) ?? 0)
                if end == words.count { return (what, sure ? .now : .pause, end) }
                return begins(end) ? (what, .now, end) : nil  // otherwise it means something else
            }
        }
        return nil
    }

    private func target(_ at: Int) -> One? {
        if let n = any(at, ["a new tab", "new tab", "another tab"]) { return (.newTab, .now, at + n, false) }
        if let (name, when, end) = named(at, { heard -> (String, Bool)? in let (app, sure) = apps(heard); return app.map { ($0, sure) } }) { return (.open(name, 0), when, end, false) }
        let start = at + (any(at, ["the", "my"]) ?? 0)
        if start < words.count, Words.folders.contains(words[start]) {
            let end = start + 1 + (any(start + 1, ["folder"]) ?? 0)
            if end == words.count || begins(end) { return (.folder(words[start]), end > start + 1 ? .now : .pause, end, false) }
        }
        return site(at)
    }

    private func site(_ at: Int) -> One? {
        let found = named(at) { heard -> (String, Bool)? in
            if let known = Words.sites[heard] { return ("https://" + known, false) }
            let address = heard.replacingOccurrences(of: " dot ", with: ".")
            guard !address.contains(" "), let dot = address.lastIndex(of: "."), dot != address.startIndex else { return nil }
            let tail = address[address.index(after: dot)...]
            return (2...6).contains(tail.count) && tail.allSatisfy { $0.isASCII && $0.isLetter } ? ("https://" + address, false) : nil
        }
        return found.map { (.browse($0.0), $0.1.atMostPause, $0.2, false) }
    }

    /// Free text runs to the end, or to "and then" with another command.
    private func text(_ at: Int) -> (String, Int)? {
        guard at < words.count else { return nil }
        let end = (at..<words.count).first { any($0, ["and then"]) != nil && $0 + 2 < words.count && begins($0 + 2) } ?? words.count
        return end > at ? (raw[at..<end].joined(separator: " "), end) : nil
    }

    /// "control t", "cmd+shift+t", "page down". Keys that can send, close or delete something are confirmed.
    private func keys(_ at: Int) -> (String, Int, Bool)? {
        guard at < raw.count else { return nil }
        let written = raw[at].lowercased()
        var parts: [String] = [], end = at
        // written together, the signs between the keys are only in the raw words
        if written.contains("+"), written.count > 2 { parts = written.split(separator: "+").map { Words.plain($0) }; end = at + 1 }
        else { while end < words.count, end < at + 5, end == at || !begins(end) { parts.append(words[end]); end += 1 } }
        var holds: Set<String> = [], key: String?, n = 0
        while n < parts.count {
            let part = parts[n], next = n + 1 < parts.count ? parts[n + 1] : ""
            switch part {
            case "control", "ctrl", "command", "cmd": holds.insert("main")
            case "shift": holds.insert("shift")
            case "alt", "option": holds.insert("alt")
            case "page" where ["up", "down"].contains(next): key = "page" + next; n += 1
            case "plus", "key", "the", "arrow": break
            case "up", "down", "left", "right", "space", "tab", "enter", "escape", "home", "end", "backspace", "delete": if key != nil { return nil }; key = part
            default:
                guard key == nil, !holds.isEmpty, part.utf8.count == 1, let c = part.first, c.isASCII, c.isLetter || c.isNumber else { return nil }
                key = part
            }
            n += 1
        }
        guard let key else { return nil }
        if holds.isEmpty, ["enter", "escape", "tab"].contains(key) { return nil }  // these have their own rule
        let order = ["main", "alt", "shift"].filter(holds.contains)
        let calm = switch order {
        case []: !["enter", "delete", "backspace"].contains(key)
        case ["main"]: "tnflacvzyrs0123456789".contains(key) || ["home", "end", "left", "right"].contains(key)
        case ["shift"]: ["tab", "left", "right", "up", "down"].contains(key)
        case ["main", "shift"]: ["t", "z", "tab"].contains(key)
        default: false
        }
        return ((order + [key]).joined(separator: "+"), end, !calm)
    }

    private static let repeats = ["again", "one more time", "do it again", "once more"]

    /// "again", "a little more": what was done last, now or the time before.
    private func more(_ at: Int, _ last: Command) -> (Command, Int)? {
        let whole = { (n: Int) in at + n == words.count || begins(at + n) }
        if let n = any(at, Self.repeats + ["do that again"]), whole(n) { return last.repeatable ? (last, n) : nil }
        guard let n = any(at, ["more", "a little more", "a bit more", "keep going", "keep scrolling", "further", "a lot more", "even more"]), whole(n) else { return nil }
        switch last {
        case .scroll(let down, _): return (.scroll(down: down, amount: any(at, ["a little more", "a bit more"]) != nil ? 1 : any(at, ["a lot more"]) != nil ? 3 : 2), n)
        case .volume, .zoom(1), .zoom(-1): return (last, n)
        default: return nil
        }
    }

    private static let edits: [([String], String)] = [
        (["copy", "copy it", "copy that", "copy this"], "main+c"), (["paste", "paste it", "paste that", "paste it here", "paste here"], "main+v"), (["select all", "select everything"], "main+a"),
        (["save", "save it", "save this", "save the file", "save the document"], "main+s"), (["undo", "undo the last change"], "main+z"), (["redo", "redo it"], "main+y")]

    private func click(_ at: Int) -> One? {
        let start = at + (any(at, ["on the", "on", "the"]) ?? 0)
        let found = named(start) { heard -> (Sight.Control, Bool)? in
            var want = heard
            for word in [" button", " tab", " link"] { while want.hasSuffix(word) { want.removeLast(word.count) } }
            var place = scene.controls.firstIndex { $0.plain == want }
            if place == nil {
                let near = scene.controls.indices.filter { Words.has(scene.controls[$0].plain, want) }
                if near.count == 1 { place = near[0] }
            }
            guard let place else { return nil }
            return (scene.controls[place], scene.controls[place].plain == want && !scene.controls.contains { $0.plain != want && $0.plain.utf8.starts(with: want.utf8) })
        }
        guard let (control, when, end) = found else { return nil }
        let danger = Words.isRisky(control.name) || Words.isRisky(words[start..<end].joined(separator: " "))
        return (.click(control.name, 0), danger || !control.harmless ? .end : when, end, danger)
    }

    private static let sides: [(String, [String])] = ["left", "right"].map { side in
        (side, ["snap", "snap it", "snap this", "snap this window", "snap the window", "move this window", "move the window", "put this window", "move it", "put it"]
            .flatMap { lead in ["", " to", " to the", " on the"].map { lead + $0 + " " + side } })
    }

    private func number(_ at: Int) -> (Int, Int)? {
        guard at < words.count else { return nil }
        if let n = Int(words[at]) { return (0...100).contains(n) ? (n, 1) : nil }
        guard let ten = ["zero", "ten", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred"].firstIndex(of: words[at]) else { return nil }
        let five = at + 1 < words.count && words[at + 1] == "five" && (2..<10).contains(ten)
        return (ten * 10 + (five ? 5 : 0), five ? 2 : 1)
    }

    private func one(_ at: Int) -> One? {
        // complete as soon as it is heard, or only when nothing follows that would give it another meaning
        func fixed(_ command: Command, _ n: Int) -> One? { (command, .now, at + n, false) }
        func alone(_ command: Command, _ n: Int) -> One? { at + n == words.count || begins(at + n) ? (command, .pause, at + n, false) : nil }

        if let n = any(at, ["scroll down", "scroll up"]) {
            let down = words[at + 1] == "down", more = at + n
            if let k = any(more, ["to the bottom", "to the top", "to the end", "all the way", "all the way to the bottom", "all the way to the top"]) { return fixed(.scroll(down: down, amount: 9), n + k) }
            if let k = any(more, ["a little", "a bit", "a little bit", "slightly", "a little more", "a bit more"]) { return fixed(.scroll(down: down, amount: 1), n + k) }
            if let k = any(more, ["a lot", "more", "further", "a lot more"]) { return fixed(.scroll(down: down, amount: 3), n + k) }
            return fixed(.scroll(down: down, amount: 2), n)
        }
        if let n = any(at, ["scroll to the bottom", "go to the bottom", "scroll to the end"]) { return fixed(.scroll(down: true, amount: 9), n) }
        if let n = any(at, ["scroll to the top", "go to the top", "scroll back up", "back to the top"]) { return fixed(.scroll(down: false, amount: 9), n) }
        if let n = any(at, ["go back a page", "go back one page", "go back to the previous page", "go back to the last page", "previous page"]) { return fixed(.back, n) }
        if let n = any(at, ["go forward", "go forward a page"]) { return fixed(.forward, n) }
        if let n = any(at, ["reload the page", "refresh the page", "reload this page", "refresh this page"]) { return fixed(.reload, n) }
        if let n = any(at, ["reload", "refresh"]) { return alone(.reload, n) }
        if let n = any(at, ["new tab"]) { return fixed(.newTab, n) }
        if let n = any(at, ["go to the next tab", "next tab", "switch to the next tab"]) { return fixed(.nextTab, n) }
        if let n = any(at, ["go to the previous tab", "previous tab", "switch to the previous tab"]) { return fixed(.previousTab, n) }
        if let n = any(at, ["play the music", "resume the music", "play the video", "resume the video", "resume playing", "unpause"]) { return fixed(.media("play"), n) }
        if let n = any(at, ["pause the music", "pause the video", "pause the song", "stop the music", "stop the video", "stop the song", "stop playing"]) { return fixed(.media("pause"), n) }
        if let n = any(at, ["next song", "next track", "skip this song", "skip the song", "play the next song", "skip song"]) { return fixed(.media("next"), n) }
        if let n = any(at, ["previous song", "previous track", "play the previous song", "last song"]) { return fixed(.media("previous"), n) }
        if let n = any(at, ["play", "resume"]) { return alone(.media("play"), n) }
        if let n = any(at, ["pause", "pause it"]) { return alone(.media("pause"), n) }
        if let n = any(at, ["volume up", "turn the volume up", "turn up the volume", "turn the music up", "turn up the music", "louder", "make it louder"]) { return fixed(.volume(5), n) }
        if let n = any(at, ["volume down", "turn the volume down", "turn down the volume", "turn the music down", "turn down the music", "quieter", "make it quieter"]) { return fixed(.volume(-5), n) }
        if let n = any(at, ["turn it up", "turn it down"]) { return alone(.volume(words[at + 2] == "up" ? 5 : -5), n) }
        if let n = any(at, ["set the volume to", "set volume to", "volume to", "turn the volume to", "volume at"]) {
            guard let (value, used) = number(at + n) else { return nil }
            if let k = any(at + n + used, ["percent"]) { return fixed(.volumeTo(value), n + used + k) }
            return alone(.volumeTo(value), n + used)
        }
        if let n = any(at, ["mute the volume", "mute the sound", "mute the pc", "mute the mac", "mute the computer"]) { return fixed(.mute(true), n) }
        if let n = any(at, ["unmute", "unmute the volume", "unmute the sound"]) { return alone(.mute(false), n) }
        if let n = any(at, ["mute", "mute it"]) { return alone(.mute(true), n) }
        if let n = any(at, ["show the desktop", "show desktop", "minimize everything", "minimize all windows", "minimize all the windows"]) { return fixed(.window("desktop"), n) }
        for what in ["minimize", "maximize", "restore"] where words[at] == what {
            if let n = any(at + 1, ["this window", "the window", "this", "it", "window"]) { return n == 2 ? fixed(.window(what), n + 1) : alone(.window(what), n + 1) }
            return alone(.window(what), 1)
        }
        for (side, patterns) in Self.sides { if let n = any(at, patterns) { return fixed(.window(side), n + (any(at + n, ["side", "half"]) ?? 0)) } }
        if let n = any(at, ["search the web for", "search online for", "search google for", "search for", "google"]) { return text(at + n).map { (.search($0.0), .end, $0.1, false) } }
        if let n = any(at, ["type", "type in"]) { return text(at + n).map { (.type($0.0), .end, $0.1, false) } }
        if words[at] == "write" { return nil }  // "write an email" is a task, "write hello" is dictation; only "type" is certain
        if let n = any(at, ["zoom in", "zoom in more", "zoom in a little", "zoom in a bit"]) { return fixed(.zoom(1), n) }
        if let n = any(at, ["zoom out", "zoom out more", "zoom out a little", "zoom out a bit"]) { return fixed(.zoom(-1), n) }
        if let n = any(at, ["reset the zoom", "reset zoom", "zoom back to normal", "normal zoom", "actual size"]) { return fixed(.zoom(0), n) }
        for (said, keys) in Self.edits {
            if let n = any(at, said), at + n == words.count || ["and", "then"].contains(words[at + n]) || begins(at + n) { return (.keys(keys), .end, at + n, false) }
        }
        if let n = any(at, ["press", "hit"]), let (keys, end, risky) = keys(at + n) { return (.keys(keys), .end, end, risky) }
        if let n = any(at, ["where is", "wheres", "point to", "point at", "show me where to find"]) {
            guard let found = click(at + n), case let .click(name, nth) = found.command else { return nil }
            return (.point(name, nth), .end, found.end, false)
        }
        if let n = any(at, ["press enter", "press escape", "press tab"]) {
            return (.key(words[at + 1]), .end, at + n, words[at + 1] == "enter")  // Enter can send or submit, so it is confirmed like Send
        }
        if let n = any(at, ["click", "press", "tap", "select", "choose"]) { return click(at + n) }
        if let n = any(at, ["close this tab", "close the tab", "close tab"]) { return (.closeTab, .end, at + n, false) }
        if let n = any(at, ["close this window", "close the window", "close this", "close it", "close window"]) {
            return at + n == words.count || begins(at + n) ? (.closeWindow, .end, at + n, false) : nil
        }
        if let n = any(at, ["switch to", "go to", "go back to", "switch back to", "show me", "bring up"]) {
            let direct = target(at + n)
            if let direct, case .open(let name, _) = direct.command { return (.switchTo(name, 0), direct.when, direct.end, false) }
            let window = named(at + n) { heard -> (String, Bool)? in
                let hits = scene.windows.reduce(0) { $0 + (Words.has($1, heard) ? 1 : 0) }
                return hits > 0 && heard.count > 2 ? (heard, hits == 1) : nil
            }
            if let (name, when, end) = window { return (.switchTo(name, 0), when.atMostPause, end, false) }
            return direct
        }
        if let n = any(at, ["go back", "back"]) { return alone(.back, n) }
        if let n = any(at, ["open", "open up", "launch", "start"]) { return target(at + n) }
        // a bare "send it" with exactly that button in view
        if Words.risky.contains(words[at]) {
            let n = 1 + (any(at + 1, ["it", "this", "that"]) ?? 0)
            if at + n == words.count, let control = scene.controls.first(where: { $0.plain == words[at] }) { return (.click(control.name, 0), .end, at + n, true) }
        }
        return nil
    }

    /// The steps that were understood, and where the rest begins.
    func read() -> ([Step], Int?) {
        var steps: [Step] = [], at = 0
        while true {
            while at < words.count, Words.polite.contains(words[at]), any(at, ["next song", "next track", "next tab"]) == nil { at += 1 }
            if let n = any(at, ["can you", "could you", "would you", "will you", "i want you to", "go ahead and", "lets", "let us"]) { at += n; continue }
            if at >= words.count { return (steps, nil) }
            if steps.isEmpty, let last, let (command, n) = more(at, last) {
                var when = When.pause
                if case .keys = command { when = .end }
                steps.append(Step(command: command, when: when, risky: false))
                at += n
                continue
            }
            if let last = steps.last {
                if any(at, Self.repeats) == nil, let (command, n) = more(at, last.command) {
                    steps.append(Step(command: command, when: .pause, risky: false))
                    at += n
                    continue
                }
                if let n = any(at, ["never mind", "nevermind", "cancel that", "undo that", "undo it", "no undo that"]) {
                    steps[steps.count - 1].command = .nothing
                    at += n
                    continue
                }
                if let n = any(at, ["again", "one more time", "do it again", "once more"]) {
                    steps.append(Step(command: last.command, when: last.risky ? .end : .now, risky: last.risky))
                    at += n
                    continue
                }
                if let n = any(at, Self.corrections) {
                    at += n
                    if at == words.count { return (steps, nil) }
                    if let k = any(at, ["the other one", "the other", "other one", "the next one", "the second one"]) {
                        switch last.command {
                        case let .open(name, nth): steps[steps.count - 1].command = .open(name, nth + 1)
                        case let .switchTo(name, nth): steps[steps.count - 1].command = .switchTo(name, nth + 1)
                        case let .click(name, nth): steps[steps.count - 1].command = .click(name, nth + 1)
                        default: return (steps, at)
                        }
                        if last.when == .pause { steps[steps.count - 1].when = .now }  // said plainly, so there is nothing to wait for
                        at += k
                        continue
                    }
                    var next = one(at)
                    if next == nil {
                        switch last.command {
                        case .open, .browse, .folder: next = target(at)
                        case .switchTo:
                            next = target(at)
                            if let found = next, case let .open(name, nth) = found.command { next = (.switchTo(name, nth), found.when, found.end, found.risky) }
                        case .click: next = click(at)
                        default: break
                        }
                    }
                    guard let next else { return (steps, at) }
                    steps[steps.count - 1] = Step(command: next.command, when: next.when, risky: next.risky)
                    at = next.end
                    continue
                }
            }
            guard let next = one(at) else { return (steps, at) }
            steps.append(Step(command: next.command, when: next.when, risky: next.risky))
            at = next.end
        }
    }
}

struct Matcher {
    private var done: [Command] = [], swaps = 0
    private var from = 0, stopped = false       // words before `from` were ended by "stop"
    private var last: Command?                  // of the time before, for "again"

    /// For the next time somebody speaks. Only what was done last is kept.
    mutating func fresh() { let kept = last; self = Matcher(); last = kept }

    /// Words that only refine what already runs do not start it a second time.
    private static func same(_ a: Command, _ b: Command) -> Bool {
        if case let .scroll(x, m) = a, case let .scroll(y, n) = b { return x == y && (n != 9 || m == n) }
        return a == b
    }

    mutating func feed(_ text: String, _ phase: Phase, _ scene: Sight) -> [ReflexEvent] {
        let both = text.split(whereSeparator: \.isWhitespace).map { (raw: String($0), plain: Words.plain($0)) }.filter { !$0.plain.isEmpty }
        let words = both.map(\.plain), raw = both.map(\.raw)
        var out: [ReflexEvent] = []

        // "stop" counts anywhere it starts a phrase, before anything else is looked at
        let begin = min(from, words.count)
        let music = { (k: Int) in k + 1 < words.count && ["the", "playing"].contains(words[k + 1]) }
        if stopped, music(begin) { stopped = false }  // it was "stop the music" after all
        let skip = begin + (stopped ? 1 : 0)
        let place = skip < words.count ? (skip..<words.count).last { k in
            words[k] == "stop" && !music(k) && (k == 0 || !["dont", "not", "never", "to", "bus", "full", "non"].contains(words[k - 1]))
        } : nil
        if let place, place + 1 >= words.count || ["it", "that", "stop", "everything", "now", "please", "no"].contains(words[place + 1]) || place == skip {
            from = place; stopped = true
            done = []; swaps = 0; last = nil
            out.append(.stop)
        }
        var start = min(from, words.count) + (stopped ? 1 : 0)
        while stopped, start < words.count, ["it", "that", "stop", "everything", "now"].contains(words[start]) { start += 1 }
        start = min(start, words.count)

        let reader = Reader(words[start...], raw[start...], scene, last), (steps, rest) = reader.read()
        var blocked = false
        for (i, step) in steps.enumerated() {
            let closed = i < steps.count - 1 || rest != nil, old = i < done.count ? done[i] : nil
            if let old, Self.same(old, step.command) { continue }
            let allowed = switch step.when { case .now: true; case .pause: phase != .partial || closed; case .end: phase == .final }
            // changing course over and over means the words are not settled yet
            if !allowed || (old != nil && swaps >= 2 && phase == .partial) { blocked = true; break }  // later steps must not overtake this one
            if step.risky { out.append(.confirm(step.command)) } else {
                switch (old, step.command) {
                case (let undo?, .nothing): out.append(.undo(undo))
                case (nil, .nothing): done.append(.nothing); continue
                case (.scroll(let a, _)?, .scroll(let b, _)) where a == b: out.append(.run(step.command))  // further the same way: nothing to undo
                case (let undo?, let with): out.append(.change(undo: undo, with: with))
                case (nil, let command): out.append(.run(command))
                }
            }
            if old != nil { swaps += 1; done[i] = step.command } else { done.append(step.command) }
        }
        if phase == .final {
            if let rest, !blocked {
                out.append(.model(text: text.trimmingCharacters(in: .whitespacesAndNewlines), did: done.filter { $0 != .nothing }, careful: Words.isRisky(reader.raw[rest...].joined(separator: " "))))
            }
            let real = done.last { $0 != .nothing }
            last = done.isEmpty ? last : real.flatMap { $0.repeatable ? $0 : nil }
            fresh()
        }
        return out
    }
}
