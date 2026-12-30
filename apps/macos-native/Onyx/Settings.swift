// Settings, with what this Mac allows and what macOS itself has to allow.
import ApplicationServices
import AVFoundation
import SwiftUI
import UserNotifications

struct SettingsPanel: View {
    @Environment(Store.self) private var store
    @AppStorage("theme") private var theme = Theme.mono
    @AppStorage(Pref.approvals) private var approvals = true
    @AppStorage(Pref.replies) private var replies = true
    @AppStorage(Pref.details) private var details = true
    @AppStorage(Pref.newFull) private var newFull = false
    @AppStorage(Pref.steer) private var steer = false
    @AppStorage(Typing.key) private var typingHelp = true
    @AppStorage(Chime.on) private var sounds = true
    @AppStorage(Chime.inApp) private var soundsInApp = true
    @AppStorage(Cue.key) private var voiceSounds = true
    @State private var allowed = UNAuthorizationStatus.authorized
    @State private var leaving = false

    var body: some View {
        Form {
            Section {
                NavigationLink { PersonalPage() } label: { LabeledContent("Personal", value: store.personal?.name ?? "") }
                NavigationLink { VaultView(vault: store.vault) } label: { Text("Passwords, tokens and keys") }
                NavigationLink { MemoryPage().buttonStyle(.plain) } label: { LabeledContent("Memory", value: store.memory.map { $0.on ? $0.notes.count.formatted() : "Off" } ?? "") }
            } footer: { note("Your name, your own instructions and what the AI remembers, the same on every device.") }
            PowerSection()
            HelpSection()
            Section {
                NavigationLink("MCP servers") { AppsPage() }
                NavigationLink("Skills") { SkillsPage() }
                NavigationLink("Scheduled") { SchedulePage() }
            } footer: { note("More tools and apps for the AI, instructions for special jobs, and tasks it does by itself.") }
            Section("Color") {
                HStack {
                    ForEach(Theme.allCases) { choice in
                        Button { withAnimation(.snappy) { theme = choice } } label: {
                            Circle().fill(choice.accent).frame(width: 26, height: 26)
                                .overlay { if theme == choice { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.black) } }
                                .padding(3).overlay { Circle().strokeBorder(theme == choice ? choice.accent : .clear, lineWidth: 2) }
                        }
                        .buttonStyle(.plain).frame(maxWidth: .infinity).help(choice.rawValue.capitalized).accessibilityLabel(choice.rawValue.capitalized)
                    }
                }
            }
            if let chosen = store.defaultModel {
                Section {
                    Picker("Default model", selection: Binding { chosen } set: { store.setDefault($0) }) {
                        Text("Chat").tag("chat"); Text("Coding").tag("coding"); Text("Last used").tag("last")
                    }
                } footer: { note("Used for new chats and when your PC starts, on all your devices. A running reply is never interrupted for it.") }
            }
            if let person = store.voicePerson {
                Section {
                    Picker("Voice", selection: Binding { person } set: { store.setVoice($0) }) { Text("Female").tag("female"); Text("Male").tag("male") }
                } footer: { note("Reads the answers in voice mode, on all your devices.") }
            }
            if let way = store.defaultThink {
                Section {
                    Picker("Thinking", selection: Binding { way } set: { store.setDefaultThink($0) }) { ForEach(Think.allCases) { Text($0.label).tag($0) } }
                } footer: { note("For new chats with the chat model. Instant answers at once, Quick thinks briefly, Deep plans and checks. Each chat can have its own, in the message box.") }
            }
            Section {
                Toggle("Typing help", isOn: $typingHelp)
            } footer: { note("Marks and corrects spelling, completes in grey (Tab takes it) and suggests replies. All of it is done on this Mac, and never in code.") }
            Section {
                Picker("New chats start with", selection: $newFull) { Text("Folder").tag(false); Text("Full access").tag(true) }
            } header: { Text("Access") } footer: {
                note("Folder asks before leaving the chat's folder. Full access runs everything on that computer without asking.")
            }
            RightsSection()
            LocationSection()
            Section {
                LabeledContent("Agent", value: agent)
                Toggle("Other devices may control chats on this Mac", isOn: $steer).onChange(of: steer) { store.hub.announce() }
            } header: { Text("This Mac") } footer: {
                note("Your chats on this Mac are always listed on your other devices, and a copy is kept on your PC so you can read them there. With this switched on, any device signed in with your passcode can also send, stop and approve in them. That lets it run commands on this Mac.")
            }
            Section {
                Picker("Let the AI use this Mac from chats on other computers", selection: Binding { sharedControl.level } set: { sharedControl.set($0) }) {
                    Text("Off").tag(RemoteControl.Level.off)
                    Text("Ask me each time").tag(RemoteControl.Level.ask)
                    Text("Full").tag(RemoteControl.Level.full)
                }
                Button("Show what it did") { NSWorkspace.shared.activateFileViewerSelecting([Agent.support.appending(path: "link-log.txt")]) }
            } header: { Text("Control") } footer: {
                note("Commands, files, screen, mouse and keyboard. While it works, a sign with Stop is on your screen, and Stop also switches this off. Password and permission windows, System Settings and Onyx itself are always left to you.")
            }
            Section {
                NavigationLink { PermissionsPage() } label: {
                    LabeledContent("What macOS has to allow", value: AXIsProcessTrusted() && CGPreflightScreenCaptureAccess() ? "All set" : "Something is missing")
                }
            } footer: { note("Control of this Mac and spoken commands need your permission in System Settings.") }
            Section("Alerts") {
                if allowed == .notDetermined { Button("Turn on alerts") { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]); await refresh() } } }
                if allowed == .denied {
                    LabeledContent("macOS does not show alerts from Onyx") { Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) } }
                }
                Toggle("Approvals and questions", isOn: $approvals)
                Toggle("Finished replies and pictures", isOn: $replies)
                Toggle("Show what it says", isOn: $details)
            }
            Section {
                Toggle("Sounds", isOn: $sounds.animation(.snappy))
                if sounds {
                    ForEach(Chime.allCases, id: \.self) { ChimeRow(chime: $0) }
                    Toggle("Also while Onyx is in front", isOn: $soundsInApp)
                }
                Toggle("When the microphone opens and closes", isOn: $voiceSounds)
            } header: { Text("Sounds") } footer: { note("Focus is respected.") }
            Section("Devices") {
                ForEach(store.hub.devices) { device in
                    LabeledContent { Text(device.online ? "Online" : "Offline") } label: { Text(device.name + (device.you ? " (this Mac)" : "")) }
                }
                LabeledContent("Your PC", value: (Store.base.host() ?? "") + (store.unreachable ? ", not reachable" : ", connected"))
                Button("Sign out", role: .destructive) { leaving = true }
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .scrollContentBackground(.hidden)
        .tint(theme == .mono ? .green : theme.accent)
        .confirmationDialog("Sign out on this Mac?", isPresented: $leaving) {
            Button("Sign out", role: .destructive) { store.signOut() }
        } message: { Text("Chats running on this Mac stop. You'll need your passcode to come back.") }
    }

    private func refresh() async { allowed = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }

    private var agent: String {
        switch sharedAgent.state {
        case .off: "Not connected"
        case .starting: "Starting"
        case .ready: "Ready"
        case .failed(let why): why
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }
}

