// Onyx Reflex on this Mac: hears the words so far, does what the matcher decided, and can take it back.
import AppKit
import ApplicationServices
import AudioToolbox
import Carbon.HIToolbox
import CoreAudio

/// Runs on its own queue, so that neither the window nor a slow app holds it up.
final class ReflexActs: @unchecked Sendable {
    struct Note: Sendable { let session: String, remote: Bool, state: String, words: String, ms: Double, careful: Bool, did: [String] }
    private enum Way { case app(pid_t), started(pid_t), volume(Float), placed(AXUIElement, CGRect, Bool) }

    private let queue = DispatchQueue(label: "onyx.reflex", qos: .userInteractive), eyes = DispatchQueue(label: "onyx.look", qos: .userInitiated), lock = NSLock()
    private let hands: Hands, tell: @Sendable (Note) -> Void
    private var matcher = Matcher(), session = "", words = "", remote = false, ended: [String] = [], turn = 0
    private var asking: (session: String, remote: Bool, command: Command, since: Date)?
    private var ways: [(Command, Way)] = []
    private var told: [(Command, String)] = []      // what was done in this session, in words, for the language model
    // shared between the queues, under the lock
    private var scene = Sight(), parts: [(element: AXUIElement, name: String, pid: pid_t)] = [], installed: [String: URL] = [:]
    private let halt = Flags()

    init(_ hands: Hands, tell: @escaping @Sendable (Note) -> Void) { self.hands = hands; self.tell = tell }

    var listening: Bool { lock.withLock { halt.active } }

    // MARK: what is heard

    func hear(_ id: String, _ text: String, last: Bool, remote: Bool) {
        let at = DispatchTime.now()
        queue.async { [self] in
            guard !ended.contains(id), last || id != session || text != words else { return }
            if id != session {
                matcher.fresh(); asking = nil; told = []
                session = id; self.remote = remote
                lock.withLock { halt.active = true; halt.stopped = false }
                look()
            }
            words = text
            turn += 1
            feed(last ? .final : .partial, at)
            guard !last else { return }
            let mine = turn
            queue.asyncAfter(deadline: .now() + 0.5) { [self] in if turn == mine, session == id { feed(.pause, .now()) } }
        }
    }

    func confirm(_ id: String, _ ok: Bool) {
        queue.async { [self] in
            guard let ask = asking, ask.session == id else { return }
            asking = nil
            guard ask.since.timeIntervalSinceNow > -60 else { return }
            lock.withLock { halt.stopped = false }
            report(id, ask.remote, .now(), Result { try ok ? act(ask.command) : "Left it" })
        }
    }

    /// Stop, Esc twice, a hand on the mouse, or the end of the connection. Also ends typing that has begun.
    func stop(_ why: String) {
        lock.withLock { halt.stopped = true; halt.active = false }
        queue.async { [self] in
            asking = nil
            guard !session.isEmpty else { return }
            note(session, remote, "stopped", why)
            ended.append(session)
            session = ""; words = ""; matcher = Matcher(); asking = nil; turn += 1
        }
    }

    private func feed(_ phase: Phase, _ at: DispatchTime) {
        if phase == .final { for _ in 0..<150 where lock.withLock({ scene.apps.isEmpty }) { Thread.sleep(forTimeInterval: 0.02) } }  // only right after the start
        let events = matcher.feed(words, phase, lock.withLock { scene })
        for event in events {
            guard !lock.withLock({ halt.stopped }) else { break }
            switch event {
            case .run(let command): report(session, remote, at, Result { try keep(command) })
            case .undo(let command): report(session, remote, at, Result { try undo(command) })
            case let .change(old, new):
                _ = try? undo(old)
                report(session, remote, at, Result { try keep(new) })
            case .confirm(let command):
                asking = (session, remote, command, .now)
                let words = switch command {
                case .click(let name, _): "Click \"\(name)\"?"
                case .key(let key): "Press \(key)?"
                case .keys(let all): "Press \(all.replacingOccurrences(of: "main", with: "command"))?"
                default: "Do it?"
                }
                note(session, remote, "ask", words)
            case let .model(text, did, careful): tell(Note(session: session, remote: remote, state: "model", words: text, ms: 0, careful: careful, did: did.map { command in told.last { $0.0 == command }?.1 ?? "\(command)" }))
            case .stop: note(session, remote, "stopped", "Stopped that")
            }
        }
        if phase == .final {
            note(session, remote, "end", "")
            ended = (ended + [session]).suffix(50)
            session = ""; words = ""; turn += 1
            lock.withLock { halt.active = false }
        } else if !events.isEmpty { eyes.asyncAfter(deadline: .now() + 0.35) { [self] in read() } }  // the screen looks different now
    }

