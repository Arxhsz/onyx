// The open chat: header, messages, approvals and the message box.
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ChatPane: View {
    @Binding var sidebar: Bool
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var end = ChatEnd()
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if store.showImages { ImagesView().frame(maxWidth: 820).transition(.opacity) } else if store.items.isEmpty, store.outgoingHere.isEmpty {
                    if store.loadingChat { Orb(size: 130, color: theme.accent).transition(.opacity) } else { StartView().transition(.opacity) }
                } else { messages.transaction(value: store.items.isEmpty) { $0.animation = nil }.transition(.opacity) }  // only the fade is animated, not the measuring
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.2), value: store.items.isEmpty)
            .animation(.easeOut(duration: 0.2), value: store.showImages)
            footer
        }
        .background(Color.black.ignoresSafeArea())
        .overlay { if sharedTalk.shown { TalkView().transition(.opacity) } }
        .modifier(MoreSheets(more: store.more))
        // not at the list: another chat, or another version of a message, takes the list off the screen before it could notice
        .onChange(of: store.threadID, initial: true) { _, now in end.begin(now ?? "", $position) }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 14).strokeBorder(theme.accent, lineWidth: 2).padding(8).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { urls, _ in store.add(urls); return true } isTargeted: { dropping = $0 }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            Button { sidebar.toggle() } label: { Image(systemName: "sidebar.left").frame(width: 28, height: 28).contentShape(.rect) }
                .help("Show or hide the chats").accessibilityLabel("Chats")
                .padding(.leading, sidebar ? 0 : 66)  // room for the window's own buttons
            VStack(alignment: .leading, spacing: 0) {
                ChatTitle(name: store.showImages ? "Images" : store.title, began: store.showImages ? nil : store.titleBegan[store.threadID ?? ""]).font(.headline).lineLimit(1)
                if let id = store.threadID, !store.cwd.isEmpty, !store.showImages {
                    Button { store.openProject(id, store.cwd) } label: { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).contentShape(.rect) }
                        .help(store.hub.isMine(id) ? "Open the project folder in Finder" : "Show the project folder of your PC").accessibilityLabel("Open project folder")
                } else { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: 8)
            Menu {
                Picker("Model", selection: Binding { store.showImages ? "images" : store.model ?? "" } set: { store.choose($0) }) {
                    ForEach(store.models) { Text($0.label).tag($0.id) }
                    Text("Images (FLUX.2)").tag("images")
                }
                .pickerStyle(.inline)
            } label: { pill(store.switching != nil ? "Loading " + store.modelLabel : store.showImages ? "Images" : store.modelLabel) }
                .disabled(store.switching != nil).help("Choose the model").accessibilityLabel("Model")
            if store.showImages {
                Menu {
                    Picker("Shape", selection: Binding { store.shape } set: { store.shape = $0 }) {
                        ForEach(["square", "portrait", "landscape"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: { pill(store.shape.capitalized) }
                    .help("Shape of the next picture")
            } else {
                Menu {
                    Picker("Access", selection: Binding { store.fullAccess } set: { store.setAccess(full: $0) }) {
                        Text("Folder: asks before leaving the chat's folder").tag(false)
                        Text("Full: does everything without asking").tag(true)
                    }
                    .pickerStyle(.inline)
                } label: { pill(store.fullAccess ? "Full access" : "Folder", store.fullAccess) }
                    .disabled(store.saved != nil).help(store.fullAccess ? "Full access: does everything without asking" : "Folder: asks before leaving the chat's folder").accessibilityLabel("Access")
            }
            if !store.showImages, store.temporary || (store.items.isEmpty && !store.loadingChat) { TemporaryButton(size: 28) }
            Button { sharedBrowser.toggle() } label: { Image(systemName: "globe").symbolEffect(.pulse, isActive: store.threadID.map { store.surfing[$0] != nil } ?? false).frame(width: 28, height: 28).contentShape(.rect) }.help("Browser (\u{2318}B)").accessibilityLabel("Browser")
            Button { store.panel = .stats } label: {
                ZStack {
                    Circle().stroke(Color.line, lineWidth: 2.5)
                    Circle().trim(from: 0, to: max(0.02, store.usage?.fraction ?? 0)).stroke(theme.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: 16, height: 16).frame(width: 28, height: 28).contentShape(.rect)
            }
            .help("Context \(Int(((store.usage?.fraction ?? 0) * 100).rounded()))% used. Click for stats. (\u{2318}I)").accessibilityLabel("Stats")
            if !sidebar {  // with the chats open, New chat is at their top
                Button { store.showImages = false; store.newChat(in: nil) } label: { Image(systemName: "square.and.pencil").frame(width: 28, height: 28).contentShape(.rect) }
                    .help("New chat (\u{2318}N)").accessibilityLabel("New chat")
            }
        }
        .buttonStyle(.plain).menuStyle(.button).menuIndicator(.hidden)
        .padding(.horizontal, 14).frame(height: 52)
        .ignoresSafeArea(edges: .top)
    }

    private var place: String {
        if store.showImages { return "Drawn on your PC" }
        let home = store.hub.openHome
        let name = home.map { $0.id == Hub.deviceID ? "This Mac" : $0.name } ?? (store.threadID == nil && store.hub.onMac ? "This Mac" : "Your PC")
        return store.cwd.isEmpty ? name : name + "  ·  " + store.cwd.replacingOccurrences(of: home?.id == Hub.deviceID ? URL.homeDirectory.path : "\u{0}", with: "~")
    }

    private func pill(_ text: String, _ strong: Bool = false) -> some View {
        Text(text).font(.callout.weight(strong ? .semibold : .regular)).foregroundStyle(strong ? .black : .white)
            .padding(.horizontal, 11).frame(height: 26).background(strong ? Color.warn : .raised, in: .capsule).fixedSize()
    }

    // MARK: messages

    private func row(_ item: Item, _ ends: [String: TurnCard]) -> some View {
        ItemView(item: item, live: store.working && (item.running || item.id == store.items.last?.id), notes: store.notes(under: item), card: ends[item.id]).equatable().modifier(Arrival(at: store.timeline.came[item.id]))
    }

    /// Not while the list still rolls: macOS works out the whole way of a roll at its start, and would put the list back to where that way leads. The
    /// chat then ran on upwards by itself, through all older messages.
    private func earlier() { if end.top, !end.rolling, !store.growingUp { store.showEarlier() } }

    private var messages: some View {
        let ends = store.more.ends(store.items)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if store.timeline.reserve.isEmpty && store.timeline.cursor != nil {
                    OnyxSpinner(size: 24).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                ForEach(store.items) { row($0, ends) }
                if let study = store.more.study { StudyBox(study: study) { store.more.asked += 1 } }
                if let card = store.more.live { TurnCardView(card: card, live: true).transition(.opacity) }
                OutgoingRows()
                if store.working {
                    if let remote = store.remote {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("On " + (store.devices.first { $0.id == remote.device }?.name ?? "another computer"))
                                Spacer()
                                Button("Stop control") { store.send(["op": "deviceStop", "device": remote.device]) }
                            }
                            Text(remote.text.split(separator: "\n").suffix(6).joined(separator: "\n")).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        .padding(12).background(Color.panel, in: .rect(cornerRadius: 12))
                    }
                }
                // always the last line of a chat: what it is doing, and what it thinks
                WorkingRow(on: store.working, words: store.spark.words, known: store.isPaused ? "Paused" : store.doing, thought: store.isPaused ? "" : store.thinking).foregroundStyle(theme.accent)
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 16)
            .background { PlaceKeeper { (store.grownUp, end.following) } }
        }
        .follows(end, $position, chat: store.threadID ?? "", growingUp: store.growingUp) { store.backAtBottom() }
        .onChange(of: store.sentCount) { end.follow(); position.scrollTo(edge: .bottom) }
        .onChange(of: store.caughtUp) { if end.following { end.renew($position) { store.toEnd() } } }
        .onScrollGeometryChange(for: Int.self) { $0.contentSize.height > $0.containerSize.height ? Int(min($0.contentOffset.y, 4000) / 100) : 40 } action: { _, place in
            end.top = place < 40
            earlier()
        }
        .onChange(of: store.growingUp) { earlier() }
        .onChange(of: end.rolling) { earlier() }
        .onChange(of: store.items.count) { if end.following, !store.growingUp { store.backAtBottom() } }
        .id("\(store.threadID ?? "") \(end.jumps)")
        .overlay(alignment: .bottom) { Group {
            if end.away {
                Button { Task { await end.go($position) { store.toEnd() } } } label: {
                    Image(systemName: "arrow.down").font(.callout.weight(.semibold)).frame(width: 32, height: 32).background(Color.raised, in: .circle).overlay { Circle().strokeBorder(Color.line) }
                }
                .buttonStyle(PressStyle()).padding(.bottom, 8).transition(.opacity).help("Scroll to the latest").accessibilityLabel("Scroll to latest")
            }
        }.animation(.snappy(duration: 0.25), value: end.away) }
    }

    // MARK: approvals, notices and the message box

    private var footer: some View {
        VStack(spacing: 8) {
            if !store.showImages, let ask = store.asks.first {
                AskCard(ask: ask, change: store.items.last { $0.id == ask.itemID }, more: store.asks.count - 1).id(ask.id).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if store.vault.fill != nil {
                VaultCardBox(vault: store.vault).padding(16).background(Color.raised, in: .rect(cornerRadius: 20)).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            PowerCard().buttonStyle(.plain)
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture { store.notice = "" }.transition(.opacity)
            }
            if let saved = store.saved, !store.showImages {
                Label(saved, systemImage: "lock").foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 46).background(Color.raised, in: .rect(cornerRadius: 20))
            } else { if !store.showImages { MoreChips() }; Composer() }
        }
        .frame(maxWidth: 760).padding(.horizontal, 24).padding(.bottom, 16)
        .animation(.snappy, value: notice)
        .animation(.snappy, value: store.more.undone)
        .animation(.snappy, value: store.vault.fill?.ask)
        .quickLookPreview(Binding { store.outputFile } set: { store.outputFile = $0 })
    }

    private var notice: String? { store.power == nil && store.unreachable ? "Reconnecting to your PC…" : store.notice.isEmpty ? nil : store.notice }
}