/// What only the person at this Mac can allow, why, and how. Nothing here is asked before you press its button.
struct PermissionsPage: View {
    @State private var screen = false
    @State private var windows = false
    @State private var microphone = false

    var body: some View {
        Form {
            Section {
                Text("macOS protects the screen, the mouse and the keyboard. Only you can open them for Onyx, and you can take it back in the same place at any time.")
            }
            row("Accessibility", "To read windows, click, type, and move windows: for spoken commands and for chats on your other computers. Also makes Esc twice work as Stop.", windows, "Privacy_Accessibility") {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)  // puts Onyx into the list there
            }
            row("Screen Recording", "So a chat can look at your screen. Without it, everything else still works.", screen, "Privacy_ScreenCapture") { _ = CGRequestScreenCaptureAccess() }
            row("Microphone", "To talk into the message box and to speak commands. The sound is turned into words on this Mac and goes nowhere else.", microphone, "Privacy_Microphone") {
                if AVAudioApplication.shared.recordPermission == .undetermined { AVAudioApplication.requestRecordPermission { _ in } }
            }
            Section("If it does not work") {
                Text("macOS may ask to quit and reopen Onyx; do that once. After installing a new version it can happen that the switch is on but does nothing: remove Onyx from the list with the minus button and add it again.")
                Text("Commands that need an administrator make macOS ask you in its own window. Onyx never sees your password, and never answers such a window.")
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).navigationTitle("What macOS has to allow")
        .task {
            while !Task.isCancelled {
                screen = CGPreflightScreenCaptureAccess(); windows = AXIsProcessTrusted(); microphone = AVAudioApplication.shared.recordPermission == .granted
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func row(_ name: String, _ why: String, _ allowed: Bool, _ page: String, _ ask: @escaping () -> Void) -> some View {
        Section {
            LabeledContent {
                if allowed { Label("Allowed", systemImage: "checkmark").foregroundStyle(.secondary) } else {
                    Button("Allow\u{2026}") {
                        ask()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?" + page)!)
                    }
                }
            } label: { Text(name); Text(why) }
            if !allowed { Text("Press Allow, then switch on Onyx in the list that opens.").foregroundStyle(.secondary) }
        }
    }
}
