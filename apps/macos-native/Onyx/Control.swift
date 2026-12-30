// Lets the AI use this Mac from a chat on another computer, only after it was switched on here (LINK.md, Part 2).
// Everything it does is written to link-log.txt. It never answers a password or permission window, never opens System
// Settings for the AI, and never touches Onyx itself, whose Approve button belongs to you.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import SwiftUI

@MainActor let sharedControl = RemoteControl()

@MainActor @Observable
final class RemoteControl {
    enum Level: String, CaseIterable { case off, ask, full }
    static let abilities = ["run", "read_file", "write_file", "list_files", "screenshot", "tree", "click", "move", "drag", "type", "keys", "scroll", "open", "reflex"]

    private(set) var level: Level
    private(set) var doing = ""
    private(set) var question: (session: String, words: String)?     // Reflex wants a Yes before this
    private(set) var active = false                      // shown on screen while this Mac is being used, and a few seconds after
    @ObservationIgnored private var calls: [String: Stop] = [:]
    @ObservationIgnored private var quiet: Task<Void, Never>?
    @ObservationIgnored private let hands = Hands()
    @ObservationIgnored private var sign: NSPanel?
    @ObservationIgnored private var edge: NSPanel?          // the colored frame around the screen; clicks go through it
    @ObservationIgnored private lazy var reflex = ReflexActs(hands) { note in DispatchQueue.main.async { MainActor.assumeIsolated { sharedControl.reflexDid(note) } } }
    @ObservationIgnored private var mouse: (watch: Any?, moved: Double, since: Date) = (nil, 0, .now)
    @ObservationIgnored private var remoteWords = false     // the ones Reflex hears now
    @ObservationIgnored private var watch: Any?
    @ObservationIgnored private var lastEscape = 0.0
    nonisolated static let mark: Int64 = 0x4F6E7978       // on every key the AI presses, so its own Esc does not count

    init() { level = Level(rawValue: UserDefaults.standard.string(forKey: "control") ?? "") ?? .off }

    /// Only the switch in this Mac's own settings, and Stop, call this.
    func set(_ new: Level) {
        level = new
        UserDefaults.standard.set(new.rawValue, forKey: "control")
        log("LINK " + new.rawValue)
        if new == .off { for call in calls.values { call.now() }; if remoteWords { reflex.stop("Control was switched off") } }
        sharedStore.hub.announce()
    }

    /// Ends what is running and switches control off, so the AI cannot simply go on.
    func stopEverything() {
        log("STOP by the user")
        let own = reflex.listening && !remoteWords && calls.isEmpty
        for call in calls.values { call.now() }
        stopReflex("Stopped")
        if own { return }  // stopping your own spoken words does not switch control off
        if level != .off { set(.off) }
        doing = "Stopped. Control of this Mac is off."
    }

    func stop(_ call: String?) { if let call { calls[call]?.now() } else { stopEverything() } }
    func disconnected() {
        for call in calls.values { call.now() }
        if remoteWords { reflex.stop("The connection was lost") }
    }

    // MARK: Onyx Reflex, LINK.md Part 3

