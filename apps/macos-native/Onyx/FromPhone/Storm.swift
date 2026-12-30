// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Test builds only: whatever happens in a chat, some of its messages must be on the screen. Made-up messages of the PC and pulls on the
// list come in random order, and after each the screen is looked at.
#if DEBUG
import SwiftUI

@MainActor enum Storm {
    nonisolated(unsafe) static var on = false
    private static var state: UInt64 = 1

    private static func dice(_ n: Int) -> Int {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Int(state % UInt64(n))
    }

    private static func words(_ n: Int, _ id: String) -> String {
        (0..<max(1, n)).map { "\(id) line \($0) with some words that fill a line or two of the window, and then a few more of them" }.joined(separator: "\n\n")
    }

    private static func page(_ turns: Range<Int>, busy: Bool, type: String = "thread") -> JSON {
        let all: [JSON] = turns.map { t in
            ["id": "t\(t)", "items": [["type": "userMessage", "id": "u\(t)", "content": [["type": "text", "text": "question \(t)"]]],
                                      ["type": "agentMessage", "id": "a\(t)", "text": words(1 + t * 7 % 9, "answer")]] as [JSON]]
        }
        if type == "earlier" { return ["type": "earlier", "threadId": "storm", "turns": all, "earlier": NSNull()] }
        return ["type": "thread", "thread": ["id": "storm", "name": "storm", "cwd": "C:\\x", "turns": all] as JSON, "busy": busy, "earlier": "more"]
    }

    static func study(_ store: Store, _ state: String) {
        let steps = ["Look up how much caffeine a cup has", "Compare studies on sleep from the last ten years, also those that found nothing, and say how large they were", "Find out what sleep doctors advise", "Compare decaf brands and prices"]
        let plan: JSON = ["state": state, "title": "Green tea and sleep", "steps": state == "planning" ? [] : steps, "searches": 3, "pages": 1, "now": "caffeine in green tea"]
        store.feed(["type": "research", "threadId": "storm", "plan": state.isEmpty ? NSNull() : plan])
    }

    /// The box of a deep research in its three states, for a look.
    static func studies(_ store: Store, shot: (String) -> Void) async {
        on = true
        store.phase = .ready  // past the sign-in: nothing here needs the PC
        defer { on = false }
        store.feed(page(56..<60, busy: false))
        for state in ["planning", "ready", "running"] {
            study(store, state)
            try? await Task.sleep(for: .seconds(2.5))
            shot("study-" + state)
        }
        study(store, "")
    }