/// The empty chat, with where it should work underneath.
struct StartView: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var hub = store.hub
        VStack(spacing: 14) {
            Welcome(mode: store.temporary || store.newModel != "coding" ? "chat" : "coding")
            if !store.temporary { HStack(spacing: 12) {
                Picker("Works on", selection: Binding { hub.onMac } set: { mac in
                    guard mac != hub.onMac else { return }
                    hub.place = mac ? "mac" : "pc"
                    store.newChat(in: nil)
                }) {
                    Text("This Mac").tag(true)
                    Text("Your PC").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 190)
                Button { store.newInFolder() } label: {
                    Label(store.cwd.isEmpty ? "Choose a folder…" : store.cwd, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Choose another folder")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14) }
            if hub.onMac, !store.temporary { AgentNote() }
        }
        .frame(maxWidth: 760).padding(.horizontal, 10).padding(.bottom, 12)
    }
}
/// Only says something when this Mac's agent is not ready.
struct AgentNote: View {
    var body: some View {
        switch sharedAgent.state {
        case .failed(let why):
            VStack(spacing: 8) {
                Text("Chats can't run on this Mac right now. " + why).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try again") { Task { await sharedAgent.start() } }
            }
            .frame(maxWidth: 420)
        case .starting: Text("Starting the agent on this Mac…").foregroundStyle(.secondary)
        case .off, .ready: EmptyView()
        }
    }
}

extension Store {
    /// Dropped, pasted or chosen files; pictures are recognized by their type.
    func add(_ urls: [URL]) {
        Task {
            for url in urls {
                let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
                if type?.conforms(to: .image) == true, type?.conforms(to: .svg) != true { addPicture { await Task.detached { try? Data(contentsOf: url) }.value } }
                else if type?.conforms(to: .directory) == true { notice = "Attach files, not folders. A chat can work in a folder: choose it when you start one." }
                else { await addFile(url) }
            }
        }
    }
}

struct Composer: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @FocusState private var typing: Bool
    @State private var picking = false
    private let voice = sharedVoice

    private var loading: Bool { store.loadingModel != nil && !stoppable }
    private var hasContent: Bool { !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.attachments.isEmpty }
    /// The empty box offers to talk instead of sending nothing.
    private var talks: Bool { !hasContent && !store.working && !store.showImages && voice.state == .off && store.uploading == 0 && store.threadID != nil && store.editing == nil }
    private var stoppable: Bool { store.working && !store.showImages && !hasContent }

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            if store.quickShown, voice.state == .off { QuickAnswers().transition(.opacity) }
            else if store.typing.shown, store.draft.isEmpty, !store.working, !store.showImages, voice.state == .off { replies.transition(.opacity) }
            if !store.showImages, store.waitingLine != nil { WaitingLine().transition(.opacity) }
            if !store.suggestions.isEmpty { commands }
            VStack(alignment: .leading, spacing: 0) {
                if store.editing != nil { EditingLine().buttonStyle(.plain) }
                if voice.state == .listening { listening }
                if !store.attachments.isEmpty || store.uploading > 0 { attachments }
                HStack(alignment: .bottom, spacing: 4) {
                    Menu {
                        Button("Files and pictures…") { picking = true }
                        Button("From the Library…") { store.panel = .library }
                        Button("Find pictures on the web…") { store.panel = .pictures }
                        if !store.showImages {
                            Divider()
                            Button("Deep research") { withAnimation(.snappy) { store.more.research = true }; typing = true }
                            Button("Use a skill…") { store.panel = .skills }
                            Button("Talk hands-free") { sharedTalk.start(store) }
                        }
                    } label: { Image(systemName: "plus").font(.system(size: 15, weight: .bold)).frame(width: 30, height: 30).background(.white.opacity(0.11), in: .circle).contentShape(.circle) }
                        .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Attach files and pictures").accessibilityLabel("Attach")
                    TextField(voice.state == .listening ? "Listening…" : store.loadingModel ?? (store.showImages ? "Describe a picture" : store.more.study?.state == "ready" ? "Change the plan" : "Ask anything"), text: $store.draft, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...10).focused($typing).padding(.vertical, 8)
                        .onKeyPress(keys: [.return]) { press in
                            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                                NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                            } else { submit(later: press.modifiers.contains(.command)) }
                            return .handled
                        }
                        .modifier(Spelling(text: store.draft, typing: typing))
                        .opacity(store.loadingModel == nil ? 1 : 0.55)
                    ThinkMenu()
                    Button { sharedSpeech.toggle() } label: {
                        Image(systemName: "cursorarrow.motionlines").foregroundStyle(sharedSpeech.listening ? .black : .white)
                            .frame(width: 30, height: 30).background(sharedSpeech.listening ? theme.accent : .clear, in: .circle).contentShape(.circle)
                    }
                    .help("Reflex: say \u{201C}open Safari and scroll down\u{201D} and it happens while you speak (Control-Option-O)").accessibilityLabel(sharedSpeech.listening ? "Stop Reflex" : "Reflex")
                    Button { Task { if voice.state == .off { await voice.start(store) } else { await voice.finish() } } } label: {
                        Image(systemName: voice.state == .off ? "mic" : "waveform").foregroundStyle(voice.state == .off ? .white : .black)
                            .frame(width: 30, height: 30).background(voice.state == .off ? .clear : theme.accent, in: .circle).contentShape(.circle)
                    }
                    .help("Talk; the words are recognized on this Mac").accessibilityLabel(voice.state == .off ? "Talk" : "Finish talking")
                    if stoppable {  // a click stops, holding it asks
                        Menu {
                            Button(store.isPaused ? "Continue" : "Pause") { store.pause(store.threadID, !store.isPaused) }
                            Button("Stop") { store.stop() }
                        } label: {
                            Image(systemName: store.isPaused ? "play.fill" : "stop.fill").fontWeight(.bold).foregroundStyle(.black).frame(width: 30, height: 30).background(theme.accent, in: .circle).contentShape(.circle)
                        } primaryAction: { if store.isPaused { store.pause(store.threadID, false) } else { store.stop() } }
                        .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(store.isPaused ? "Continue" : "Stop").help(store.isPaused ? "Continue. Hold for more." : "Stop. Hold it to pause.")
                    } else { Button { if talks { sharedTalk.start(store) } else { submit() } } label: {
                        if loading { OnyxSpinner(size: 18).foregroundStyle(.secondary).frame(width: 30, height: 30) } else {
                            Image(systemName: talks ? "waveform" : "arrow.up").fontWeight(.bold).foregroundStyle(.black).frame(width: 30, height: 30)
                                .background(hasContent || talks ? theme.accent : Color(hex: 0x4A4A4C), in: .circle)
                        }
                    }
                    .disabled(loading || !hasContent && !talks || store.uploading > 0).accessibilityLabel(loading ? "Loading the model" : talks ? "Talk hands-free" : store.working && !store.showImages ? "Add to the reply" : "Send")
                    .help(talks ? "Talk hands-free: it listens, answers aloud and listens again" : store.working && !store.showImages ? "The AI takes it into what it is doing. Command-Return keeps it until the reply is done." : "Send")
                    }
                }
                .buttonStyle(.plain).padding(7)
            }
            .background(Color.raised, in: .rect(cornerRadius: 20))
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { if let urls = try? $0.get() { store.add(urls) } }
        .onPasteCommand(of: [.fileURL, .image]) { _ in paste() }
        .onAppear { typing = true }  
        .onChange(of: store.threadID) { typing = true }
        .onChange(of: store.more.asked) { typing = true }
        .onChange(of: store.editing?.item.id) { _, now in if now != nil { typing = true } }
        .onExitCommand { if store.editing != nil { store.cancelEdit() } }
        .animation(.snappy(duration: 0.25), value: store.typing.shown)
        .animation(.snappy(duration: 0.25), value: store.quickShown)
        .task(id: typing && store.draft.isEmpty && !store.working ? store.threadID ?? "" : nil) { await store.waitForWords(typing && store.draft.isEmpty && !store.working) }
        .onChange(of: voice.state) { _, now in if now == .listening { typing = true } }  // only a box that is being written in can scroll
        .onChange(of: store.draft) { old, new in
            if voice.state != .off { MessageBox.shared.follow() }
            if voice.state == .off, let text = store.pastes.settle(old, new) { store.draft = text }
        }
    }

    private func submit(later: Bool = false) {
        guard hasContent, store.uploading == 0 else { return }
        voice.stop()
        store.submit(later: later)
    }

    private func paste() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { store.add(urls) }
        else if let image = NSImage(pasteboard: board) { store.addPicture(image.inPixels) }
    }

    private var listening: some View {
        HStack(spacing: 12) {
            Wave(levels: voice.levels, color: theme.accent, height: 18)
            Text(timerInterval: voice.started...voice.started.addingTimeInterval(8 * 3600), countsDown: false).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { voice.discard() }
        }
        .padding(.horizontal, 14).padding(.top, 10)
    }

    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.attachments) { attachment in
                    Button { withAnimation(.snappy) { store.attachments.removeAll { $0.id == attachment.id } } } label: {
                        HStack(spacing: 7) {
                            if attachment.isPicture { AttachedPicture(image: attachment.thumbnail, going: attachment.going, size: 34) }
                            else { if attachment.going { OnyxSpinner(size: 16) } else { Image(systemName: "doc") }; Text(attachment.label).lineLimit(1).frame(maxWidth: 190) }
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, attachment.isPicture ? 5 : 10).frame(height: 42).background(Color(hex: 0x2C2C2E), in: .rect(cornerRadius: 11))
                    }
                    .buttonStyle(PressStyle()).help("Remove").accessibilityLabel("Remove " + attachment.label)
                }
                if store.uploading > 0 { OnyxSpinner(size: 20).frame(width: 40) }
            }
            .padding(.horizontal, 10).padding(.top, 10)
        }
    }

    /// Made on this Mac. A click puts one into the message box, so that you can still change it.
    private var replies: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.typing.replies, id: \.self) { reply in
                    Button { store.draft = reply; typing = true } label: {
                        Text(reply).lineLimit(1).padding(.horizontal, 13).frame(height: 30).overlay { Capsule().strokeBorder(Color.line) }.contentShape(.capsule)
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
    }

    private var commands: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(store.suggestions, id: \.name) { command in
                    Button {
                        store.draft = "/" + command.name
                        if command.name == "rename" { store.draft += " " } else { store.submit() }
                    } label: {
                        HStack(spacing: 10) {
                            Text("/" + command.name).fontWeight(.medium)
                            Text(command.about).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).frame(height: 30).contentShape(.rect)
                    }
                    .buttonStyle(.plain).hoverRow()
                }
            }
            .padding(5)
        }
        .frame(maxHeight: min(250, CGFloat(store.suggestions.count) * 30 + 10))
        .background(Color.raised, in: .rect(cornerRadius: 14))
    }

}