    private func note(_ id: String, _ remote: Bool, _ state: String, _ words: String, _ ms: Double = 0) {
        tell(Note(session: id, remote: remote, state: state, words: words, ms: ms, careful: false, did: []))
    }
    private func report(_ id: String, _ remote: Bool, _ at: DispatchTime, _ result: Result<String, Error>) {
        let ms = (Double(DispatchTime.now().uptimeNanoseconds - at.uptimeNanoseconds) / 1e5).rounded() / 10
        switch result {
        case .success(let words): note(id, remote, "done", words, ms)
        case .failure(let error): note(id, remote, "failed", error.localizedDescription, ms)
        }
    }

    // MARK: what is on the screen

    private func look() { eyes.async { [self] in read() } }

    private func read() {
        if lock.withLock({ installed.isEmpty }) {
            var found: [String: URL] = [:]
            let places = ["/System/Applications", "/System/Applications/Utilities", "/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
            for place in places {
                for url in (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: place), includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "app" {
                    found[url.deletingPathExtension().lastPathComponent] = url
                }
            }
            found["Finder"] = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
            found["Safari"] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
            lock.withLock { installed = found }
        }
        var apps = Set(lock.withLock { installed }.keys), titles: [String] = [], controls: [(String, Bool)] = [], found: [(AXUIElement, String, pid_t)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular { if let name = app.localizedName { apps.insert(name) } }
        let known = Sight(apps: apps.sorted(), windows: [], controls: [])
        lock.withLock { if scene.apps.count != known.apps.count { scene.apps = known.apps } }  // names of apps are enough to begin with
        if AXIsProcessTrusted() {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular { titles += hands.windows(app).map { hands.text($0, kAXTitleAttribute) }.filter { !$0.isEmpty } }
            if let app = try? hands.app(nil), (try? hands.check(app)) != nil, let window = hands.front(app) {
                for part in hands.scan(window, until: .now + 2) where !part.name.isEmpty {
                    let safe = ["Tab", "RadioButton", "Row", "Cell"].contains(part.role) || part.subrole == "AXTabButton"
                    guard safe || ["Button", "MenuButton", "PopUpButton", "CheckBox", "Link", "MenuBarItem"].contains(part.role) else { continue }
                    controls.append((part.name, safe))
                    found.append((part.element, Words.normal(part.name), app.processIdentifier))
                }
            }
        }
        var now = Sight(apps: [], windows: titles, controls: controls)
        now.apps = known.apps
        lock.withLock { scene = now; parts = found.map { (element: $0.0, name: $0.1, pid: $0.2) } }
    }

    // MARK: doing it

    private func keep(_ command: Command) throws -> String {
        let words = try act(command)
        told.append((command, words))
        return words
    }

    private func remember(_ command: Command, _ way: Way) { ways = (ways + [(command, way)]).suffix(20) }

    private func keys(_ key: Int, _ flags: CGEventFlags, _ words: String) throws -> String {
        try front()
        try hands.ready()
        hands.press(CGKeyCode(key), flags)
        return words
    }

    /// The app that is meant: the one in front, or the one behind Onyx, which is then brought to the front.
    @discardableResult private func front() throws -> NSRunningApplication {
        try hands.trusted()
        let app = try hands.app(nil)
        try hands.check(app)
        if !app.isActive {
            app.activate()
            for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier { Thread.sleep(forTimeInterval: 0.02) }
        }
        return app
    }

    private func start(_ url: URL, _ app: Bool) throws -> pid_t? {
        let wait = DispatchSemaphore(value: 0), box = Box<Result<pid_t?, Error>>()
        let done: @Sendable (NSRunningApplication?, Error?) -> Void = { app, error in
            if let error { box.value = .failure(error) } else { box.value = .success(app?.processIdentifier) }
            wait.signal()
        }
        let how = NSWorkspace.OpenConfiguration()
        if app { NSWorkspace.shared.openApplication(at: url, configuration: how, completionHandler: done) } else { NSWorkspace.shared.open(url, configuration: how, completionHandler: done) }
        guard wait.wait(timeout: .now() + 8) == .success, let result = box.value else { return nil }
        return try result.get()
    }

    private func act(_ command: Command) throws -> String {
        switch command {
        case let .open(name, nth), let .switchTo(name, nth):
            let before = NSWorkspace.shared.frontmostApplication
            let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            var windows: [(NSRunningApplication, AXUIElement)] = []
            let app = running.first { $0.localizedName.map(Words.normal) == Words.normal(name) }
            if let app { windows = hands.windows(app).map { (app, $0) } }
            else if case .switchTo = command, AXIsProcessTrusted() {
                windows = running.flatMap { app in hands.windows(app).map { (app, $0) } }.filter { Words.has(Words.normal(hands.text($0.1, kAXTitleAttribute)), Words.normal(name)) }
            }
            if let app, nth == 0 || windows.count < 2 {
                if let before { remember(command, .app(before.processIdentifier)) }
                app.unhide()
                if hands.windows(app).isEmpty, let url = app.bundleURL { _ = try start(url, true) } else { app.activate() }  // like a click in the Dock
                return "Switched to \(app.localizedName ?? name)"
            }
            if !windows.isEmpty {
                let (app, window) = windows[nth % windows.count]
                try hands.check(app)
                if let before { remember(command, .app(before.processIdentifier)) }
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                app.activate()
                return "Switched to \(hands.text(window, kAXTitleAttribute))"
            }
            guard let url = lock.withLock({ installed[name] }) else { throw Refusal("\(name) is not open") }
            if let pid = try start(url, true) { remember(command, .started(pid)) }
            return "Opened \(name)"
        case .folder(let name):
            _ = try start(URL.homeDirectory.appending(path: name == "videos" ? "Movies" : name.capitalized), false)
            return "Opened \(name)"
        case .browse(let address):
            guard let url = URL(string: address) else { throw Refusal("That is not an address") }
            _ = try start(url, false)
            return "Opened \(address.dropFirst(8))"
        case .search(let words):
            var url = URLComponents(string: "https://www.google.com/search")!
            url.queryItems = [URLQueryItem(name: "q", value: words)]
            _ = try start(url.url!, false)
            return "Searched for \(words)"
        case .scroll(let down, 9): return try keys(down ? kVK_DownArrow : kVK_UpArrow, .maskCommand, down ? "Scrolled to the end" : "Scrolled to the top")
        case let .scroll(down, amount):
            let app = try front()
            guard let window = hands.front(app), let frame = hands.frame(window) else { throw Refusal("There is no window for that") }
            try hands.wheel([0, 3, 6, 14][amount % 4] * (down ? 1 : -1), CGPoint(x: frame.midX, y: frame.midY))
            return "Scrolled \(down ? "down" : "up")"
        case .back: return try keys(kVK_ANSI_LeftBracket, .maskCommand, "Went back")
        case .forward: return try keys(kVK_ANSI_RightBracket, .maskCommand, "Went forward")
        case .reload: return try keys(kVK_ANSI_R, .maskCommand, "Reloaded")
        case .newTab: return try keys(kVK_ANSI_T, .maskCommand, "Opened a new tab")
        case .nextTab: return try keys(kVK_Tab, .maskControl, "Next tab")
        case .previousTab: return try keys(kVK_Tab, [.maskControl, .maskShift], "Previous tab")
        case .closeTab: return try keys(kVK_ANSI_W, .maskCommand, "Closed the tab")
        case .closeWindow:
            let app = try front()
            guard let window = hands.front(app), let button = hands.value(window, kAXCloseButtonAttribute) else { throw Refusal("There is no window for that") }
            // like the red button: the app itself asks about unsaved work
            guard AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success else { throw Refusal("The window does not close") }
            return "Closed the window"
        case .media(let what):
            // macOS has only one key for play and pause, so look first whether something is playing
            let playing = Speaker.playing
            if what == "play", playing { return "Already playing" }
            if what == "pause", !playing { return "Nothing is playing" }
            try hands.trusted()
            hands.mediaKey(what == "next" ? 17 : what == "previous" ? 18 : 16)
            return ["play": "Playing", "pause": "Paused", "next": "Next song"][what] ?? "Previous song"
        case .volume, .volumeTo:
            let now = try Speaker.volume()
            remember(command, .volume(now))
            var to = now
            if case .volumeTo(let percent) = command { to = Float(percent) / 100 }
            if case .volume(let steps) = command { to = min(1, max(0, now + Float(steps) * 0.02)) }
            try Speaker.set(to)
            return "Volume \(Int((to * 100).rounded()))%"
        case .mute(let on):
            try Speaker.mute(on)
            return on ? "Muted" : "Sound on"
        case .window("desktop"):
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
            task.arguments = ["1"]
            try task.run()
            return "Showed the desktop"
        case .window(let what):
            let app = try front()
            guard let window = hands.front(app), let old = hands.frame(window) else { throw Refusal("There is no window for that") }
            remember(command, .placed(window, old, what == "minimize"))
            if what == "minimize" {
                guard AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else { throw Refusal("The window cannot be minimized") }
                return "Minimized"
            }
            if what == "restore" {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                if let place = ways.dropLast().last(where: { if case .placed(let w, _, _) = $0.1 { CFEqual(w, window) } else { false } }), case .placed(_, let frame, _) = place.1 { hands.place(window, frame) }
                return "Restored"
            }
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: old.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - old.midY)) }) ?? NSScreen.main else { throw Refusal("There is no screen") }
            var room = screen.visibleFrame
            room.origin.y = (NSScreen.screens.first?.frame.maxY ?? 0) - room.maxY   // windows are measured from the top
            if what != "maximize" { room.size.width /= 2; if what == "right" { room.origin.x += room.width } }
            hands.place(window, room)
            return ["maximize": "Maximized", "left": "Moved left"][what] ?? "Moved right"
        case let .click(name, nth):
            try hands.trusted()
            let want = Words.normal(name), hits = lock.withLock { parts.filter { $0.name == want } }
            guard !hits.isEmpty else { throw Refusal("\(name) is no longer there") }
            let hit = hits[nth % hits.count]
            try hands.check(NSRunningApplication(processIdentifier: hit.pid))
            guard AXUIElementPerformAction(hit.element, kAXPressAction as CFString) == .success else { throw Refusal("\(name) does not react") }
            return "Clicked \(name)"
        case .type(let text):
            try front()
            try hands.write(text) { [self] in lock.withLock { halt.stopped } }
            return "Typed it"
        case .key(let key): return try keys(["enter": kVK_Return, "tab": kVK_Tab][key] ?? kVK_Escape, [], "Pressed \(key)")
        case .zoom(let way): return try keys(way > 0 ? kVK_ANSI_Equal : way < 0 ? kVK_ANSI_Minus : kVK_ANSI_0, .maskCommand, way > 0 ? "Zoomed in" : way < 0 ? "Zoomed out" : "Usual size")
        case .keys(let all):
            // "redo" is Shift-Command-Z on a Mac
            let parts = (all == "main+y" ? "main+shift+z" : all).split(separator: "+").map(String.init)
            var flags: CGEventFlags = []
            for (name, flag) in [("main", CGEventFlags.maskCommand), ("shift", .maskShift), ("alt", .maskAlternate)] where parts.contains(name) { flags.insert(flag) }
            guard let last = parts.last, let code = hands.code(last) else { throw Refusal("That key is not known") }
            let said = ["main+c": "Copied", "main+v": "Pasted", "main+a": "Selected all", "main+s": "Saved", "main+z": "Undid it", "main+y": "Redid it"]
            return try keys(Int(code), flags, said[all] ?? "Pressed \(all.replacingOccurrences(of: "main", with: "command"))")
        case let .point(name, nth):
            try hands.trusted()
            let want = Words.normal(name), hits = lock.withLock { parts.filter { $0.name == want } }
            guard !hits.isEmpty else { throw Refusal("\(name) is no longer there") }
            let hit = hits[nth % hits.count]
            guard let frame = hands.frame(hit.element) else { throw Refusal("\(name) is no longer there") }
            try front()
            try hands.show(CGPoint(x: frame.midX, y: frame.midY))
            return "\(name) is here"
        case .nothing: return ""
        }
    }

    private func undo(_ command: Command) throws -> String {
        if let place = ways.lastIndex(where: { $0.0 == command }) {
            switch ways.remove(at: place).1 {
            case .app(let pid):
                NSRunningApplication(processIdentifier: pid)?.activate()
                return "Went back to the window before"
            case .started(let pid):
                NSRunningApplication(processIdentifier: pid)?.terminate()  // it may still ask about unsaved work
                return "Closed it again"
            case .volume(let old):
                try Speaker.set(old)
                return "Volume \(Int((old * 100).rounded()))%"
            case let .placed(window, frame, minimized):
                if minimized { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) } else { hands.place(window, frame) }
                return "Put the window back"
            }
        }
        let reverse: Command = switch command {
        case .newTab: .closeTab
        case .zoom(let way) where way != 0: .zoom(-way)
        case .keys("main+v"), .keys("main+y"): .keys("main+z")
        case let .scroll(down, amount) where amount != 9: .scroll(down: !down, amount: amount)
        case .mute(let on): .mute(!on)
        case .media("play"): .media("pause")
        case .media("pause"): .media("play")
        case .window("desktop"): .window("desktop")
        case .nextTab: .previousTab
        case .previousTab: .nextTab
        case .back: .forward
        case .forward: .back
        default: throw Refusal("That cannot be taken back")
        }
        _ = try act(reverse)
        return "Took it back"
    }
}

