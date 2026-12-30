// The app's side of the widgets: links from them, their sign-in, fresh numbers, and the phrases for Siri.
import AppIntents
import SwiftUI
import WidgetKit

@MainActor enum WidgetBridge {
    private static var refresh: Task<Void, Never>?
    private static var last = Date.distantPast

    /// Call once, when the app starts.
    static func start(_ store: Store) {
        OnyxRoute.open = { go($0, store) }
        share()
    }

    /// Hands the sign-in and the settings a widget needs to the widgets. Cheap when nothing changed.
    static func share() {
        let now = Session.token.map {
            WidgetLogin(token: $0, base: Store.base.absoluteString, theme: UserDefaults.standard.string(forKey: "theme") ?? "mono", details: Pref.on(Pref.details))
        }
        guard now != OnyxShare.login else { return }
        OnyxShare.login = now
        if now == nil { OnyxShare.snapshot = nil }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Something changed on the PC. Several changes in a row become one refresh.
    /// iOS counts refreshes while the app is away, so small news waits then; `important` news does not.
    static func learned(important: Bool = false) {
        let away = UIApplication.shared.applicationState == .background
        let pause: Double = away && !important ? max(1.5, 300 - Date.now.timeIntervalSince(last)) : 1.5
        guard refresh == nil || important else { return }
        refresh?.cancel()
        refresh = Task {
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { return }
            refresh = nil
            last = .now
            share()
            let before = OnyxShare.snapshot?.summary
            guard let new = try? await OnyxLine().summary(), new.summary != before else { return }
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Links from widgets and Live Activities. When the app was not running, they wait for the PC to answer.
    static func go(_ url: URL, _ store: Store) {
        Task {
            for _ in 0..<150 {
                if case .ready = store.phase, !store.loadingChat { break }
                if case .signIn = store.phase { return }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard case .ready = store.phase else { return }
            store.drawerOpen = false
            store.panel = nil
            switch url.host() {
            case "images": store.showImages = true
            case "chat": store.show(url.lastPathComponent)
            case "new", "speak":
                withAnimation(.snappy) { store.showImages = false }
                if store.threadID == nil || !store.items.isEmpty { store.newChat(in: nil) }
                if url.host() == "speak", sharedVoice.state == .off { await sharedVoice.start(store) }
            default: break
            }
        }
    }
}

struct OnyxShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .grayBlue
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskOnyxIntent(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) something"], shortTitle: "Ask Onyx", systemImageName: "text.bubble")
        AppShortcut(intent: TalkIntent(), phrases: ["Talk to \(.applicationName)"], shortTitle: "Talk", systemImageName: "waveform")
        AppShortcut(intent: DictateIntent(), phrases: ["Dictate to \(.applicationName)"], shortTitle: "Dictate", systemImageName: "mic")
        AppShortcut(intent: NewChatIntent(), phrases: ["Start a chat in \(.applicationName)", "New \(.applicationName) chat"], shortTitle: "New chat", systemImageName: "square.and.pencil")
        AppShortcut(intent: DrawIntent(), phrases: ["Make a picture in \(.applicationName)"], shortTitle: "Make a picture", systemImageName: "photo")
        AppShortcut(intent: StopAllIntent(), phrases: ["Stop \(.applicationName)"], shortTitle: "Stop", systemImageName: "stop.fill")
    }
}
