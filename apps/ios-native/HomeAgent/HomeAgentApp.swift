// Onyx: a native client for the Codex server running on the PC. Needs Tailscale connected.
import SwiftUI
import UserNotifications

@main
struct HomeAgentApp: App {
    private let store = sharedStore
    @AppStorage("theme") private var theme = Theme.mono
    @Environment(\.scenePhase) private var scene

    init() {
        Pref.setDefaults()
        Chime.prepare()
        WidgetBridge.start(sharedStore)
        LiveControl.handle = { await sharedStore.control($0) }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_CLEAR_ALERTS"] != nil { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
        #endif
        sharedStore.spark.askPC = { sharedStore.send(["op": "ideas", "mode": $0]) }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_IDEAS"] != nil {
            sharedStore.spark.add("chat", greetings: ["Sample greeting that types itself"], ideas: ["Explain how tides work", "Show which programs use the most memory", "Plan a cozy rainy Sunday", "Delete my old files"], words: ["Pondering", "Tinkering"])
        }
        #endif
        LiveControl.begin = { await sharedStore.begin($0) }
        LiveControl.talk = { action in
            switch action {
            case .end: sharedTalk.stop()
            case .skip: sharedTalk.interrupt()
            case .cancel: sharedVoice.discard()
            case .keep: await sharedVoice.finish()
            }
        }
        sharedStore.background.microphone = { sharedVoice.state != .off || sharedTalk.shown }
        sharedVoice.released = { sharedStore.background.keepAwake() }
        sharedStore.background.looking = { sharedStore.looking(at: $0) }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_PICTURE"] != nil {  // a picture as if it had been chosen, with a slow or broken way to the PC
            Task {
                try? await Task.sleep(for: .seconds(4))
                let picture = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { page in
                    UIColor.systemIndigo.setFill(); page.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
                    UIColor.systemOrange.setFill(); page.cgContext.fillEllipse(in: CGRect(x: 300, y: 150, width: 300, height: 300))
                }
                sharedStore.addPicture(picture)
            }
        }
        if ProcessInfo.processInfo.environment["ONYX_SOUNDS"] != nil { Task { await soundCheck() } }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_TALK"] != nil { Task { try? await Task.sleep(for: .seconds(6)); Storm.stage(sharedStore)
            switch ProcessInfo.processInfo.environment["ONYX_TALK"] {
            case "look": for _ in 0..<60 { try? await Task.sleep(for: .milliseconds(500)); if case .ready = sharedStore.phase {} else { sharedStore.phase = .ready } }  // a late answer of the PC would cover it
            case "clock": sharedStore.background.began("storm", title: "Weather"); sharedStore.background.agents = ProcessInfo.processInfo.environment["ONYX_AGENTS"].flatMap(Int.init).map { ["storm": $0] } ?? [:]
            case "ready":  // work ends, and the card stays for the next
                for key in [Pref.follow, Pref.stay, Pref.live] { UserDefaults.standard.set(true, forKey: key) }
                sharedStore.background.began("storm", title: "Weather"); try? await Task.sleep(for: .seconds(4)); sharedStore.background.finished("storm")
            case "type":
                sharedStore.background.began("a", title: "Boat trip"); sharedStore.background.began("b", title: "Lighthouses and maps")
                try? await Task.sleep(for: .seconds(1))
                await sharedVoice.start(sharedStore); print("TYPE", sharedVoice.state, sharedStore.notice)
            default: await sharedTalk.demo(sharedStore)
            }
        } }
        if ProcessInfo.processInfo.environment["ONYX_CLIMB"] != nil { Task { try? await Task.sleep(for: .seconds(3)); await Storm.climb(sharedStore, seconds: 45) } }
        if let told = ProcessInfo.processInfo.environment["ONYX_STORM"]?.split(separator: " ").compactMap({ Int($0) }), let seconds = told.first {
            Task {
                try? await Task.sleep(for: .seconds(5))
                await Storm.studies(sharedStore) { print("STORM shot", $0) }
                for seed in told.dropFirst() { await Storm.run(sharedStore, seconds: Double(seconds), seed: seed) { print("STORM shot", $0) } }
                print("STORM end")
            }
        }
        #endif
        sharedStore.background.watch = { sharedWaker.watch($0) }
        sharedStore.background.openChat = { sharedStore.show($0) }
    }

    @ViewBuilder private var screen: some View {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_FIGURES"] != nil { FigureSheet() } else { RootView() }
        #else
        RootView()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            screen
                .environment(store)
                .environment(\.theme, theme)
                .tint(theme.accent)
                .preferredColorScheme(.dark)
                .task { await store.start() }
                .onOpenURL { store.link($0) }
                .onChange(of: scene) { _, now in store.sceneChanged(now) }
        }
        .commands {  // the menu bar of an iPad, and the keys of a keyboard on it
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { store.startNew() }.keyboardShortcut("n")
                Button("Temporary Chat") { store.newTemporary() }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { store.panel = .settings }.keyboardShortcut(",") }
            CommandGroup(replacing: .sidebar) { Button("Show or Hide Chats") { store.toggleList() }.keyboardShortcut("s", modifiers: [.command, .control]) }
            CommandMenu("Chat") {
                Button("Stop") { store.stop() }.keyboardShortcut(".").disabled(!store.working)
                Button(store.isPaused ? "Continue" : "Pause") { store.pause(store.threadID, !store.isPaused) }.disabled(!store.working)
                Button("Browser") { store.browsing.toggle() }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(store.threadID == nil)
                Button("Library") { store.panel = .library }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Images") { store.choose("images") }.keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
        .backgroundTask(.urlSession(Waker.name)) { await sharedWaker.woken() }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var connecting = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch store.phase {
            case .starting:
                VStack(spacing: 16) {
                    Orb(size: 150, color: theme.accent)
                    if store.unreachable {
                        Text("Can't reach your PC").font(.headline)
                        Text("Check that Tailscale is connected and the PC is awake.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(40)
                .transition(.opacity)
                .safeAreaInset(edge: .bottom) {
                    if store.unreachable { Button("Another computer") { connecting = true }.buttonStyle(.plain).foregroundStyle(.secondary).frame(height: 50) }
                }
                .sheet(isPresented: $connecting) { ConnectView { connecting = false }.presentationBackground(.black).environment(store).environment(\.theme, theme) }
            case .signIn(let setup):
                if Store.address.isEmpty { ConnectView().transition(.opacity) } else { SignInView(setup: setup).transition(.opacity) }
            case .ready: MainView().transition(.opacity)
            }
        }
        .onChange(of: store.drop?.id, initial: true) { _, now in DropWindow.shared.show(now != nil, theme) }
        .onChange(of: store.vault.viewing != nil, initial: true) { _, now in SignInScreen.shared.show(now, theme) }
        .animation(.easeOut(duration: 0.25), value: store.unreachable)
        .sheet(isPresented: Bindable(store).touring) { TourView() }
    }
}

struct SignInView: View {
    let setup: Bool
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var code = ""
    @State private var passcode = ""
    @State private var problem = ""
    @State private var busy = false
    @State private var address = ""
    @State private var elsewhere = Store.address.isEmpty

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Onyx").font(.largeTitle.bold())
            Text(elsewhere ? "Enter the address that the setup page shows on the computer with Onyx." : setup ? "Enter the setup code from your PC, then choose a passcode." : "Enter your passcode.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.bottom, 12)
            if elsewhere { TextField("https://name.something.ts.net", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().field().onSubmit(go) }
            else if setup { TextField("Setup code", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled().field() }
            if !elsewhere { SecureField(setup ? "New passcode (8 or more)" : "Passcode", text: $passcode).field().onSubmit(go) }
            Button(action: go) {
                Group { if busy { OnyxSpinner() } else { Text("Continue").fontWeight(.semibold) } }
                    .frame(maxWidth: .infinity).frame(height: 50)
            }
            .background(theme.accent, in: .capsule)
            .foregroundStyle(.black)
            .disabled(busy || (elsewhere ? address : passcode).isEmpty)
            Text(problem).font(.footnote).foregroundStyle(Color.warn).multilineTextAlignment(.center)
            if !Store.address.isEmpty { Button(elsewhere ? "Back" : "Another computer") { elsewhere.toggle(); problem = "" }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain) }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 440)
    }

    private func go() {
        busy = true
        Task {
            if elsewhere {
                problem = await store.use(address) ?? ""
                if problem.isEmpty { elsewhere = false }
            } else { problem = await store.signIn(code: code, passcode: passcode) ?? "" }
            busy = false
        }
    }
}

private extension View {
    func field() -> some View { padding(.horizontal, 20).frame(height: 50).background(Color.raised, in: .capsule) }
}