private final class Flags { var active = false, stopped = false }
private final class Box<T>: @unchecked Sendable { var value: T? }

/// The computer's own volume.
private enum Speaker {
    private static func address(_ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func device() throws -> AudioDeviceID {
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size), place = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, &size, &id) == noErr, id != 0 else { throw Refusal("There is no speaker") }
        return id
    }
    static func volume() throws -> Float {
        var value = Float(0), size = UInt32(MemoryLayout<Float>.size), place = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectGetPropertyData(try device(), &place, 0, nil, &size, &value) == noErr else { throw Refusal("This speaker has no volume of its own") }
        return value
    }
    static func set(_ value: Float) throws {
        var value = value, place = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectSetPropertyData(try device(), &place, 0, nil, UInt32(MemoryLayout<Float>.size), &value) == noErr else { throw Refusal("This speaker has no volume of its own") }
    }
    static func mute(_ on: Bool) throws {
        var value = UInt32(on ? 1 : 0), place = address(kAudioDevicePropertyMute)
        guard AudioObjectSetPropertyData(try device(), &place, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr else { throw Refusal("This speaker cannot be muted") }
    }
    static var playing: Bool {
        var value = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size), place = address(kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal)
        guard let device = try? device() else { return false }
        return AudioObjectGetPropertyData(device, &place, 0, nil, &size, &value) == noErr && value != 0
    }
}
