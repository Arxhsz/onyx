// Onyx for the Mac. The model runs on the PC; chats started here work on this Mac.
import SwiftUI

@main
struct OnyxApp: App {
    @NSApplicationDelegateAdaptor private var life: Life
    @AppStorage("theme") private var theme = Theme.mono
    private let store = sharedStore

    var body: some Scene {
        Window("Onyx", id: "main") {
            RootView()
                .environment(store)
                .environment(\.theme, theme)
                .tint(theme.accent)
                .preferredColorScheme(.dark)
                .frame(minWidth: 640, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { store.newChat(in: nil) }.keyboardShortcut("n")
                Button("New Temporary Chat") { store.newTemporary() }.keyboardShortcut("n", modifiers: [.command, .option])
                Button("New Chat in Folder…") { store.newInFolder() }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { store.panel = .settings }.keyboardShortcut(",") }
            CommandMenu("Chat") {
                Button("Stop Reply") { store.stop() }.keyboardShortcut(".").disabled(!store.working)
                Button(store.isPaused ? "Continue Reply" : "Pause Reply") { store.pause(store.threadID, !store.isPaused) }.disabled(!store.working)
                Button("Library") { store.panel = .library }.keyboardShortcut("l")
                Button("Fork Chat") { if let id = store.threadID { store.fork(id) } }.disabled(store.items.isEmpty || store.showImages)
                Button("Open Project Folder") { if let id = store.threadID { store.openProject(id, store.cwd) } }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(store.threadID == nil || store.cwd.isEmpty)
                Button("Reflex") { sharedSpeech.toggle() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Browser") { sharedBrowser.toggle() }.keyboardShortcut("b")
                Button("Stats") { store.panel = .stats }.keyboardShortcut("i")
            }
        }
        MenuBarExtra {
            MenuBar().environment(store)
        } label: {
            Image(systemName: store.waiting.isEmpty ? store.busy.isEmpty ? "octagon" : "octagon.fill" : "exclamationmark.octagon.fill").accessibilityLabel("Onyx")
        }
    }
}

extension Store {
    /// The folder of a chat: in Finder when it is on this Mac, otherwise its files beside the chat.
    func openProject(_ chat: String, _ path: String) {
        guard hub.isMine(chat) else { Task { await desk.showProject(chat) }; return }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), folder.boolValue else { notice = "The folder is not there any more."; return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)  // shows the folder, also one that is an app
    }

    /// On this Mac the usual folder window; for the PC its folders come over the connection.
    func newInFolder() {
        showImages = false
        if hub.onMac { if let folder = Files.chooseFolder() { newChat(in: folder.path) } } else { chooseFolder() }
    }
}

final class Life: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ note: Notification) {
        Pref.setDefaults()
        Chime.prepare()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        sharedStore.spark.askPC = { sharedStore.send(["op": "ideas", "mode": $0]) }  // greetings, when this Mac cannot make them up itself
        let background = sharedStore.background
        background.openChat = { MainWindow.open(); sharedStore.show($0) }
        background.looking = { sharedStore.looking(at: $0) }
        background.microphone = { sharedVoice.state != .off }
        let center = NotificationCenter.default
        // a closed window counts as not looking, also while the menu bar item keeps the app going
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let main = (note.object as? NSWindow).map(MainWindow.isMain) ?? false
            MainActor.assumeIsolated { if main { sharedStore.sceneChanged(.background) } }
        }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            let main = (note.object as? NSWindow).map(MainWindow.isMain) ?? false
            MainActor.assumeIsolated { if main { sharedStore.sceneChanged(.active) } }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { if MainWindow.visible { sharedStore.sceneChanged(.active) } } }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { sharedStore.sceneChanged(.background) } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Task { await sharedStore.start() } }
        }
        sharedSpeech.shortcut()
        Task { await sharedStore.start() }
        #if DEBUG
        Drive.begin()
        #endif
    }

    /// Closing the window keeps the chats on this Mac running; the menu bar shows them.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let mine = sharedStore.busy.filter { sharedStore.hub.isMine($0) }.count
        guard mine > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = mine == 1 ? "A chat is still working on this Mac" : "\(mine) chats are still working on this Mac"
        alert.informativeText = "Quitting stops them. Closing only the window lets them go on."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep running")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ note: Notification) { sharedAgent.stop() }
}

/// Running chats on every computer, each with Stop.
struct MenuBar: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let running = store.chats.filter { store.busy.contains($0.id) || store.waiting.contains($0.id) }
        if running.isEmpty { Text("No chats are running") }
        ForEach(running) { chat in
            Menu(String(chat.name.prefix(40))) {
                Text(store.waiting.contains(chat.id) ? "Needs your approval" : store.paused.contains(chat.id) ? "Paused" : store.hub.waitText(chat.id) ?? String((store.background.status[chat.id] ?? "Working").prefix(60)))
                if let home = store.hub.homes[chat.id] { Text("On " + home.name) }
                Divider()
                Button("Open") { show { store.show(chat.id) } }
                Button(store.paused.contains(chat.id) ? "Continue" : "Pause") { store.pause(chat.id, !store.paused.contains(chat.id)) }
                Button("Stop") { store.send(["op": "stop", "threadId": chat.id]) }
            }
        }
        if running.count > 1 { Button("Stop all") { for chat in running { store.send(["op": "stop", "threadId": chat.id]) } } }
        if sharedControl.active { Divider(); Text(sharedControl.doing.prefix(60)); Button("Stop using this Mac") { sharedControl.stopEverything() } }
        Divider()
        SpeechMenu(show: show)
        Button("New chat") { show { store.showImages = false; store.newChat(in: nil) } }
        Button("Open Onyx") { show {} }
        Divider()
        Button("Quit Onyx") { NSApp.terminate(nil) }
    }

    private func show(_ then: () -> Void) {
        openWindow(id: "main")
        NSApp.activate()
        then()
    }
}

