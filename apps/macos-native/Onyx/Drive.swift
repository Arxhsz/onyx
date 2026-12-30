// Test builds only: works through a list of steps inside the app and saves pictures of its own window,
// so testing needs no permission to control the Mac or to record its screen.
#if DEBUG
import AppKit
import SwiftUI
import UserNotifications

@MainActor enum Drive {
    static func begin() {
        guard let file = ProcessInfo.processInfo.environment["ONYX_STEPS"], let text = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                let words = line.split(separator: " ", maxSplits: 1).map(String.init)
                await step(words[0], words.count > 1 ? words[1] : "")
            }
            print("STEPS DONE")
            NSApp.terminate(nil)
        }
    }

    private static func until(_ seconds: Double, _ what: String, _ ready: () -> Bool) async {
        let limit = Date.now + seconds
        while !ready(), Date.now < limit { try? await Task.sleep(for: .milliseconds(100)) }
        print(ready() ? "ok   " : "FAIL ", what)
    }

    private static func step(_ name: String, _ rest: String) async {
        let store = sharedStore
        switch name {
        case "signin":
            await until(15, "sign-in screen") { if case .signIn = store.phase { true } else { false } }
            print("signin:", await store.signIn(code: "", passcode: rest) ?? "ok")
        case "signhere":
            store.vault.signInHere(at: rest, place: "page")
            await until(20, "sign-in window") { store.vault.viewKey != nil }
        case "signtap":
            let at = rest.split(separator: " ").compactMap { Double($0) }
            store.vault.input("tap", ["x": at[0], "y": at[1]])
        case "signtext": store.vault.input("text", ["text": rest])
        case "signkey": store.vault.input("key", ["key": rest])
        case "signdone":
            store.vault.doneSigningIn()
            await until(15, "window closed") { !store.vault.window && store.vault.viewing == nil }
        case "agent": await until(60, "agent ready") { sharedAgent.state == .ready }
            print("agent:", sharedAgent.state)
        case "place": store.hub.place = rest
        case "new":
            store.newChat(in: rest.isEmpty ? nil : rest)
            await until(20, "new chat") { store.threadID != nil }
            print("chat:", store.threadID ?? "-", store.cwd, "home:", store.hub.openHome?.name ?? "-")
        case "temporary": store.toggleTemporary()
            await until(20, "temporary chat") { store.threadID != nil }
            print("temporary:", store.temporary, "title:", store.title, "home:", store.hub.openHome?.name ?? "-")
        case "model": store.send(["op": "model", "name": rest]); await until(5, "model loading") { store.loadingModel != nil }; print("box:", store.loadingModel ?? "-")
        case "full": store.setAccess(full: rest == "on")
        case "steer": UserDefaults.standard.set(rest == "on", forKey: Pref.steer); store.hub.announce()
        case "attach": store.add([URL(fileURLWithPath: rest)])
            await until(20, "attached") { !store.attachments.isEmpty && store.uploading == 0 }
        case "say": store.draft = rest; store.submit()
        case "draft": store.draft = rest
        case "idle":
            try? await Task.sleep(for: .milliseconds(400))
            await until(Double(rest) ?? 60, "reply finished") { !store.working }
        case "asked": await until(60, "approval asked") { !store.asks.isEmpty }
            if let ask = store.asks.first { print("ask:", ask.headline, "|", ask.brief) }
        case "answer": if let ask = store.asks.first { store.answer(ask, ok: rest == "yes") }
        case "stop": store.stop()
        case "fork": if let id = store.threadID { store.fork(id); await until(20, "fork opened") { store.threadID != id && !store.loadingChat } }
        case "transfer": if let id = store.threadID { store.continueInNew(id, with: rest) }
        case "watch":  // for so many seconds: how far the chat gets away from its end
            func big(_ view: NSView) -> NSScrollView? { (view as? NSScrollView).flatMap { $0.frame.width > 400 ? $0 : nil } ?? view.subviews.lazy.compactMap(big).first }
            let end = Date.now + (Double(rest) ?? 5)
            var path: [Int] = []
            while Date.now < end {
                if let view = NSApp.windows.first(where: MainWindow.isMain)?.contentView.flatMap(big), let all = view.documentView?.frame.height {
                    path.append(Int(all - view.contentView.bounds.maxY + view.contentInsets.bottom))
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            print("from the end: most", path.max() ?? -1, "last", path.last ?? -1, path.enumerated().filter { $0.offset % 10 == 0 }.map(\.element))
        case "resize":  // for so many seconds the window grows and shrinks, like a hand on its corner
            guard let window = NSApp.windows.first(where: MainWindow.isMain) else { print("FAIL  no window"); return }
            let start = window.frame, begun = Date.now
            while Date.now < begun + (Double(rest) ?? 5) {
                let turn = sin(Date.now.timeIntervalSince(begun) * 3)
                window.setFrame(NSRect(x: start.minX, y: start.minY, width: start.width - 170 + 170 * turn, height: start.height - 110 + 110 * turn), display: true)
                try? await Task.sleep(for: .milliseconds(16))
            }
            window.setFrame(start, display: true)
        case "hunt":  // for so many seconds: another long chat, another window size, a pull on the wheel
            guard let window = NSApp.windows.first(where: MainWindow.isMain) else { print("FAIL  no window"); return }
            let start = window.frame, told = rest.split(separator: " ").map(String.init)
            let end = Date.now + (told.first.flatMap(Double.init) ?? 20), chats = told.count > 1 ? Array(told.dropFirst()) : store.chats.prefix(14).map(\.id)
            var turns = 0
            while Date.now < end {
                turns += 1
                if turns % 6 == 1, let id = chats.randomElement() { store.open(id); try? await Task.sleep(for: .milliseconds(500)) }
                window.setFrame(NSRect(x: start.minX, y: start.minY, width: .random(in: 640...1300), height: .random(in: 480...860)), display: true)
                try? await Task.sleep(for: .milliseconds(120))
                if turns % 4 == 0 { await step("scroll", "\([-400, -90, 300].randomElement() ?? 0) 0.3") }
                if turns % 8 == 0 { store.sentCount += 1 }
            }
            window.setFrame(start, display: true)
            print("hunted:", turns, "messages:", store.items.count)
        case "storm":  // seconds and a number that makes the same storm again
            let told = rest.split(separator: " ").compactMap { Int($0) }
            await Storm.run(store, seconds: Double(told.first ?? 20), seed: told.count > 1 ? told[1] : 1) { shot($0) }
        case "news": await Storm.news(store, seconds: 24)
        case "swipes": await Storm.swipes(store)
        case "climb": await Storm.climb(store, seconds: 20)
        case "studies": await Storm.studies(store) { shot($0) }
        case "sidebar": store.drawerOpen = true
        case "desk":  // page, code, files or the path of a file, beside the chat
            if !sharedBrowser.shown { sharedBrowser.toggle() }
            switch rest { case "page": store.desk.shown = .page; case "code": store.desk.shown = .code; case "files": store.desk.shown = .files; case "agents": store.desk.shown = .agents; default: store.desk.open(rest) }
        case "click":  // at x y, from the top left
            let at = rest.split(separator: " ").compactMap { Double($0) }
            guard at.count == 2, let window = NSApp.windows.first(where: MainWindow.isMain) else { return }
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: at[0], y: window.frame.height - at[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(event, atStart: false) }
            }
        case "menu":  // right-click at x y (from the top left) and tell what the menu holds, and in which colour
            let at = rest.split(separator: " ").compactMap { Double($0) }
            guard at.count == 2, let window = NSApp.windows.first(where: MainWindow.isMain) else { print("FAIL  no window"); return }
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: at[0], y: window.frame.height - at[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            var view = window.contentView?.hitTest(event.locationInWindow), menu: NSMenu?
            while menu == nil, let one = view { menu = one.menu(for: event); view = one.superview }
            guard let menu else { print("FAIL  no menu there"); return }
            menu.delegate?.menuNeedsUpdate?(menu); menu.update()
            for item in menu.items {
                let color = item.attributedTitle.flatMap { $0.length > 0 ? $0.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil }
                print("menu item:", item.title, color.map { "colour \($0.usingColorSpace(.sRGB)?.description ?? "?")" } ?? "")
            }
        case "alerts":
            let center = UNUserNotificationCenter.current()
            do { print("asked for alerts:", try await center.requestAuthorization(options: [.alert, .sound])) } catch { print("asked for alerts:", error) }
            let now = await center.notificationSettings()
            print("alerts: status", now.authorizationStatus.rawValue, "alert", now.alertSetting.rawValue, "sound", now.soundSetting.rawValue,
                  "delivered", await center.deliveredNotifications().map { "\($0.request.identifier.prefix(12)) \($0.request.content.title) \($0.request.content.categoryIdentifier)" })
        case "chime": if let chime = Chime(rawValue: rest) { sharedStore.background.notify(chime, "Onyx sound test", "This was " + chime.label, chat: "sound-test"); print("chime:", chime.alertSound) }
        case "hide": NSApp.windows.first { $0.canBecomeMain }?.close()
        case "show": sharedStore.background.openChat?(rest.isEmpty ? store.threadID ?? "" : rest)
            try? await Task.sleep(for: .seconds(1)); print("windows:", NSApp.windows.filter { $0.canBecomeMain && $0.isVisible }.count, "chat:", store.threadID ?? "-")
        case "control": sharedControl.set(.init(rawValue: rest) ?? .off)
        case "open": store.open(rest); await until(30, "chat opened") { !store.loadingChat }
        case "earlier": let before = store.items.count
            store.showEarlier(); await until(10, "older messages") { store.items.count > before }
        case "mark": SpeedMeter.shared.mark(rest)
        case "scroll":  // up or down, for so many seconds, like a hand on the wheel
            let part = rest.split(separator: " ").compactMap { Double($0) }, end = Date.now + part[1]
            func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView).flatMap { $0.frame.width > 400 ? $0 : nil } ?? view.subviews.lazy.compactMap(find).first }
            guard let view = NSApp.windows.first(where: MainWindow.isMain)?.contentView.flatMap(find) else { print("FAIL  nothing to scroll"); return }
            while Date.now < end {
                Hand.last = .now
                let clip = view.contentView
                clip.scroll(to: NSPoint(x: 0, y: max(0, min(clip.bounds.origin.y + part[0], (view.documentView?.frame.height ?? 0) - clip.bounds.height))))
                view.reflectScrolledClipView(clip)
                try? await Task.sleep(for: .milliseconds(16))
            }
        case "stream": store.draft = "/streamtest"; store.submit(); try? await Task.sleep(for: .seconds(12))
        case "speak": await sharedSpeechTest(rest)
        case "openfirst": if let chat = store.chats.first(where: { $0.name.contains(rest) }) { store.open(chat.id) } else { print("FAIL  no chat named", rest) }
        case "archive": if let id = store.threadID { store.send(["op": "archive", "threadId": id]) }
        case "panel": store.panel = Store.Panel(rawValue: rest)
        case "images": store.choose("images")
        case "chats": store.showImages = false
        case "wait": try? await Task.sleep(for: .seconds(Double(rest) ?? 1))
        case "talklook": Storm.stage(store); shot("/tmp/mac-think.png"); Task { await sharedTalk.demo(store) }
        case "talk": await sharedVoice.start(store); print("voice:", sharedVoice.state, store.notice)
        case "talked": await sharedVoice.finish(); print("draft:", store.draft)
        case "list":
            print("devices:", store.hub.devices.map { "\($0.name) \($0.online) steer=\($0.steer)" })
            for chat in store.chats.prefix(12) { print("  chat:", chat.name, "|", chat.folder, "|", store.hub.homes[chat.id]?.name ?? "-", store.busy.contains(chat.id) ? "busy" : "") }
        case "items":
            for item in store.items { print("  item:", String("\(item.kind)".prefix(400))) }
            print("notice:", store.notice, "saved:", store.saved ?? "-", "reserve:", store.timeline.reserve.count, "more:", store.timeline.cursor != nil)
        case "shot": try? await Task.sleep(for: .milliseconds(700)); shot(rest)
        default: print("unknown step", name)
        }
    }

    /// Words as they would come from the microphone, one more every 150 ms.
    private static func sharedSpeechTest(_ text: String) async {
        let id = UUID().uuidString, words = text.split(separator: " ")
        for count in 1...max(1, words.count) {
            sharedControl.hear(id, words.prefix(count).joined(separator: " "), last: false, remote: false)
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(700))
        sharedControl.hear(id, text, last: true, remote: false)
        try? await Task.sleep(for: .seconds(1))
        print("spoken:", text, "->", sharedControl.question?.words ?? sharedControl.doing)
    }

    private static func shot(_ path: String) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) ?? NSApp.windows.first(where: \.canBecomeMain) else { print("FAIL  no window"); return }
        let target = window.attachedSheet ?? window
        guard let view = target.contentView?.superview ?? target.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("shot:", path, window.occlusionState.contains(.visible) ? "seen" : "covered", rep.pixelsWide, rep.pixelsHigh)
    }
}
#endif
