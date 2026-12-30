// The tests of reflex.rs, for Reflex.swift. On the Mac: swiftc -O Onyx/Reflex.swift tests/reflex_tests.swift -o /tmp/reflex && /tmp/reflex
import Foundation

nonisolated(unsafe) var failed = 0, checks = 0
func equal<T: Equatable>(_ a: T, _ b: T, _ what: String = "", line: Int = #line) {
    checks += 1
    if a != b { failed += 1; print("FAIL line \(line) \(what)\n  is     \(a)\n  should \(b)") }
}
func holds(_ ok: Bool, _ what: String, line: Int = #line) { checks += 1; if !ok { failed += 1; print("FAIL line \(line) \(what)") } }

let names = ["Google Chrome", "Chrome Remote Desktop", "Firefox", "Notepad", "Word", "WordPad", "Discord", "Visual Studio Code", "Spotify", "Calculator", "Play Store", "Settings", "File Explorer"]
let titles = ["Report - Word", "Inbox - Mail", "Budget 2026 - Excel", "Budget 2025 - Excel"]
let buttons = [("Send", false), ("Bookmarks", true), ("Save draft", false), ("Delete", false), ("General", true)]
let scene = Sight(apps: names, windows: titles, controls: buttons)

/// Says the words one by one, as a speech engine does, then ends.
func say(_ text: String) -> (early: [ReflexEvent], end: [ReflexEvent]) {
    var m = Matcher(), early: [ReflexEvent] = []
    let words = text.split(separator: " ")
    for n in 1...words.count { early += m.feed(words[..<n].joined(separator: " "), .partial, scene) }
    return (early, m.feed(text, .final, scene))
}
/// Each entry replaces the text so far, as when the engine corrects itself.
func revise(_ parts: String...) -> [ReflexEvent] { var m = Matcher(); return parts.flatMap { m.feed($0, .partial, scene) } }
func open(_ name: String) -> Command { .open(name, 0) }
let down = Command.scroll(down: true, amount: 2)

@main enum Tests {
    static func main() {
        // clear commands run before the sentence ends
        equal(revise("open", "open fire", "open firefox"), [.run(open("Firefox"))])
        equal(revise("please scroll", "please scroll down"), [.run(down)])
        equal(revise("can you open a new tab"), [.run(.newTab)])
        var s = say("Open Firefox and scroll down and then pause the music")
        equal(s.early, [.run(open("Firefox")), .run(down), .run(.media("pause"))])
        equal(s.end, [])

        // an app that could become another waits
        var m = Matcher()
        equal(m.feed("open word", .partial, scene), [])
        equal(m.feed("open word", .pause, scene), [.run(open("Word"))])
        equal(m.feed("open word", .final, scene), [])
        equal(revise("open chrome", "open chrome remote", "open chrome remote desktop"), [.run(open("Chrome Remote Desktop"))])
        equal(revise("open chrome and"), [.run(open("Google Chrome"))])
        equal(revise("open play store"), [.run(open("Play Store"))])

        // nothing happens twice
        equal(revise("scroll down", "scroll down", "Scroll down.", "scroll down a", "scroll down a bit"), [.run(down)])
        equal(revise("open firefox", "open fire", "open firefox", "Open Firefox, and"), [.run(open("Firefox"))])
        equal(revise("scroll down", "scroll down again"), [.run(down), .run(down)])
        equal(revise("scroll down", "scroll down scroll down"), [.run(down), .run(down)])

        // corrections change course
        equal(revise("open firefox", "open firefox no", "open firefox no discord"), [.run(open("Firefox")), .change(undo: open("Firefox"), with: open("Discord"))])
        equal(revise("open firefox", "open firefox no wait open spotify"), [.run(open("Firefox")), .change(undo: open("Firefox"), with: open("Spotify"))])
        equal(revise("open discord", "open firefox"), [.run(open("Discord")), .change(undo: open("Discord"), with: open("Firefox"))])
        equal(revise("open firefox", "open firefox never mind"), [.run(open("Firefox")), .undo(open("Firefox"))])
        equal(revise("open firefox no discord"), [.run(open("Discord"))])
        m = Matcher()
        equal(m.feed("switch to budget", .partial, scene), [])
        equal(m.feed("switch to budget", .pause, scene), [.run(.switchTo("budget", 0))])
        equal(m.feed("switch to budget no the other one", .partial, scene), [.change(undo: .switchTo("budget", 0), with: .switchTo("budget", 1))])

        // words that keep changing do not flicker
        holds(revise("open discord", "open firefox", "open discord", "open firefox", "open discord", "open firefox").count <= 3, "flicker")

        // these must not act early, and must not be dropped
        for text in ["don't open firefox", "do not scroll down", "how do I open firefox", "what happens if I scroll down", "tell me about spotify", "I opened firefox yesterday",
                     "never open discord", "write an email to Bob", "send it", "delete this", "click send", "click delete", "close this window", "close this tab", "type hello world",
                     "search the web for cats", "run the build", "play some jazz on spotify", "order a pizza", "press enter", "open the attachment from Anna", "if you open firefox then",
                     "shut down the computer", "post this on reddit", "buy the first one", "mute Anna in the call", "go back to work on the report", "turn it up on the grill",
                     "click save draft", "pay the invoice", "why did you open firefox", "remind me to open firefox"] {
            s = say(text)
            equal(s.early, [], text)
            holds(!s.end.isEmpty, text + " was dropped")
        }

        // dangerous things ask at the end
        equal(say("click send").end, [.confirm(.click("Send", 0))])
        equal(say("send it").end, [.confirm(.click("Send", 0))])
        equal(say("delete this").end, [.confirm(.click("Delete", 0))])
        equal(say("press enter").end, [.confirm(.key("enter"))])
        if case .model(_, _, true)? = say("buy the first one").end.first {} else { holds(false, "buy is careful") }
        equal(say("click save draft").end, [.run(.click("Save draft", 0))])
        equal(say("click bookmarks").early, [.run(.click("Bookmarks", 0))])

        // the rest goes to the model with what was done
        s = say("open firefox and find the cheapest flight to Oslo")
        equal(s.early, [.run(open("Firefox"))])
        equal(s.end, [.model(text: "open firefox and find the cheapest flight to Oslo", did: [open("Firefox")], careful: false)])
        equal(say("find my report and scroll down").early, [])
        if case .model(_, _, true)? = say("open discord and delete the server").end.first {} else { holds(false, "delete is careful") }

        // free text is kept as spoken
        equal(say("search for cats and dogs in Tokyo").end, [.run(.search("cats and dogs in Tokyo"))])
        equal(say("type Hello Bob, open the door").end, [.run(.type("Hello Bob, open the door"))])
        equal(say("search for cats and then scroll down").end, [.run(.search("cats")), .run(down)])
        equal(say("go to example.com").end, [.run(.browse("https://example.com"))])
        equal(say("open youtube").end, [.run(.browse("https://youtube.com"))])

        // stop works at once
        equal(revise("stop"), [.stop])
        equal(revise("open firefox", "open firefox stop"), [.run(open("Firefox")), .stop])
        equal(revise("stop", "stop", "stop it"), [.stop])
        equal(revise("stop open discord"), [.stop, .run(open("Discord"))])
        equal(revise("stop", "stop the", "stop the music"), [.stop, .run(.media("pause"))])
        equal(revise("don't stop"), [])
        equal(revise("type at the bus stop"), [])

        // numbers wait for the rest
        m = Matcher()
        equal(m.feed("set the volume to 5", .partial, scene), [])
        equal(m.feed("set the volume to 50", .partial, scene), [])
        equal(m.feed("set the volume to 50 percent", .partial, scene), [.run(.volumeTo(50))])
        equal(say("set volume to twenty five").end, [.run(.volumeTo(25))])

        // any text is survived
        let bits = ["stop", "no", "open", "the", "and", "then", "firefox", "scroll", "down", "again", "never", "mind", "click", "set", "volume", "to", "é", "...", "other", "one", "type", "minimize", "turn"]
        var seed: UInt64 = 7
        m = Matcher()
        for _ in 0..<20000 {
            var words: [String] = []
            for _ in 0..<((seed >> 20) % 9) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                words.append(bits[Int(seed >> 33) % bits.count])
            }
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            _ = m.feed(words.joined(separator: " "), [.partial, .pause, .final][Int(seed >> 40) % 3], scene)
        }

        // again, and a little more
        func scroll(_ amount: Int) -> ReflexEvent { .run(.scroll(down: true, amount: amount)) }
        equal(revise("scroll down a little more"), [scroll(1)])
        m = Matcher()
        equal(m.feed("again", .final, scene).count, 1)
        equal(m.feed("scroll down", .final, scene), [scroll(2)])
        equal(m.feed("a little more", .partial, scene), [])
        equal(m.feed("a little more", .pause, scene), [scroll(1)])
        equal(m.feed("a little more", .final, scene), [])
        equal(m.feed("keep going", .final, scene), [scroll(2)])
        if case .model = m.feed("more about cats", .final, scene).first {} else { holds(false, "more about cats") }
        equal(m.feed("zoom in", .final, scene), [.run(.zoom(1))])
        equal(m.feed("again", .final, scene), [.run(.zoom(1))])
        _ = m.feed("press enter", .final, scene)
        if case .model = m.feed("again", .final, scene).first {} else { holds(false, "Enter is never repeated by itself") }

        // keys and pointing
        for (text, k) in [("press control t", "main+t"), ("press Ctrl+T", "main+t"), ("press command shift t", "main+shift+t"), ("hit page down", "pagedown"), ("press the left arrow key", "left"), ("copy that", "main+c"), ("select all", "main+a"), ("undo", "main+z"), ("save the file", "main+s")] {
            s = say(text)
            equal(s.early, [], text); equal(s.end, [.run(.keys(k))], text)
        }
        equal(say("press control w").end, [.confirm(.keys("main+w"))])
        equal(say("press control enter").end, [.confirm(.keys("main+enter"))])
        equal(say("select all and then copy it").end, [.run(.keys("main+a")), .run(.keys("main+c"))])
        equal(say("where is the send button").end, [.run(.point("Send", 0))])
        for text in ["where is my report", "copy the file to the desktop", "save me a seat", "undo the damage in chapter two", "zoom call with Anna"] {
            s = say(text)
            if s.early.isEmpty, s.end.count == 1, case .model = s.end[0] {} else { holds(false, "\(text): \(s)") }
        }

        // it is fast, with as much on screen as a busy computer has
        let busy = Sight(apps: names + (0..<300).map { "Some Program Number \($0)" }, windows: titles + (0..<30).map { "Document \($0) - Editor" },
                         controls: buttons + (0..<400).map { ("Element with a name \($0)", false) })
        var times: [Double] = []
        for text in ["open firefox and scroll down and then pause the music", "click bookmarks no the general tab", "switch to budget no the other one and find the cheapest flight"] {
            let words = text.split(separator: " ")
            for _ in 0..<50 {
                m = Matcher()
                for n in 1...words.count {
                    let part = words[..<n].joined(separator: " "), t = DispatchTime.now().uptimeNanoseconds
                    _ = m.feed(part, .partial, busy)
                    times.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                }
            }
        }
        times.sort()
        print(String(format: "matcher: median %.3f ms, 99%% %.3f ms, most %.3f ms", times[times.count / 2], times[times.count * 99 / 100], times.last!))
        holds(times[times.count * 99 / 100] < 20, "fast enough")
        print("\(checks) checks, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
