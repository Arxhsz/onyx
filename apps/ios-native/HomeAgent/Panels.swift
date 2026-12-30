// Bottom sheets: stats, settings and the folder picker.
import SwiftUI
import UserNotifications

struct PanelView: View {
    @Environment(Store.self) private var panelStore
    let panel: Store.Panel
    @Environment(\.dismiss) private var dismiss

    private var title: String {
        switch panel {
        case .stats: "Stats"
        case .settings: "Settings"
        case .folders: "New chat"
        case .library: "Library"
        case .personal: "Personal"
        case .reflex: "Onyx Reflex"
        case .vault: "Passwords"
        case .memory: "Memory"
        case .pictures: "Pictures"
        case .skills: "Skills"
        case .apps: "MCP servers"
        case .schedule: "Scheduled"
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
                case .memory: MemoryPage()
                case .pictures: PictureSearchPage()
                case .skills: SkillsPage()
                case .apps: AppsPage()
                case .schedule: SchedulePage()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(panel == .folders ? "Cancel" : "Done") { dismiss() } } }
        }
        .presentationDetents(panel == .stats ? [.height(640), .large] : [.large])
        .presentationDragIndicator(.visible)
        .modifier(PanelSize(large: [.library, .pictures, .vault, .memory].contains(panel)))
        .preferredColorScheme(.dark)
    }
}

/// On an iPad: a window in the middle, larger for what has much to show.
private struct PanelSize: ViewModifier {
    let large: Bool
    func body(content: Content) -> some View { if large { content.presentationSizing(.page) } else { content.presentationSizing(.form) } }
}

struct SettingsPanel: View {
    @Environment(Store.self) private var store
    @AppStorage("theme") private var theme = Theme.mono
    @AppStorage(Pref.approvals) private var approvals = true
    @AppStorage(Pref.replies) private var replies = true
    @AppStorage(Pref.details) private var details = true
    @AppStorage(Chime.on) private var sounds = true
    @AppStorage(Chime.inApp) private var soundsInApp = true
    @AppStorage(Cue.key) private var voiceSounds = true
    @AppStorage(Pref.live) private var live = true
    @AppStorage(Pref.stay) private var stay = true
    @AppStorage(Pref.follow) private var follow = false
    @AppStorage(Pref.newFull) private var newFull = false
    @AppStorage(Typing.key) private var typing = true
    @State private var allowed = UNAuthorizationStatus.notDetermined
    @State private var leaving = false

