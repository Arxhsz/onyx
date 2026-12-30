// The message box: + menu, slash commands, attachments, voice.
import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @FocusState private var typing: Bool
    @State private var pickPhotos = false
    @State private var pickFiles = false
    @State private var showCamera = false
    @State private var chosen: [PhotosPickerItem] = []
    @AppStorage(Typing.key) private var help = true
    private var code: Bool { Typing.looksLikeCode(store.draft) }
    private let voice = sharedVoice

    private var stoppable: Bool { store.working && !store.showImages && !hasContent }
    /// The empty box offers to talk instead of sending nothing.
    private var talks: Bool { !hasContent && !store.working && !store.showImages && voice.state == .off && store.uploading == 0 && store.threadID != nil && store.editing == nil }
    private var loading: Bool { store.loadingModel != nil && !stoppable }
    private var hasContent: Bool { !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.attachments.isEmpty }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 8) {
            if store.quickShown, voice.state == .off { QuickAnswers().transition(.move(edge: .bottom).combined(with: .opacity)) }
            else if store.typing.shown, store.draft.isEmpty, !store.working, !store.showImages, voice.state == .off { replies.transition(.move(edge: .bottom).combined(with: .opacity)) }
            if !store.showImages, store.waitingLine != nil { WaitingLine().transition(.move(edge: .bottom).combined(with: .opacity)) }
            if !store.suggestions.isEmpty { commands.transition(.move(edge: .bottom).combined(with: .opacity)) }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Photos", systemImage: "photo.on.rectangle") { pickPhotos = true }
                    if CameraPage.available {
                        Button("Camera", systemImage: "camera") { voice.stop(); showCamera = true }
                    }
                    Button("Files", systemImage: "folder") { pickFiles = true }
                    Button("Library", systemImage: "square.stack") { store.panel = .library }
                    if store.threadID != nil { Button("Browser", systemImage: "globe") { store.browsing = true } }
                    Button("Find pictures", systemImage: "sparkle.magnifyingglass") { store.panel = .pictures }
                    if !store.showImages {
                        Divider()
                        Button("Deep research", systemImage: "binoculars") { withAnimation(.snappy) { store.more.research = true }; typing = true }
                        Button("Use a skill", systemImage: "sparkles") { store.panel = .skills }
                        Button("Talk hands-free", systemImage: "waveform") { sharedTalk.start(store) }
                    }
                    if store.devices.contains(where: { $0.control != "off" }) { Button("Onyx Reflex", systemImage: "cursorarrow.motionlines") { sharedReflex.begin(store) } }
                } label: {
                    Image(systemName: "plus").font(.title3.weight(.medium)).frame(width: 46, height: 46).background(Color.raised, in: .circle)
                }
                .tint(.white)
                .accessibilityLabel("Attach")
                field
            }
        }
        .animation(.snappy(duration: 0.25), value: store.suggestions.map(\.name))
        .animation(.snappy(duration: 0.25), value: store.typing.shown)
        .animation(.snappy(duration: 0.25), value: store.quickShown)
        .task(id: typing && store.draft.isEmpty && !store.working ? store.threadID ?? "" : nil) { await store.waitForWords(typing && store.draft.isEmpty && !store.working) }
        .onChange(of: store.more.asked) { typing = true }
        .onChange(of: store.editing?.item.id) { _, now in if now != nil { typing = true } }
        .photosPicker(isPresented: $pickPhotos, selection: $chosen, maxSelectionCount: 4, matching: .any(of: [.images, .videos]))
        .onChange(of: chosen) { _, items in
            guard !items.isEmpty else { return }
            chosen = []
            Task {
                for item in items {
                    if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                        if let film = try? await item.loadTransferable(type: Film.self) { await store.addFile(film.url); try? FileManager.default.removeItem(at: film.url) }
                        else { store.notice = "Could not open that video." }
                    } else { store.addPicture { try? await item.loadTransferable(type: Data.self) } }
                }
            }
        }
        .fileImporter(isPresented: $pickFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard let urls = try? result.get() else { return }
            Task { for url in urls { await store.addFile(url) } }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPage { image in store.addPicture(image) } film: { url in
                Task { await store.addFile(url); try? FileManager.default.removeItem(at: url) }
            }
        }
        .onChange(of: store.draft) { old, new in
            if voice.state != .off { MessageBox.shared.follow() }
            if voice.state == .off, let text = store.pastes.settle(old, new) { store.draft = text }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: store.working) { was, now in !was && now }
        .sensoryFeedback(.success, trigger: store.working) { was, now in was && !now }  // the reply is there
    }

    private var field: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 0) {
            if store.editing != nil { EditingLine().transition(.move(edge: .bottom).combined(with: .opacity)) }
            if voice.state == .listening { listening.transition(.move(edge: .bottom).combined(with: .opacity)) }
            if !store.attachments.isEmpty || store.uploading > 0 { attachments }
            HStack(alignment: .bottom, spacing: 2) {
                TextField(voice.state == .listening ? "Listening…" : store.loadingModel ?? (store.showImages ? "Describe a picture" : store.more.study?.state == "ready" ? "Change the plan" : "Ask anything"), text: $store.draft, axis: .vertical)
                    .onKeyPress(keys: [.return], phases: .down) { key in  // a real keyboard: Return sends, with Shift it is a new line
                        guard key.modifiers.isDisjoint(with: [.shift, .option]), hasContent, !loading, store.uploading == 0 else { return .ignored }
                        voice.stop(); store.submit()
                        return .handled
                    }
                    .background(BoxFinder())
                    .lineLimit(1...8).focused($typing).padding(.leading, 16).padding(.vertical, 12)
                    .autocorrectionDisabled(!help || code)
                    .textInputAutocapitalization(code ? .never : .sentences)
                    .opacity(store.loadingModel == nil ? 1 : 0.55)
                ThinkMenu().tint(.white).padding(.bottom, 6)
                Button { toggleVoice() } label: {
                    Image(systemName: voice.state == .off ? "mic" : "waveform").font(.body.weight(.medium))
                        .symbolEffect(.variableColor.iterative, isActive: voice.state != .off)
                        .foregroundStyle(voice.state == .off ? .white : .black)
                        .frame(width: 34, height: 34).background(voice.state == .off ? .clear : theme.accent, in: .circle)
                }
                .padding(.bottom, 6)
                .accessibilityLabel(voice.state == .off ? "Talk" : "Finish talking")
                Button { if stoppable { if store.isPaused { store.pause(store.threadID, false) } else { store.stop() } } else if talks { sharedTalk.start(store) } else { voice.stop(); store.submit() } } label: {
                    if loading { OnyxSpinner(size: 20).foregroundStyle(.secondary).frame(width: 34, height: 34) } else {
                        Image(systemName: stoppable ? store.isPaused ? "play.fill" : "stop.fill" : talks ? "waveform" : "arrow.up").font(.body.weight(.bold))
                            .contentTransition(.symbolEffect(.replace)).foregroundStyle(.black).frame(width: 34, height: 34)
                            .background(hasContent || stoppable || talks ? theme.accent : Color(hex: 0x4A4A4C), in: .circle)
                    }
                }
                .disabled(loading || !hasContent && !stoppable && !talks || store.uploading > 0)
                .padding(6)
                .accessibilityLabel(loading ? "Loading the model" : stoppable ? store.isPaused ? "Continue" : "Stop" : talks ? "Talk hands-free" : adds ? "Add to the reply" : "Send")
                .contextMenu {
                    if stoppable {  // a tap stops, holding it asks
                        Button(store.isPaused ? "Continue" : "Pause", systemImage: store.isPaused ? "play" : "pause") { store.pause(store.threadID, !store.isPaused) }
                        Button("Stop", systemImage: "stop", role: .destructive) { store.stop() }
                    } else if adds, hasContent {
                        Button("Add to the reply", systemImage: "arrow.turn.down.right") { voice.stop(); store.submit() }
                        Button("Send when the reply is done", systemImage: "clock") { voice.stop(); store.submit(later: true) }
                    }
                }
            }
            .buttonStyle(PressStyle())
        }
        .background(Color.raised, in: .rect(cornerRadius: 23))
        .animation(.snappy(duration: 0.2), value: hasContent)
        .animation(.easeOut(duration: 0.25), value: loading)
    }

    private var adds: Bool { store.working && !store.showImages }

    private var listening: some View {
        HStack(spacing: 12) {
            Wave(levels: voice.levels, color: theme.accent, height: 22)
            Text(timerInterval: voice.started...voice.started.addingTimeInterval(8 * 3600), countsDown: false).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { voice.discard() }
        }
        .font(.subheadline).padding(.horizontal, 16).padding(.top, 12)
    }

    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.attachments) { attachment in
                    Button { withAnimation(.snappy) { store.attachments.removeAll { $0.id == attachment.id } } } label: {
                        HStack(spacing: 8) {
                            if attachment.isPicture { AttachedPicture(image: attachment.thumbnail, going: attachment.going, size: 40) }
                            else { if attachment.going { OnyxSpinner(size: 16) } else { Image(systemName: "doc") }; Text(attachment.label).lineLimit(1).frame(maxWidth: 170) }
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .font(.footnote).padding(.horizontal, attachment.isPicture ? 5 : 10).frame(height: attachment.isPicture ? 50 : 36)
                        .background(Color(hex: 0x2C2C2E), in: .rect(cornerRadius: 13))
                    }
                    .buttonStyle(PressStyle())
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                    .accessibilityLabel("Remove " + attachment.label)
                }
                if store.uploading > 0 { OnyxSpinner().frame(width: 44, height: 44) }
            }
            .padding(.horizontal, 12).padding(.top, 10)
        }
    }

    /// Tapping one puts it into the message box, so that you can still change it.
    private var replies: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.typing.replies, id: \.self) { reply in
                    Button { store.draft = reply; typing = true } label: {
                        Text(reply).font(.subheadline).lineLimit(1).padding(.horizontal, 14).frame(height: 38).overlay { Capsule().strokeBorder(Color.line) }.contentShape(.capsule)
                    }
                    .buttonStyle(PressStyle()).accessibilityHint("Puts this into the message box")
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
                            Text(command.about).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).frame(height: 42).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: min(270, CGFloat(store.suggestions.count) * 42 + 12))
        .background(Color.raised, in: .rect(cornerRadius: 20))
    }

    private func toggleVoice() {
        Task { if voice.state == .off { await voice.start(store) } else { await voice.finish() } }
    }
}

/// A video from the photo library, as a file.
struct Film: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let place = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString.prefix(8) + "-" + received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: place)
            return Film(url: place)
        }
    }
}