    /// Words from another device count only while control is on here. This Mac's own microphone needs no switch: you are sitting in front of it.
    func hear(_ session: String, _ text: String, last: Bool, remote: Bool) {
        if remote, level == .off {
            sharedStore.send(["op": "reflexDid", "session": session, "state": "failed", "words": "Control is off on that computer"])
            return
        }
        remoteWords = remote
        if !active { doing = "Listening" }
        active = true
        quiet?.cancel()
        showSign()
        watchKeys()
        if mouse.watch == nil {  // a hand on the mouse ends it; movements made by programs carry a mark
            mouse.watch = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
                guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.mark else { return }
                MainActor.assumeIsolated {
                    guard let self, self.reflex.listening else { return }
                    if self.mouse.since.timeIntervalSinceNow < -1 { self.mouse.since = .now; self.mouse.moved = 0 }
                    self.mouse.moved += abs(event.deltaX) + abs(event.deltaY)
                    if self.mouse.moved > 60 { self.question = nil; self.reflex.stop("Stopped because you moved the mouse") }
                }
            }
        }
        reflex.hear(session, text, last: last, remote: remote)
    }

    func confirm(_ session: String, _ ok: Bool) { question = nil; reflex.confirm(session, ok) }
    private func stopReflex(_ why: String) { question = nil; reflex.stop(why); sharedSpeech.stopped() }

    private func reflexDid(_ note: ReflexActs.Note) {
        if note.state != "end" { log("REFLEX \(note.state) | \(note.words)") }
        if note.state == "ask" { question = (note.session, note.words) } else if !note.words.isEmpty, note.state != "model" { doing = note.words }
        if note.remote {
            var message: JSON = ["op": "reflexDid", "session": note.session, "state": note.state, "words": note.words, "ms": note.ms]
            if note.state == "model" { message["careful"] = note.careful; message["did"] = note.did }
            sharedStore.send(message)
        } else if note.state == "model" {
            sharedTalk.pass(note.words, did: note.did, careful: note.careful)
            doing = "Asked Onyx"
        } else if note.state == "done" || note.state == "failed" {
            sharedTalk.note(note.words, note.state == "done")
        }
        if note.state == "stopped", !note.remote, !sharedTalk.paused(note.words) { sharedSpeech.stopped() }
        if ["end", "stopped", "done", "failed"].contains(note.state) { rest() }
    }

    /// The sign goes away a little after the last thing was done.
    private func rest() {
        quiet?.cancel()
        quiet = Task {
            try? await Task.sleep(for: .seconds(question == nil ? 12 : 60))
            guard !Task.isCancelled, calls.isEmpty, !reflex.listening else { return }
            question = nil
            active = false
            sign?.orderOut(nil)
            edge?.orderOut(nil)
        }
    }

    func call(_ id: String, _ tool: String, _ args: JSON, approved: Bool, chat: String) {
        let what = Self.brief(tool, args)
        let refusal = level == .off ? "Control is off on this Mac. The user can switch it on in Onyx, on this Mac."
            : level == .ask && !approved ? "This Mac asks before every action, and this one was not approved." : nil
        log("\(refusal == nil ? "START" : "REFUSED") | chat \(chat) | \(what)")
        if let refusal { return answer(id, .failure(Refusal(refusal))) }
        let stop = Stop()
        calls[id] = stop
        doing = what
        quiet?.cancel()
        active = true
        showSign()
        watchKeys()
        Task {
            let result: Result<[JSON], Error>
            do {
                result = .success(try await hands.use(tool, args, stop) { text in
                    Task { @MainActor in sharedStore.send(["op": "deviceOutput", "call": id, "text": text]) }
                })
            } catch { result = .failure(error) }
            calls[id] = nil
            if case .failure(let error) = result { log("FAILED | \(what) | \(error.localizedDescription)") } else { log("DONE | " + what) }
            answer(id, result)
            if calls.isEmpty { rest() }
        }
    }

    private func watchKeys() {
        if watch == nil {  // Esc twice within a second is the same as Stop; works once Accessibility is allowed
            watch = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.mark else { return }
                MainActor.assumeIsolated {
                    guard let self, self.active else { return }
                    if event.timestamp - self.lastEscape < 1 { self.stopEverything() }
                    self.lastEscape = event.timestamp
                }
            }
        }
    }

    private func answer(_ id: String, _ result: Result<[JSON], Error>) {
        var message: JSON = ["op": "deviceResult", "call": id]
        switch result {
        case .success(let content): message["ok"] = true; message["content"] = content
        case .failure(let error): message["ok"] = false; message["content"] = [["type": "text", "text": error.localizedDescription]]
        }
        sharedStore.send(message)
    }

    private static func brief(_ tool: String, _ args: JSON) -> String {
        let a = { (key: String) in args[key].map { "\($0)" } ?? "" }
        let text = switch tool {
        case "run": "Running: " + a("command")
        case "read_file": "Reading " + a("path")
        case "write_file": "Writing \(a("path")) (\(a("text").count) characters)"
        case "list_files": "Looking in " + a("path")
        case "screenshot": "Looking at the screen"
        case "tree": "Reading a window"
        case "click": args["name"] != nil ? "Clicking " + a("name") : args["id"] != nil ? "Clicking item " + a("id") : "Clicking at \(a("x")), \(a("y"))"
        case "move": "Moving the mouse"
        case "drag": "Dragging to \(a("to_x")), \(a("to_y"))"
        case "type": "Typing: " + a("text")
        case "keys": "Pressing " + a("keys")
        case "scroll": "Scrolling"
        case "open": "Opening " + a("name")
        default: tool
        }
        return String(text.prefix(1500))
    }

    private func log(_ line: String) {
        let file = Agent.support.appending(path: "link-log.txt")
        try? FileManager.default.createDirectory(at: Agent.support, withIntermediateDirectories: true)
        if ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 5 << 20 {
            _ = try? FileManager.default.replaceItemAt(Agent.support.appending(path: "link-log-old.txt"), withItemAt: file)
        }
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        let clean = line.map { $0.isNewline ? " " : String($0) }.joined()
        try? handle.write(contentsOf: Data((Date.now.formatted(.iso8601) + "  " + clean + "\n").utf8))
    }

    /// A small sign on top of everything while this Mac is being used, with Stop.
    private func showSign() {
        if sign == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 44), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: ControlSign())
            sign = panel
        }
        if let screen = NSScreen.main { sign?.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 230, y: screen.visibleFrame.maxY - 56)) }
        sign?.orderFrontRegardless()
        if calls.isEmpty { return }  // Reflex only listens; the frame is for the AI at work
        if edge == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = NSHostingView(rootView: Rectangle().strokeBorder(Color.warn.opacity(0.85), lineWidth: 4).ignoresSafeArea())
            edge = panel
        }
        if let screen = NSScreen.main { edge?.setFrame(screen.frame, display: true) }
        edge?.orderFrontRegardless()
    }
}