    var body: some View {
        Form {
            Section {
                NavigationLink { PersonalPage() } label: { LabeledContent("Personal", value: store.personal?.name ?? "") }
                NavigationLink { VaultView(vault: store.vault) } label: { Text("Passwords, tokens and keys") }
                NavigationLink { MemoryPage() } label: { LabeledContent("Memory", value: store.memory.map { $0.on ? $0.notes.count.formatted() : "Off" } ?? "") }
            } footer: { Text("Your name, your own instructions, and what all chats remember.") }
            PowerSection()
            HelpSection()
            Section {
                NavigationLink("MCP servers") { AppsPage() }
                NavigationLink("Skills") { SkillsPage() }
                NavigationLink("Scheduled") { SchedulePage() }
            } footer: { Text("More tools and apps for the AI, instructions for special jobs, and tasks it does by itself.") }
            Section("Color") {
                HStack {
                    ForEach(Theme.allCases) { choice in
                        Button { withAnimation(.snappy) { theme = choice } } label: {
                            Circle().fill(choice.accent).frame(width: 36, height: 36)
                                .overlay { if theme == choice { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.black).transition(.scale) } }
                                .padding(4).overlay { Circle().strokeBorder(theme == choice ? choice.accent : .clear, lineWidth: 2) }
                        }
                        .buttonStyle(PressStyle()).frame(maxWidth: .infinity).accessibilityLabel(choice.rawValue.capitalized)
                    }
                }
                .padding(.vertical, 4)
            }
            if let chosen = store.defaultModel {
                Section {
                    Picker("Default model", selection: Binding { chosen } set: { store.setDefault($0) }) {
                        Text("Chat").tag("chat"); Text("Coding").tag("coding"); Text("Last used").tag("last")
                    }
                } footer: { Text("Used for new chats and when your PC starts, on all your devices. A running reply is never interrupted for it.") }
            }
            if let person = store.voicePerson {
                Section {
                    Picker("Voice", selection: Binding { person } set: { store.setVoice($0) }) { Text("Female").tag("female"); Text("Male").tag("male") }
                } footer: { Text("Reads the answers in voice mode, on all your devices.") }
            }
            if let way = store.defaultThink {
                Section {
                    Picker("Thinking", selection: Binding { way } set: { store.setDefaultThink($0) }) { ForEach(Think.allCases) { Text($0.label).tag($0) } }
                } footer: { Text("For new chats with the chat model. Each chat can have its own in the message box.") }
            }
            Section {
                Toggle("Typing help", isOn: $typing)
            } footer: { Text("Corrects spelling and suggests replies. It happens on this \(ThisDevice.name), and never in code or commands.") }
            Section {
                Picker("New chats start with", selection: $newFull) { Text("Folder").tag(false); Text("Full PC").tag(true) }
            } header: { Text("Access") } footer: {
                Text("Folder asks before leaving the chat's folder. Full PC runs everything on your PC without asking.")
            }
            RightsSection()
            LocationSection()
            Section {
                if allowed == .denied || allowed == .notDetermined {
                    Button(allowed == .denied ? "Turn on in \(ThisDevice.name) Settings" : "Turn on alerts") {
                        if allowed == .denied { UIApplication.shared.open(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                        else { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]); await refresh() } }
                    }
                }
                Toggle("Approvals and questions", isOn: $approvals)
                Toggle("Finished replies and pictures", isOn: $replies)
                Toggle("Show what it says", isOn: $details)
            } header: { Text("Alerts") } footer: { Text("With \"Show what it says\" off, alerts and the Lock Screen don't show commands or replies.") }
            Section {
                Toggle("Sounds", isOn: $sounds.animation(.snappy))
                if sounds {
                    ForEach(Chime.allCases, id: \.self) { ChimeRow(chime: $0) }
                    Toggle("Also while Onyx is open", isOn: $soundsInApp)
                }
                Toggle("When the microphone opens and closes", isOn: $voiceSounds)
            } header: { Text("Sounds") } footer: { Text("Silent mode and Focus are respected.") }
            Section {
                Toggle("Live Activity", isOn: $live)
                Toggle("Stay connected while working", isOn: $stay)
                Toggle("Follow all chats", isOn: $follow).disabled(!live || !stay)
                    .onChange(of: follow) { store.background.prepare() }
            } header: { Text("In the background") } footer: {
                Text("Live Activity shows what a chat is doing on the Lock Screen and Dynamic Island, with Stop and Approve. Staying connected uses a little battery until the work is done. Without it, alerts stop about 30 seconds after you leave.\n\nOff, the card goes away as soon as the last chat has ended.\n\nFollow all chats also shows chats that you start on another device while Onyx is in the background. iOS only lets Onyx change a card that is already there, so a small Ready card then stays on the Lock Screen, and Onyx stays connected, which uses more battery.")
            }
            Section("Your PC") {
                LabeledContent("Address", value: Store.base.host() ?? "")
                LabeledContent("Status", value: store.unreachable ? "Not reachable" : "Connected")
                Button("Sign out", role: .destructive) { leaving = true }
            }
        }
        .scrollContentBackground(.hidden)
        .tint(theme == .mono ? .green : theme.accent)
        .sensoryFeedback(.selection, trigger: theme)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Task { await refresh() } }
        .confirmationDialog("Sign out on this \(ThisDevice.name)? You'll need your passcode to come back.", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { store.signOut() }
        }
    }

    private func refresh() async { allowed = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
}

private struct ChimeRow: View {
    let chime: Chime
    @AppStorage private var on: Bool

    init(chime: Chime) {
        self.chime = chime
        _on = AppStorage(wrappedValue: true, chime.key)
    }

    var body: some View {
        HStack(spacing: 14) {
            Button { chime.play() } label: { Image(systemName: "play.circle").font(.title3).foregroundStyle(.secondary) }
                .buttonStyle(.borderless).accessibilityLabel("Hear " + chime.label)
            Toggle(chime.label, isOn: $on)
        }
    }
}

struct StatsPanel: View {
    @Environment(Store.self) private var store
    @State private var now: PCStats?
    @State private var speed: Double?
    @State private var use: ContextUse?