    /// A short chat that is at work, to look at the screen without a server.
    static func stage(_ store: Store) {
        on = true
        store.phase = .ready
        store.feed(page(0..<4, busy: true))
        store.title = "Lighthouses and maps"
        store.working = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_PASTE"] != nil {
            let long = (1...40).map { "Line \($0) of a long text that was pasted into the message box to have it looked over." }.joined(separator: "\n")
            store.feed(["type": "thread", "thread": ["id": "storm", "name": "Lighthouses and maps", "cwd": "C:\\x", "turns": [
                ["id": "p1", "items": [["type": "userMessage", "id": "pu1", "content": [["type": "text", "text": "Can you check this text?\n\n" + long]]], ["type": "agentMessage", "id": "pa1", "text": "It reads well."]] as [JSON]],
                ["id": "p2", "items": [["type": "userMessage", "id": "pu2", "content": [["type": "text", "text": long]]]] as [JSON]]] as [JSON]] as JSON, "busy": true, "earlier": NSNull()])
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_WORK"] != nil {
            let pasted = "Can you check this?\u{2062}" + (1...12).map { "Line \($0) of what was pasted." }.joined(separator: "\n") + "\u{2063}and tell me what is wrong"
            store.feed(["type": "thread", "thread": ["id": "storm", "name": "Tea shop page", "cwd": "C:\\x", "turns": [
                ["id": "w1", "items": [["type": "userMessage", "id": "wu1", "content": [["type": "text", "text": pasted]]], ["type": "agentMessage", "id": "wa1", "text": "I changed two files."]] as [JSON]],
                ["id": "w2", "items": [["type": "userMessage", "id": "wu2", "content": [["type": "text", "text": "Now add the prices"]]]] as [JSON]]] as [JSON]] as JSON, "busy": true, "earlier": NSNull()])
            store.feed(["type": "undoPoints", "threadId": "storm", "turns": ["w1": ["files": 2, "show": ["index.html"], "list": [["name": "index.html", "how": "new", "plus": 32, "minus": 0], ["name": "css/style.css", "how": "edited", "plus": 9, "minus": 4]]]]])
            store.feed(["type": "projects", "usual": "C:\\Users\\you\\Documents\\Onyx", "projects": [["id": "p", "name": "Tea shop", "folder": "C:\\x", "about": "", "chats": ["storm"], "there": true]]])
            store.feed(["type": "work", "threadId": "storm", "part": true, "turns": ["w2": ["plan": [["text": "Look at the page", "state": "done"], ["text": "Write the price table", "state": "now"], ["text": "Check it on a phone", "state": "open"]],
                "helpers": [["id": "h", "name": "Cicero", "role": "coder", "task": "Write prices.html", "state": "working", "doing": "Running a command", "steps": 2]]]]])
        }
        #endif
        #if DEBUG
        if let look = ProcessInfo.processInfo.environment["ONYX_BROWSE"] {
            store.feed(["type": "threads", "threads": [["id": "storm", "name": "Tea shop page", "updatedAt": 2], ["id": "other", "name": "Plan the garden", "updatedAt": 1]] as [JSON], "busy": ["other"], "waiting": ["other"], "unread": [String]()])
            #if os(iOS)
            if look.contains("page") { store.feed(["type": "browser", "threadId": "storm", "open": true, "url": "https://en.wikipedia.org/wiki/Tea", "title": "Tea - Wikipedia", "doing": "Reading the page", "control": "ai", "canBack": true, "signin": look.contains("google") ? "google" : "", "tabs": [["id": 1, "title": "Tea - Wikipedia", "url": "https://en.wikipedia.org/wiki/Tea", "on": true], ["id": 2, "title": "", "url": "https://example.com/", "on": false]] as [JSON]]) }
            store.browsing = true
            if look.contains("code") {
                store.desk.shown = .code
                store.feed(["type": "coding", "threadId": "storm", "id": 7, "title": "Editing Detector.h", "path": "C:\\x\\Detector.h", "what": "code", "done": false, "keep": 0, "first": true, "marks": "  -++ ", "lines": ["#pragma once", "class Detector {", "    int limit = 4;", "    int limit = 8;  // more devices", "    const char* name = \"probe\";", "};"]])
            }
            if look.contains("file") {
                store.desk.open("C:\\x\\Detector.h")
                store.feed(["type": "look", "threadId": "storm", "path": "C:\\x\\Detector.h", "name": "Detector.h", "folder": false, "kind": "text", "size": 40, "text": "#pragma once\n\nclass Detector {\n    int limit = 8;  // more devices\n};\n", "cut": false])
            }
            if look.contains("agents") {
                let now = Date.now.timeIntervalSince1970
                store.feed(["type": "work", "threadId": "storm", "part": true, "turns": ["w9": ["plan": [JSON](), "helpers": [
                    ["id": "a1", "name": "Cicero", "role": "reader", "brief": "Look up which Bluetooth identifiers body cameras send, and give the sources.", "state": "done", "doing": "", "steps": 3, "since": now - 190, "until": now - 65, "result": "Found four makers.", "report": "1. **Axon** sends its own maker number.\n2. **Others** share a chip maker's number.", "log": [["text": "Searching the web", "state": "done"], ["text": "Using web fetch", "state": "bad"], ["text": "Using web fetch", "state": "done"]]],
                    ["id": "a2", "name": "Ada", "role": "coder", "brief": "Write the test for Detector.h in C:\\x\\test and run it. Do not change Detector.h.", "state": "working", "doing": "Writing detector_test.cpp", "steps": 2, "since": now - 42, "log": [["text": "Reading Detector.h", "state": "done"], ["text": "Writing detector_test.cpp", "state": "now"]]]] as [JSON]] as JSON] as JSON])
                store.desk.shown = .agents
            }
            if look.contains("list") {
                store.desk.shown = .files
                store.feed(["type": "look", "threadId": "storm", "path": "C:\\x", "name": "Tea shop", "folder": true, "recent": ["C:\\x\\Detector.h"], "items": [["name": "src", "folder": true, "size": 0, "kind": "folder"], ["name": "menu.pdf", "folder": false, "size": 420_000, "kind": "pdf"], ["name": "shop.png", "folder": false, "size": 1_420_000, "kind": "image"]] as [JSON]])
            }
            if look.contains("window") { store.vault.receive(Data(#"{"type":"signinView","open":true,"key":"test"}"#.utf8)) }
            if look.contains("sign") { store.vault.receive(Data(#"{"type":"signins","window":false,"accounts":[{"id":"google","name":"Google","url":"","state":"in"},{"id":"microsoft","name":"Microsoft","url":"","state":"out"},{"id":"github","name":"GitHub","url":"","state":"again"},{"id":"x","name":"X","url":"","state":"out"}]}"#.utf8)) }
            if look.contains("vanish") {  // the AI's page goes away again and again, as when a sign-in takes over its browser
                Task { while true { for on in [true, false] { store.desk.shown = .page; store.feed(["type": "browser", "threadId": "storm", "open": on, "url": "https://en.wikipedia.org/wiki/Tea", "title": "Tea", "control": "ai"]); try? await Task.sleep(for: .seconds(1.5)) } } }
            }
            if look.contains("memory") {
                store.feed(["type": "memory", "on": true, "notes": [["id": "n", "text": "I run a small tea shop by the harbour, open from Tuesday to Saturday, and I like short answers with prices in dollars. My suppliers write in German.", "at": 1_798_000_000, "chat": "Tea shop page"]] as [JSON]])
                store.browsing = false
                store.panel = .memory
            }
            if look.contains("vault") { store.browsing = false; store.panel = .vault }
            if look.contains("own") { Task { try? await Task.sleep(for: .seconds(1)); store.phase = .ready; store.browsing = true; store.ownPages = true } }
            #endif
            if look.contains("ask") { store.feed(["type": "ask", "key": "k", "method": "item/commandExecution/requestApproval", "params": ["threadId": "other", "command": "npm install three", "cwd": "C:\\garden", "reason": "Needs the network"]]) }
        }
        #endif
        store.thinking = "The user wants to know how lighthouses worked before electricity, so I should start with open fires and then move on to oil lamps and lenses."
    }

    /// A long chat that is rolled up by hand (a test does that): how far does what is read jump while older messages come in above it?
    static func climb(_ store: Store, seconds: Double) async {
        on = true
        store.phase = .ready
        defer { on = false }
        store.feed(page(0..<90, busy: true))
        try? await Task.sleep(for: .seconds(2))
        NSLog("%@", "CLIMB " + (["ready", place()] as [Any]).map { "\($0)" }.joined(separator: " "))
        var worst = 0.0, grown = 0, slow = 0.0, before = spot(), clock = Date.now
        let end = Date.now + seconds
        while Date.now < end {
            #if os(macOS)
            wheel(Date.now.timeIntervalSince(end).truncatingRemainder(dividingBy: 2) < -0.6 ? 60 : 0)
            #endif
            try? await Task.sleep(for: .milliseconds(8))
            let now = spot(), more = now.tall - before.tall
            slow = max(slow, Date.now.timeIntervalSince(clock))
            if more > 100 {
                grown += 1
                let jump = (now.tall - now.top) - (before.tall - before.top)
                worst = max(worst, abs(jump))
                NSLog("%@", "CLIMB " + (["grew", Int(more), "moved", Int(jump), "top", Int(now.top), "ms", Int(Date.now.timeIntervalSince(clock) * 1000)] as [Any]).map { "\($0)" }.joined(separator: " "))
            }
            (before, clock) = (now, .now)
        }
        NSLog("%@", "CLIMB " + (["worst", Int(worst), "times grown", grown, "longest picture ms", Int(slow * 1000), "messages", store.items.count, place()] as [Any]).map { "\($0)" }.joined(separator: " "))
    }

    /// New things come in all the time: at the end of the chat, and while something further up is read. Tells every jump.
    /// ONYX_FEED names a file with turns, to do it with a chat like the real ones.
    static func news(_ store: Store, seconds: Double) async {
        on = true
        store.phase = .ready
        defer { on = false }
        var turns: [JSON] = (0..<90).map { t in ["id": "t\(t)", "items": [["type": "userMessage", "id": "u\(t)", "content": [["type": "text", "text": "question \(t)"]]], ["type": "agentMessage", "id": "a\(t)", "text": words(1 + t * 7 % 9, "answer")]] as [JSON]] }
        if let file = ProcessInfo.processInfo.environment["ONYX_FEED"], let data = FileManager.default.contents(atPath: file), let all = try? JSONSerialization.jsonObject(with: data) as? [JSON] { turns = all }
        var last = turns.removeLast()["items"] as? [JSON] ?? [], here = max(0, turns.count - 6), drips = 0
        func event(_ method: String, _ params: JSON) { store.feed(["type": "event", "method": method, "params": params.merging(["threadId": "storm"]) { a, _ in a }]) }
        store.feed(["type": "thread", "thread": ["id": "storm", "name": "storm", "cwd": "C:\\x", "turns": Array(turns[here...])] as JSON, "busy": true, "earlier": "more"])
        try? await Task.sleep(for: .seconds(2))
        for (phase, up) in [("at the end", 0), ("a little up", 14), ("far up", 200)] {
            for _ in 0..<up {
                #if os(macOS)
                wheel(60); try? await Task.sleep(for: .milliseconds(12))
                #endif
            }
            if up > 0 { try? await Task.sleep(for: .milliseconds(900)) }
            var before = spot(), first = store.items.first?.id, count = store.items.count, jumps = 0, worst = 0.0, changes = 0, tick = 0, asked = 0
            let end = Date.now + seconds / 3
            while Date.now < end {
                tick += 1
                if tick % 10 == 0 {
                    drips += 1
                    if last.isEmpty { event("item/completed", ["turnId": "z", "item": ["type": "commandExecution", "id": "n\(drips)", "command": "dir \(drips)", "status": "completed", "aggregatedOutput": "ok"] as JSON]) }
                    else { event("item/completed", ["turnId": "z", "item": last.removeFirst()]) }
                }
                if tick % 2 == 0 { event("item/agentMessage/delta", ["itemId": "w\(drips / 9)", "delta": "some more words "]) }
                if tick % 40 == 0 { Thread.sleep(forTimeInterval: 0.18) }  // a slow moment
                if store.timeline.reserve.isEmpty, store.timeline.cursor != nil {  // the PC answers a request for older ones
                    asked += 1
                    if asked > 20, here > 0 {
                        let from = max(0, here - 3)
                        store.feed(["type": "earlier", "threadId": "storm", "turns": Array(turns[from..<here]), "earlier": from > 0 ? "more" : NSNull()])
                        (here, asked) = (from, 0)
                    }
                }
                try? await Task.sleep(for: .milliseconds(12))
                let now = spot(), top = store.items.first?.id, moved = now.top - before.top, grown = now.tall - before.tall
                if top != first { changes += 1 }
                let wrong = up == 0 ? moved < -30 && grown > -30 || now.tall - now.top > 1500 : top == first ? abs(moved) > 2 : abs(grown - moved) > 200
                if wrong {
                    jumps += 1; worst = max(worst, abs(moved))
                    if jumps < 16 { NSLog("%@", "NEWS jump \(Int(moved)) tall \(Int(grown)) items \(count)>\(store.items.count) first same \(top == first) growing \(store.growingUp) offset \(Int(now.top)) left \(Int(now.tall - now.top))") }
                }
                (before, first, count) = (now, top, store.items.count)
            }
            NSLog("%@", "NEWS \(phase): jumps \(jumps) worst \(Int(worst)) top changed \(changes) times, messages \(store.items.count) \(place())")
        }
    }

    static func run(_ store: Store, seconds: Double, seed: Int, shot: (String) -> Void) async {
        on = true
        store.phase = .ready  // past the sign-in: nothing here needs the PC
        defer { on = false }
        state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1
        var turn = 60, item = 0, log: [Int] = [], steps = 0, empty = 0
        store.feed(page(20..<turn, busy: false))
        try? await Task.sleep(for: .seconds(1))
        shot("start-\(seed)")
        print("STORM begins: seed", seed, "messages", store.items.count, place())
        let end = Date.now + seconds
        func event(_ method: String, _ params: JSON) { store.feed(["type": "event", "method": method, "params": params.merging(["threadId": "storm"]) { a, _ in a }]) }
        while Date.now < end {
            steps += 1
            let what = dice(15)
            log.append(what)
            switch what {
            case 0:
                turn += 1
                event("turn/started", [:])
                event("item/completed", ["turnId": "t\(turn)", "item": ["type": "userMessage", "id": "u\(turn)", "content": [["type": "text", "text": "go on"]]] as JSON])
            case 1, 2:
                item += 1
                event("item/agentMessage/delta", ["itemId": "s\(item)", "delta": words(dice(60), "part")])
                try? await Task.sleep(for: .milliseconds(dice(200)))
                event("item/completed", ["turnId": "t\(turn)", "item": ["type": "agentMessage", "id": "s\(item)", "text": words(dice(60), "whole")] as JSON])
            case 3, 4:
                item += 1
                let id = "s\(item)"
                func tool(_ status: String, _ out: String) -> JSON { ["turnId": "t\(turn)", "item": ["type": "commandExecution", "id": id, "command": "dir", "status": status, "aggregatedOutput": out] as JSON] }
                event("item/started", tool("inProgress", ""))
                event("item/commandExecution/outputDelta", ["itemId": id, "delta": words(dice(90), "out")])
                try? await Task.sleep(for: .milliseconds(dice(200)))
                event("item/completed", tool("completed", words(3, "out")))
            case 5: event("turn/completed", ["turn": ["status": "completed"]])
            case 6, 7, 8: await pull([60, 700, 4000, -500, -9000][dice(5)])
            case 9: store.feed(page([20, 40, turn - 1][dice(3)]..<(turn + 1), busy: dice(2) == 0))  // the connection came back
            case 10: store.feed(page(0..<20, busy: false, type: "earlier"))
            case 11:  // back to an earlier message, which is then sent again
                store.feed(["type": "reverted", "threadId": "storm", "turnId": "t\(turn - min(dice(8), turn - 45))"])
            case 12: resize()
            case 13: study(store, ["planning", "ready", "running", "", ""][dice(5)])
            default: store.sentCount += 1
            }
            try? await Task.sleep(for: .milliseconds(150 + dice(250)))
            var bright = look()
            if bright < 60 {  // still so a moment later?
                try? await Task.sleep(for: .milliseconds(700))
                bright = look()
                if bright < 60 {
                    empty += 1
                    print("STORM empty: seed", seed, "step", steps, "after", log.suffix(6), "messages", store.items.count, place())
                    if empty <= 4 { shot("storm-\(seed)-\(steps)") }
                    store.feed(page(20..<(turn + 1), busy: false))
                    store.sentCount += 1
                    try? await Task.sleep(for: .milliseconds(600))
                }
            }
        }
        print("STORM done: seed", seed, "steps", steps, "empty", empty)
    }

    #if os(macOS)
    private static var window: NSWindow? { NSApp.windows.first(where: MainWindow.isMain) }
    private static func list(_ view: NSView) -> NSScrollView? { (view as? NSScrollView).flatMap { $0.frame.width > 400 ? $0 : nil } ?? view.subviews.lazy.compactMap(list).first }
    private static var scroll: NSScrollView? { window?.contentView.flatMap(list) }

    private static func place() -> String {
        guard let s = scroll else { return "no list" }
        return "offset \(Int(s.contentView.bounds.minY)) of \(Int(s.documentView?.frame.height ?? 0)) room \(Int(s.contentView.bounds.height))"
    }
    private static func spot() -> (top: Double, tall: Double) {
        guard let s = scroll else { return (0, 0) }
        return (Double(s.contentView.bounds.minY), Double(s.documentView?.frame.height ?? 0))
    }
    private static func wheel(_ by: Int32) {
        guard let s = scroll, let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) else { return }
        Hand.last = .now
        s.scrollWheel(with: event)
    }
    /// Two fingers on a trackpad and the roll after them, as macOS tells it.
    static func swipes(_ store: Store) async {
        on = true
        store.phase = .ready
        defer { on = false }
        store.feed(page(0..<90, busy: true))
        try? await Task.sleep(for: .seconds(2))
        func send(_ by: Double, phase: Int64, roll: Int64) {
            guard let s = scroll, let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(by), wheel2: 0, wheel3: 0) else { return }
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: roll)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: by)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: by / 10)
            guard let real = NSEvent(cgEvent: event) else { return }
            Hand.last = .now
            s.scrollWheel(with: real)
        }
        var worst = 0.0, grown = 0
        for swipe in 0..<10 {
            var before = spot(), asked = 0.0
            func check(_ what: String) {
                let now = spot(), more = now.tall - before.tall, moved = (now.tall - now.top) - (before.tall - before.top) - asked
                if more > 100 || abs(moved) > 40 {
                    grown += 1; worst = max(worst, abs(moved))
                    NSLog("%@", "SWIPE \(swipe) \(what) grew \(Int(more)) unasked move \(Int(moved)) top \(Int(now.top))")
                }
                (before, asked) = (now, 0)
            }
            func go(_ by: Double, _ phase: Int64, _ roll: Int64, _ what: String) async { send(by, phase: phase, roll: roll); asked += by; try? await Task.sleep(for: .milliseconds(9)); check(what) }
            await go(0, 1, 0, "begin")
            for _ in 0..<14 { await go(55, 2, 0, "drag") }
            await go(0, 4, 0, "lift")
            await go(60, 0, 1, "roll")
            for n in 0..<45 { await go(60 * pow(0.95, Double(n)), 0, 2, "roll") }
            await go(0, 0, 3, "end")
            for _ in 0..<30 { try? await Task.sleep(for: .milliseconds(12)); check("rest") }
        }
        NSLog("%@", "SWIPE worst \(Int(worst)) in \(grown), messages \(store.items.count) \(place())")
    }
    private static func pull(_ by: Double) async {
        for _ in 0..<4 {
            guard let s = scroll else { return }
            Hand.last = .now
            let clip = s.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, min(clip.bounds.minY - by, (s.documentView?.frame.height ?? 0) - clip.bounds.height))))
            s.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
    private static func resize() {
        guard let window else { return }
        let f = window.frame
        window.setFrame(NSRect(x: f.minX, y: f.minY, width: Double(700 + dice(600)), height: Double(480 + dice(380))), display: true)
    }
    /// How many bright dots the message area has.
    private static func look() -> Int {
        guard let s = scroll, let rep = s.bitmapImageRepForCachingDisplay(in: s.bounds) else { return 0 }
        s.cacheDisplay(in: s.bounds, to: rep)
        guard let image = rep.cgImage else { return 0 }
        return bright(image, 0.06, 0.94, 0.05, 0.9)
    }
    #else
    private static var window: UIWindow? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first }
    private static func list(_ view: UIView) -> UIScrollView? { (view as? UIScrollView).flatMap { $0.frame.width > 300 && $0.frame.height > 300 ? $0 : nil } ?? view.subviews.lazy.compactMap(list).first }

    private static func place() -> String {
        guard let s = window.flatMap(list) else { return "no list" }
        return "offset \(Int(s.contentOffset.y)) of \(Int(s.contentSize.height)) room \(Int(s.bounds.height))"
    }
    private static func spot() -> (top: Double, tall: Double) { window.flatMap(list).map { ($0.contentOffset.y, $0.contentSize.height) } ?? (0, 0) }
    private static func pull(_ by: Double) async {
        for _ in 0..<4 {
            guard let s = window.flatMap(list) else { return }
            Hand.last = .now
            s.contentOffset.y = max(0, min(s.contentOffset.y - by, s.contentSize.height - s.bounds.height))
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
    private static func resize() {}
    private static func look() -> Int {
        guard let window, list(window) != nil else { return 0 }  // without a chat there is nothing to see
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
        return image.cgImage.map { bright($0, 0.03, 0.97, 0.16, 0.84) } ?? 0
    }
    #endif

    private static func bright(_ image: CGImage, _ left: Double, _ right: Double, _ top: Double, _ bottom: Double) -> Int {
        let w = 400, h = max(1, image.height * 400 / max(1, image.width))
        var dots = [UInt8](repeating: 0, count: w * h)
        guard let page = CGContext(data: &dots, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        page.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var count = 0
        for y in Int(Double(h) * top)..<Int(Double(h) * bottom) { for x in Int(Double(w) * left)..<Int(Double(w) * right) where dots[y * w + x] > 75 { count += 1 } }
        return count
    }
}
#endif