private struct ControlSign: View {
    var body: some View {
        HStack(spacing: 12) {
            ThinkingMark()
            Text(sharedControl.question?.words ?? sharedControl.doing).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let question = sharedControl.question {
                Button("Yes") { sharedControl.confirm(question.session, true) }.buttonStyle(.plain).fontWeight(.semibold)
                    .padding(.horizontal, 12).frame(height: 26).background(.white, in: .capsule).foregroundStyle(.black)
                Button("No") { sharedControl.confirm(question.session, false) }.buttonStyle(.plain).padding(.horizontal, 6)
            }
            Button("Stop") { sharedControl.stopEverything() }.buttonStyle(.plain).fontWeight(.semibold)
                .padding(.horizontal, 12).frame(height: 26).background(Color.warn, in: .capsule).foregroundStyle(.black)
        }
        .foregroundStyle(.white).padding(.horizontal, 14).frame(width: 460, height: 44)
        .background(Color.black, in: .capsule).overlay { Capsule().strokeBorder(Color.line) }
        .environment(\.colorScheme, .dark)
    }
}

final class Stop: @unchecked Sendable {
    private let flag = Flag()
    var isSet: Bool { flag.isSet }
    func now() { flag.set() }
}

/// Does the work, away from the main thread and one thing at a time where the mouse and keyboard are involved.
final class Hands: @unchecked Sendable {
    private let queue = DispatchQueue(label: "onyx.hands"), apart = DispatchQueue(label: "onyx.commands", attributes: .concurrent)
    private var parts: [(element: AXUIElement, name: String)] = []
    private var view: (origin: CGPoint, scale: Double) = (.zero, 1)     // of the last screenshot, to turn its points into the screen's

    /// Windows only a person may use: passwords, permissions, settings that protect the Mac, alerts with Approve, and Onyx.
    private static let offLimits: Set<String> = ["com.apple.securityagent", "com.apple.localauthentication.uiagent", "com.apple.usernotificationcenter", "com.apple.coreservices.uiagent",
        "com.apple.systempreferences", "com.apple.loginwindow", "com.apple.notificationcenterui", "com.apple.accessibility.universalaccessauthwarn", "com.apple.passwords",
        "com.apple.keychainaccess", "com.apple.controlcenter", "app.onyx.mac", "app.onyx.mac.test"]

    func use(_ tool: String, _ args: JSON, _ stop: Stop, live: @escaping @Sendable (String) -> Void) async throws -> [JSON] {
        let alone = ["screenshot", "tree", "click", "move", "drag", "type", "keys", "scroll", "open"].contains(tool)
        return try await withCheckedThrowingContinuation { done in
            (alone ? queue : apart).async { [self] in
                done.resume(with: Result {
                    if stop.isSet { throw Refusal("Stopped by the user.") }
                    switch tool {
                    case "run": return try run(args, stop, live)
                    case "read_file": return try readFile(args)
                    case "write_file": return try writeFile(args)
                    case "list_files": return try listFiles(args)
                    case "screenshot": return try screenshot(args)
                    case "tree": return try tree(args)
                    case "click": return try click(args, stop)
                    case "move": return try move(args, stop)
                    case "drag": return try drag(args, stop)
                    case "type": return try type(args, stop)
                    case "keys": return try keys(args)
                    case "scroll": return try scroll(args, stop)
                    case "open": return try open(args)
                    default: throw Refusal("This Mac has no tool named \(tool).")
                    }
                })
            }
        }
    }