    var body: some View {
        ScrollView {
            if let use { ContextCard(use: use).padding([.horizontal, .top], 16).transition(.opacity) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                if let usage = store.usage {
                    if use == nil { tile("Context used", usage.context.formatted() + (usage.window.map { " / " + $0.formatted(.number.notation(.compactName)) } ?? ""), usage.fraction) }
                    tile("Last reply", usage.lastOut.formatted() + " tokens")
                    tile("Chat total", usage.totalIn.formatted(.number.notation(.compactName)) + " in · " + usage.totalOut.formatted(.number.notation(.compactName)) + " out")
                } else { tile("Tokens", "After the next reply") }
                tile("Writing speed", now?.busy != true ? "Idle" : speed.map { String(format: "%.1f tokens/s", $0) } ?? "Reading…")
                if let now {
                    if let gpu = now.gpu { tile("GPU", "\(Int(gpu))%", gpu / 100) }
                    if let used = now.vramUsed, let total = now.vramTotal { tile("GPU memory", String(format: "%.1f of %.1f GB", used / 1024, total / 1024), used / total) }
                    if let heat = now.temperature { tile("GPU temperature", "\(Int(heat)) °C" + (now.power.map { " · \(Int($0)) W" } ?? "")) }
                    if let cpu = now.cpu { tile("CPU", "\(Int(cpu))%", cpu / 100) }
                    if let used = now.ramUsed, let total = now.ramTotal { tile("Memory", String(format: "%.1f of %.1f GB", used, total), used / total) }
                }
            }
            .padding(16)
        }
        .task(id: store.working) {  // when the sheet opens, and again after each reply
            let fresh = await store.contextUse()
            withAnimation(.smooth) { use = fresh }
        }
        .task {  // runs only while this sheet is open
            var before: (task: Int?, generated: Double, at: Date)?
            while !Task.isCancelled {
                if let fresh = await store.stats() {
                    let generated = fresh.generated ?? 0, at = Date.now
                    if let before, before.task == fresh.task, generated > before.generated { speed = (generated - before.generated) / at.timeIntervalSince(before.at) }
                    else { speed = nil }
                    before = (fresh.task, generated, at)
                    withAnimation(.smooth) { now = fresh }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func tile(_ label: String, _ value: String, _ fraction: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.75)
            if let fraction { ProgressView(value: min(1, max(0, fraction))).padding(.top, 3) }
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
        .padding(13)
        .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 16))
    }
}

struct FolderPanel: View {
    @Environment(Store.self) private var store
    @State private var computer = "pc"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let here = store.directory
        List {
            if let here {
                if let parent = here.parent { row("Back", "chevron.left", parent) }
                if here.path.isEmpty, here.home?.isPC ?? true { ForEach(pinned, id: \.self) { row(Parser.lastPart($0), "pin", $0) } }
                ForEach(here.shortcuts.filter { !pinned.contains($0) }, id: \.self) { row(Parser.lastPart($0), "star", $0) }
                ForEach(here.folders, id: \.self) { row(here.path.isEmpty ? $0 : Parser.lastPart($0), here.path.isEmpty ? "internaldrive" : "folder", $0) }
            } else { OnyxSpinner(size: 34).frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .safeAreaInset(edge: .top) {
            if store.homes.count > 1 {
                Picker("Computer", selection: Binding { here.map { $0.home?.id ?? "pc" } ?? computer } set: { computer = $0; store.browse("", on: $0) }) {
                    ForEach(store.homes) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .listStyle(.plain)
        .id(here?.path)
        .transition(.push(from: .trailing))
        .animation(.snappy(duration: 0.3), value: here?.path)
        .safeAreaInset(edge: .bottom) {
            if let here, !here.path.isEmpty {
                VStack(spacing: 8) {
                    Text(here.path).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    Button {
                        store.showImages = false
                        store.newChat(in: here.path, on: here.home?.id)
                        store.drawerOpen = false
                        dismiss()
                    } label: { Text("Start chat here").fontWeight(.semibold).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 50).background(.tint, in: .capsule) }
                    .buttonStyle(PressStyle())
                }
                .padding(16).background(.bar)
            }
        }
    }

    private var pinned: [String] { store.pins?.folders ?? [] }

    private func row(_ name: String, _ icon: String, _ path: String) -> some View {
        Button { store.browse(path, on: store.directory?.home?.id) } label: { Label(name, systemImage: icon).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(.rect) }
            .buttonStyle(.plain)
            .contextMenu {
                if store.pins != nil, !path.isEmpty, store.directory?.home?.isPC ?? true {
                    let on = pinned.contains(path)
                    Button(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin") { store.pin("folder", path, !on) }
                }
            }
            .listRowBackground(Color.clear)
    }
}