/// The chat window can be closed while Onyx goes on in the menu bar; an alert has to bring it back.
@MainActor enum MainWindow {
    static var reopen: (() -> Void)?
    nonisolated static func isMain(_ window: NSWindow) -> Bool { MainActor.assumeIsolated { window.identifier?.rawValue.hasPrefix("main") == true } }
    static var visible: Bool { NSApp.windows.contains { isMain($0) && $0.isVisible } }
    static func open() { reopen?(); NSApp.activate() }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch store.phase {
            case .starting:
                VStack(spacing: 16) {
                    Orb(size: 150)
                    if store.unreachable {
                        Text("Can't reach your PC").font(.headline)
                        Text("Check that Tailscale is connected on this Mac and the PC is awake.").foregroundStyle(.secondary)
                    }
                }
                .transition(.opacity)
            case .signIn(let setup): SignInView(setup: setup).transition(.opacity)
            case .ready: MainView().transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: store.unreachable)
        .sheet(isPresented: Bindable(store).touring) { TourView() }
        .onAppear { MainWindow.reopen = { openWindow(id: "main") } }
    }
}

struct MainView: View {
    @Environment(Store.self) private var store
    @AppStorage("sidebar") fileprivate var sidebar = true
    @AppStorage("browserWidth") private var browserWidth = 520.0
    @State private var pulled: Double?
    @State fileprivate var width = 1200.0
    @State fileprivate var parked = false  // the chats make room for the browser in a narrow window, and come back after it

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 0) {
            if sidebar {
                Sidebar().frame(width: 264).transition(.move(edge: .leading))
                Rectangle().fill(Color.line).frame(width: 1).ignoresSafeArea()
            }
            ChatPane(sidebar: $sidebar).frame(minWidth: 380)
            if sharedBrowser.shown {
                Rectangle().fill(Color.line).frame(width: 1).ignoresSafeArea()
                    .overlay { Color.clear.frame(width: 9).contentShape(.rect).pointerStyle(.columnResize)
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
                            if pulled == nil { pulled = browserWidth }
                            browserWidth = min(1100, max(340, (pulled ?? browserWidth) - drag.translation.width))
                        }.onEnded { _ in pulled = nil }) }
                    .zIndex(1)
                BrowserPane().frame(minWidth: 340, idealWidth: browserWidth, maxWidth: browserWidth).transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy(duration: 0.28), value: sidebar)
        .background { GeometryReader { room in Color.clear.onChange(of: room.size.width, initial: true) { _, now in width = now; fit() } } }
        .onChange(of: sharedBrowser.shown) { _, open in if open { fit() } else if parked { parked = false; sidebar = true } }
        .onChange(of: sidebar) { _, open in if open, sharedBrowser.shown, width < Self.all { parked = false; sharedBrowser.toggle() } }
        .overlay { DropHost() }
        .sheet(item: $store.panel) { PanelView(panel: $0) }
        .background { Color.clear.signInWindow("page") }
        .background { Color.clear.signInWindow("chat") }
        .onChange(of: store.drawerOpen) { _, open in if open { sidebar = true; store.drawerOpen = false } }
        .environment(\.openURL, OpenURLAction { url in  // links in replies: web pages only, opened in the browser
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
    }
}

extension MainView {
    fileprivate static let all = 990.0  // chats, chat and browser at their narrowest

    fileprivate func fit() { if sharedBrowser.shown, sidebar, width < Self.all { parked = true; sidebar = false } }
}

struct PanelView: View {
    @Environment(Store.self) private var panelStore
    let panel: Store.Panel
    @Environment(\.dismiss) private var dismiss

    private var title: String {
        switch panel {
        case .stats: "Stats"
        case .settings: "Settings"
        case .folders: "New chat on your PC"
        case .library: "Library"
        case .personal: "Personal"
        case .reflex: "Onyx Reflex"
        case .vault: "Passwords"
        case .memory: "Memory"
        case .skills: "Skills"
        case .apps: "MCP servers"
        case .schedule: "Scheduled"
        case .pictures: "Find pictures"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch panel {
                case .stats: StatsPanel()
                case .settings: SettingsPanel()
                case .folders: FolderPanel()
                case .library: LibraryView()
                case .personal: PersonalPage()
                case .reflex: ReflexPanel()
                case .vault: VaultView(vault: panelStore.vault)
                case .memory: MemoryPage().buttonStyle(.plain)
                case .skills: SkillsPage()
                case .apps: AppsPage()
                case .schedule: SchedulePage()
                case .pictures: PictureSearchPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(panel == .folders ? "Cancel" : "Done") { dismiss() } } }
        }
        .frame(width: panel == .library || panel == .pictures ? 760 : 560, height: 640)
        .presentationBackground(Color.panel)
        .preferredColorScheme(.dark)
    }
}