    private func said(_ text: String) -> [JSON] { [["type": "text", "text": text]] }

    // MARK: terminal and files

    /// zsh as the signed-in user. Nothing can be typed into it, so a password question ends instead of waiting.
    private func run(_ args: JSON, _ stop: Stop, _ live: @escaping @Sendable (String) -> Void) throws -> [JSON] {
        guard let command = args["command"] as? String, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Refusal("No command was given.") }
        let limit = Double(min(max(args["timeout"] as? Int ?? 120, 1), 1800))
        let folder = (args["cwd"] as? String).flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory()
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &directory), directory.boolValue else { throw Refusal("There is no folder \(folder)") }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-lc", command]
        task.currentDirectoryURL = URL(fileURLWithPath: folder)
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe
        let output = Output()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; output.close() } else { output.add(data) }
        }
        defer { pipe.fileHandleForReading.readabilityHandler = nil }
        try task.run()
        // If Onyx is killed, this helper notices that nobody holds its input any more, and ends the command with all it started.
        let guardian = Process(), hold = Pipe()
        guardian.executableURL = URL(fileURLWithPath: "/bin/sh")
        guardian.arguments = ["-c", "read _; k() { for c in $(pgrep -P $1); do k $c; done; kill -9 $1; }; k \(task.processIdentifier)"]
        guardian.standardInput = hold
        guardian.standardOutput = FileHandle.nullDevice
        guardian.standardError = FileHandle.nullDevice
        try? guardian.run()
        defer { if guardian.isRunning { kill(guardian.processIdentifier, SIGKILL) }; try? hold.fileHandleForWriting.close() }
        let begun = Date.now
        var why: String?, ended: Date?
        while true {
            Thread.sleep(forTimeInterval: 0.2)
            if let text = output.fresh() { live(text) }
            if !task.isRunning, ended == nil { ended = .now }
            if let ended, output.closed || ended.timeIntervalSinceNow < -0.8 { break }  // a program left in the background may keep the pipe open
            if stop.isSet { why = "Stopped by the user." } else if begun.timeIntervalSinceNow < -limit { why = "Stopped: it took longer than the time limit." }
            if why != nil, ended == nil { Self.end(task.processIdentifier); task.waitUntilExit(); break }
        }
        let text = output.all.trimmingCharacters(in: .whitespacesAndNewlines)
        if let why { throw Refusal(text + "\n[\(why)]") }
        return said((text.isEmpty ? "(no output)" : text) + "\n[exit code \(task.terminationStatus)]")
    }

    /// The command with everything it started.
    private static func end(_ pid: pid_t) {
        var children = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        kill(pid, SIGKILL)
        for child in children.prefix(Int(max(0, count))) where child > 1 { end(child) }
    }

    private func path(_ args: JSON) throws -> String {
        let path = ((args["path"] as? String ?? "") as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw Refusal("Give a full path, such as /Users/name/file.txt.") }
        return path
    }

    private func readFile(_ args: JSON) throws -> [JSON] {
        let url = URL(fileURLWithPath: try path(args))
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 20 << 20 else { throw Refusal("The file has \(size >> 20) MB. Read a part of it with run.") }
        let data = try Data(contentsOf: url)
        if ["png", "jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased()), let image = NSBitmapImageRep(data: data)?.cgImage { return [try picture(image).0] }
        guard !data.contains(0) else { throw Refusal("That is not a text file.") }
        let text = String(decoding: data, as: UTF8.self), from = max(0, args["offset"] as? Int ?? 0), total = text.count
        let part = String(text.dropFirst(from).prefix(18_000)), end = from + part.count
        return said(end < total ? part + "\n[more: read again with offset \(end), \(total) characters in all]" : part)
    }

    private func writeFile(_ args: JSON) throws -> [JSON] {
        let url = URL(fileURLWithPath: try path(args))
        guard let text = args["text"] as? String else { throw Refusal("No text was given.") }
        let old = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        return said(old.map { "Replaced \(url.path) (\($0) bytes before, \(text.utf8.count) now)." } ?? "Created \(url.path) (\(text.utf8.count) bytes).")
    }

    private func listFiles(_ args: JSON) throws -> [JSON] {
        let entries = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: try path(args)), includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])
        let rows = entries.map { url -> (Bool, String) in
            let about = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]), folder = about?.isDirectory == true
            return (!folder, url.lastPathComponent + (folder ? "/" : "  \(about?.fileSize ?? 0)"))
        }
        .sorted { $0.0 != $1.0 ? !$0.0 : $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.1)
        let more = rows.count - 500
        return said(rows.isEmpty ? "(empty folder)" : rows.prefix(500).joined(separator: "\n") + (more > 0 ? "\n[\(more) more]" : ""))
    }

    // MARK: the screen

    private func picture(_ image: CGImage) throws -> (JSON, Double) {
        let scale = min(1, 1600 / Double(max(image.width, image.height)))
        let width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Refusal("The picture could not be made.") }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = canvas.makeImage(), let data = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { throw Refusal("The picture could not be made.") }
        return (["type": "image", "mimeType": "image/jpeg", "data": data.base64EncodedString()], Double(width))
    }

    private func screenshot(_ args: JSON) throws -> [JSON] {
        guard CGPreflightScreenCaptureAccess() else { throw Refusal("Onyx may not see this Mac's screen yet. The user can allow it under System Settings, Privacy & Security, Screen Recording.") }
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), count: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &count)
        let number = max(0, args["screen"] as? Int ?? 0)
        guard number < Int(count) else { throw Refusal("There are \(count) screens, counted from 0.") }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-C", "-D", "\(number + 1)", file.path]
        try task.run()
        task.waitUntilExit()
        guard let data = try? Data(contentsOf: file), let image = NSBitmapImageRep(data: data)?.cgImage else { throw Refusal("The screen could not be read.") }
        let (shot, width) = try picture(image), bounds = CGDisplayBounds(ids[number])
        view = (bounds.origin, bounds.width / width)
        return [shot] + said("Screen \(number) of \(count). In front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing").")
    }

    func trusted() throws {
        guard AXIsProcessTrusted() else { throw Refusal("Onyx may not use this Mac's windows, mouse and keyboard yet. The user can allow it under System Settings, Privacy & Security, Accessibility.") }
    }

    func check(_ app: NSRunningApplication?) throws {
        guard let app else { return }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { throw Refusal("Onyx's own window is off limits. The user decides there.") }
        if Self.offLimits.contains(app.bundleIdentifier?.lowercased() ?? "") { throw Refusal("\(app.localizedName ?? "That window") is for the user only: it holds passwords, permissions or approvals.") }
    }

    func check(at point: CGPoint) throws {
        var element: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success, let element, AXUIElementGetPid(element, &pid) == .success else {
            throw Refusal("It is not clear what is at that point, so it was not clicked.")
        }
        try check(NSRunningApplication(processIdentifier: pid))
    }

    /// The app asked for by name, or the one in front; behind Onyx, the next one.
    func app(_ name: String?) throws -> NSRunningApplication {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let name, !name.isEmpty {
            if let exact = running.first(where: { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame }) ?? running.first(where: { $0.localizedName?.localizedCaseInsensitiveContains(name) == true }) { return exact }
            if let titled = running.first(where: { app in windows(app).contains { text($0, kAXTitleAttribute).localizedCaseInsensitiveContains(name) } }) { return titled }
            throw Refusal("No window named \(name). Open: " + running.compactMap(\.localizedName).joined(separator: ", "))
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier { return front }
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowLayer as String] as? Int == 0 }
        for window in order {
            if let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != ProcessInfo.processInfo.processIdentifier, let app = running.first(where: { $0.processIdentifier == pid }) { return app }
        }
        throw Refusal("No window is open.")
    }

    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }
    func text(_ element: AXUIElement, _ name: String) -> String { (value(element, name) as? String ?? "").replacingOccurrences(of: "\n", with: " ") }
    func windows(_ app: NSRunningApplication) -> [AXUIElement] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.7)
        return value(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    func frame(_ element: AXUIElement) -> CGRect? {
        guard let at = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(at as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private func tree(_ args: JSON) throws -> [JSON] {
        try trusted()
        let app = try app(args["window"] as? String)
        try check(app)
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.7)
        let window = value(element, kAXFocusedWindowAttribute).map { $0 as! AXUIElement } ?? windows(app).first
        guard let window else { throw Refusal("\(app.localizedName ?? "That app") has no open window.") }
        parts = []
        var rows = ["\(app.localizedName ?? "App"): \(text(window, kAXTitleAttribute))"], end = Date.now + 4
        if let bar = value(element, kAXMenuBarAttribute) { for menu in value(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? [] { note(menu, "MenuBarItem", text(menu, kAXTitleAttribute), 1, &rows) } }
        walk(window, 0, &rows, end)
        end = .now
        if rows.count >= 500 { rows.append("[more items were left out]") }
        return said(rows.joined(separator: "\n"))
    }

    private func note(_ element: AXUIElement, _ role: String, _ name: String, _ depth: Int, _ rows: inout [String]) {
        rows.append(String(repeating: " ", count: min(depth, 12)) + "[\(parts.count)] \(role) \(name.prefix(160))")
        parts.append((element, name))
    }

    private func walk(_ element: AXUIElement, _ depth: Int, _ rows: inout [String], _ end: Date) {
        guard depth < 30, rows.count < 500, Date.now < end else { return }
        for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            let role = text(child, kAXRoleAttribute).replacingOccurrences(of: "AX", with: "")
            let secret = text(child, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            let name = [text(child, kAXTitleAttribute), text(child, kAXDescriptionAttribute), secret ? "(password, for the user only)" : text(child, kAXValueAttribute)].filter { !$0.isEmpty }.joined(separator: " | ")
            let plain = ["Group", "ScrollArea", "SplitGroup", "Unknown", "LayoutArea", "Row", "Cell", "Column", "List"].contains(role) && name.isEmpty
            if !plain, !role.isEmpty { note(child, role, name, depth, &rows) }
            walk(child, plain ? depth : depth + 1, &rows, end)
        }
    }

    // MARK: mouse and keyboard

    private func mouse(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left, count: Int = 0) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        if count > 0 { event?.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
        event?.setIntegerValueField(.eventSourceUserData, value: RemoteControl.mark)
        event?.post(tap: .cghidEventTap)
    }

    /// Moves the mouse where everybody can follow it: quick at first, slower near the goal.
    private func glide(_ to: CGPoint, _ stop: Stop, held: Bool = false) throws {
        let from = CGEvent(source: nil)?.location ?? to
        let (dx, dy) = (to.x - from.x, to.y - from.y)
        let steps = Int(min(max(hypot(dx, dy) / 40, 1), 24))
        for n in 1...steps {
            if stop.isSet { throw Refusal("Stopped by the user.") }
            let t = 1 - pow(1 - Double(n) / Double(steps), 3)
            mouse(held ? .leftMouseDragged : .mouseMoved, CGPoint(x: from.x + dx * t, y: from.y + dy * t))
            Thread.sleep(forTimeInterval: 0.014)
        }
    }

    /// Leads the eye to a place, with a little shake at the end.
    func show(_ place: CGPoint) throws {
        try glide(place, Stop())
        for x in [6.0, -6, 6, -6, 0] {
            mouse(.mouseMoved, CGPoint(x: place.x + x, y: place.y))
            Thread.sleep(forTimeInterval: 0.07)
        }
    }

    func code(_ name: String) -> Int? { Self.names[name] }

    /// A point given in the last screenshot.
    private func spot(_ args: JSON, _ x: String = "x", _ y: String = "y") -> CGPoint? {
        guard let x = (args[x] as? NSNumber)?.doubleValue, let y = (args[y] as? NSNumber)?.doubleValue else { return nil }
        return CGPoint(x: view.origin.x + x * view.scale, y: view.origin.y + y * view.scale)
    }

    private func move(_ args: JSON, _ stop: Stop) throws -> [JSON] {
        try trusted()
        guard let point = spot(args) else { throw Refusal("Give x and y in the last screenshot.") }
        try glide(point, stop)
        return said("Moved.")
    }

    private func drag(_ args: JSON, _ stop: Stop) throws -> [JSON] {
        try trusted()
        guard let from = spot(args), let to = spot(args, "to_x", "to_y") else { throw Refusal("Give x, y, to_x and to_y in the last screenshot.") }
        try check(at: from)
        try check(at: to)
        try glide(from, stop)
        mouse(.leftMouseDown, from, count: 1)
        Thread.sleep(forTimeInterval: 0.06)
        defer { mouse(.leftMouseUp, CGEvent(source: nil)?.location ?? to, count: 1) }  // the button never stays down
        try glide(to, stop, held: true)
        Thread.sleep(forTimeInterval: 0.06)
        return said("Dragged.")
    }

    private func click(_ args: JSON, _ stop: Stop) throws -> [JSON] {
        try trusted()
        let button = args["button"] as? String ?? "left", double = args["double"] as? Bool ?? false
        var point: CGPoint, name = "that point"
        if args["id"] == nil, args["name"] == nil, let place = spot(args) {
            point = place
        } else {
            let part: (element: AXUIElement, name: String)
            if let id = args["id"] as? Int {
                guard parts.indices.contains(id) else { throw Refusal("There is no item \(id). Read the window again with tree.") }
                part = parts[id]
            } else {
                guard let wanted = args["name"] as? String, !wanted.isEmpty else { throw Refusal("Say what to click: id, name, or x and y.") }
                _ = try tree(args)
                let hits = parts.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
                let near = hits.isEmpty ? parts.filter { $0.name.localizedCaseInsensitiveContains(wanted) } : hits
                guard let only = near.first else { throw Refusal("Nothing is named \(wanted). Read the window with tree.") }
                guard near.count == 1 else { throw Refusal("\(near.count) items are named \(wanted). Read the window with tree and click by id.") }
                part = only
            }
            var pid: pid_t = 0
            AXUIElementGetPid(part.element, &pid)
            let owner = NSRunningApplication(processIdentifier: pid)
            try check(owner)
            name = part.name.isEmpty ? "the item" : part.name
            if let area = frame(part.element), area.width > 0 { try glide(CGPoint(x: area.midX, y: area.midY), stop) }  // so that a person sees what is pressed
            if button == "left", !double, AXUIElementPerformAction(part.element, kAXPressAction as CFString) == .success { return said("Clicked \(name).") }
            guard let frame = frame(part.element), frame.width > 0 else { throw Refusal("\(name) is no longer there. Read the window again with tree.") }
            owner?.activate()
            Thread.sleep(forTimeInterval: 0.15)
            point = CGPoint(x: frame.midX, y: frame.midY)
        }
        try check(at: point)
        try glide(point, stop)
        let (kind, down, up): (CGMouseButton, CGEventType, CGEventType) = button == "right" ? (.right, .rightMouseDown, .rightMouseUp)
            : button == "middle" ? (.center, .otherMouseDown, .otherMouseUp) : (.left, .leftMouseDown, .leftMouseUp)
        for count in 1...(double ? 2 : 1) {
            for type in [down, up] {
                mouse(type, point, kind, count: count)
                Thread.sleep(forTimeInterval: 0.03)
            }
        }
        return said("Clicked \(name).")
    }

    /// Typing goes to whatever has the cursor, so that must be neither a password field nor a window for the user only.
    func ready() throws {
        try trusted()
        if IsSecureEventInputEnabled() { throw Refusal("A password field has the cursor. Only the user may type there.") }
        try check(NSWorkspace.shared.frontmostApplication)
        var focused: CFTypeRef?, pid: pid_t = 0
        if AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused {
            AXUIElementGetPid(focused as! AXUIElement, &pid)
            try check(NSRunningApplication(processIdentifier: pid))
        }
    }

    private func type(_ args: JSON, _ stop: Stop) throws -> [JSON] {
        let text = args["text"] as? String ?? ""
        guard !text.isEmpty else { throw Refusal("No text was given.") }
        try write(text) { stop.isSet }
        return said("Typed \(text.count) characters.")
    }

    func write(_ text: String, stopped: () -> Bool) throws {
        var units: [UniChar] = []
        func send() {
            guard !units.isEmpty else { return }
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.setIntegerValueField(.eventSourceUserData, value: RemoteControl.mark)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
            units = []
            Thread.sleep(forTimeInterval: 0.012)
        }
        try ready()
        for (index, letter) in text.enumerated() {
            if index % 40 == 39 {  // the cursor may have moved to something else meanwhile
                send()
                if stopped() { throw Refusal("Stopped by the user.") }
                try ready()
            }
            if letter.isNewline { send(); press(CGKeyCode(kVK_Return), []) } else { units += Array(String(letter).utf16); if units.count > 12 { send() } }
        }
        send()
    }

    func press(_ key: CGKeyCode, _ flags: CGEventFlags) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.setIntegerValueField(.eventSourceUserData, value: RemoteControl.mark)
            event?.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.03)
    }

    private static let names: [String: Int] = ["enter": kVK_Return, "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape, "esc": kVK_Escape, "backspace": kVK_Delete,
        "delete": kVK_ForwardDelete, "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K,
        "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V,
        "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
        "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket]

    private func keys(_ args: JSON) throws -> [JSON] {
        let wanted = args["keys"] as? String ?? ""
        var presses: [(CGKeyCode, CGEventFlags)] = []
        for chord in wanted.lowercased().split(separator: " ") {
            var flags: CGEventFlags = [], key: Int?
            for part in chord.split(separator: "+").map(String.init) {
                switch part {
                case "cmd", "command", "meta", "win": flags.insert(.maskCommand)
                case "ctrl", "control": flags.insert(.maskControl)
                case "alt", "option", "opt": flags.insert(.maskAlternate)
                case "shift": flags.insert(.maskShift)
                default: key = Self.names[part]
                    if key == nil { throw Refusal("There is no key named \(part). Examples: cmd+s, shift+tab, enter.") }
                }
            }
            guard let key else { throw Refusal("\(chord) has no key to press.") }
            presses.append((CGKeyCode(key), flags))
        }
        guard !presses.isEmpty else { throw Refusal("No keys were given.") }
        for (key, flags) in presses { try ready(); press(key, flags) }
        return said("Pressed \(wanted).")
    }

    private func scroll(_ args: JSON, _ stop: Stop) throws -> [JSON] {
        try trusted()
        if let point = spot(args) {
            try check(at: point)
            try glide(point, stop)
            try wheel(min(max(args["steps"] as? Int ?? 3, -50), 50), point)
            return said("Scrolled.")
        }
        let app = try app(args["window"] as? String)
        try check(app)
        guard let window = front(app), let frame = frame(window) else { throw Refusal("There is no window to scroll.") }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let steps = min(max(args["steps"] as? Int ?? 3, -50), 50)
        try wheel(steps, point)
        return said("Scrolled \(app.localizedName ?? "the window").")
    }

    func wheel(_ steps: Int, _ point: CGPoint) throws {
        try check(at: point)
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(-steps * 3), wheel2: 0, wheel3: 0)
        event?.location = point
        event?.post(tap: .cghidEventTap)
    }

    /// The window an app has in front.
    func front(_ app: NSRunningApplication) -> AXUIElement? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.7)
        return value(element, kAXFocusedWindowAttribute).map { $0 as! AXUIElement } ?? windows(app).first
    }

    func place(_ window: AXUIElement, _ frame: CGRect) {
        var origin = frame.origin, size = frame.size
        if let value = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
    }

    /// The media keys of the keyboard: 16 play or pause, 17 next, 18 previous.
    func mediaKey(_ key: Int) {
        for down in [true, false] {
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00), timestamp: 0, windowNumber: 0, context: nil,
                               subtype: 8, data1: key << 16 | (down ? 0xA : 0xB) << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Everything in a window, for commands that are spoken.
    func scan(_ window: AXUIElement, until end: Date) -> [(element: AXUIElement, role: String, subrole: String, name: String)] {
        var found: [(element: AXUIElement, role: String, subrole: String, name: String)] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard depth < 30, found.count < 700, Date.now < end else { return }
                let title = text(child, kAXTitleAttribute)
                found.append((child, text(child, kAXRoleAttribute).replacingOccurrences(of: "AX", with: ""), text(child, kAXSubroleAttribute), title.isEmpty ? text(child, kAXDescriptionAttribute) : title))
                walk(child, depth + 1)
            }
        }
        walk(window, 0)
        return found
    }

    private func open(_ args: JSON) throws -> [JSON] {
        let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("-") else { throw Refusal("Say what to open.") }
        if name.localizedCaseInsensitiveContains("system settings") || name.localizedCaseInsensitiveContains("system preferences") { throw Refusal("System Settings is for the user only.") }
        let task = Process(), path = (name as NSString).expandingTildeInPath
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if name.contains("://") {
            guard ["http", "https"].contains(URL(string: name)?.scheme?.lowercased() ?? "") else { throw Refusal("Only http and https addresses can be opened.") }
            task.arguments = [name]
        } else { task.arguments = path.hasPrefix("/") ? [path] : ["-a", name] }
        let problem = Pipe()
        task.standardError = problem
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw Refusal(String(decoding: problem.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return said("Opened \(name).")
    }
}

/// What a command prints, collected on one thread and read on another.
private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data(), shown = 0, done = false
    func add(_ more: Data) { lock.withLock { if data.count < 200_000 { data.append(more) } } }
    func close() { lock.withLock { done = true } }
    var closed: Bool { lock.withLock { done } }
    var all: String { lock.withLock { String(decoding: data, as: UTF8.self) } }

    /// What is new since the last time, without cutting a letter in half.
    func fresh() -> String? {
        lock.withLock {
            var end = data.count
            if !done { while end > shown, end > data.count - 4, String(data: data[shown..<end], encoding: .utf8) == nil { end -= 1 } }
            guard end > shown else { return nil }
            defer { shown = end }
            return String(decoding: data[shown..<end], as: UTF8.self)
        }
    }
}
