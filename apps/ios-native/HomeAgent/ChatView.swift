// One chat: header, messages, approvals.
import QuickLook
import SwiftUI

struct ChatView: View {
    var width: CGFloat = 0  // of the chat with what is beside it
    /// Room for the browser next to the chat instead of over it.
    private var beside: Bool { width >= 820 }
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var end = ChatEnd()
    @State private var wasAway = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        HStack(spacing: 0) {
            chat.frame(maxWidth: .infinity)
            if beside, store.browsing, let id = store.threadID {
                Rectangle().fill(Color.line).frame(width: 1).ignoresSafeArea()
                PhoneBrowser(thread: id).id(id).frame(width: width * 0.52).transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy(duration: 0.3), value: beside && store.browsing)
        .sheet(isPresented: Binding { store.browsing && !beside } set: { if !beside { store.browsing = $0 } }) {
            if let id = store.threadID { PhoneBrowser(thread: id).id(id).presentationSizing(.page) }
        }
        .background(Color.black.ignoresSafeArea())
        .modifier(MoreSheets(more: store.more))
        // not at the list: another chat, or another version of a message, takes the list off the screen before it could notice
        .onChange(of: store.threadID, initial: true) { _, now in end.begin(now ?? "", $position) }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if store.showImages { ImagesView().transition(.opacity) } else if store.items.isEmpty, store.more.study == nil, store.outgoingHere.isEmpty {
                    if store.loadingChat { Orb(size: 130, color: theme.accent).transition(.opacity) } else { Welcome(mode: store.temporary || store.newModel != "coding" ? "chat" : "coding").column(680).transition(.opacity) }
                } else {
                    // only the fade is animated: a list that is measured for the first time inside an animation can end beyond its last words
                    messages.transaction(value: store.items.isEmpty) { $0.animation = nil }.transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.22), value: store.items.isEmpty)
            .animation(.easeOut(duration: 0.22), value: store.showImages)
            footer
        }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 4) {
            Button { store.toggleList() } label: {
                Image(systemName: store.wide ? "sidebar.left" : "line.3.horizontal.decrease").font(.title3).frame(width: 42, height: 42)
                    .overlay(alignment: .topTrailing) {
                        if store.otherUnread { Circle().fill(.white).frame(width: 8, height: 8).offset(x: -4, y: 8).transition(.scale) }
                    }
            }
            .accessibilityLabel("Chats")
            Menu {
                Picker("Model", selection: Binding { store.showImages ? "images" : store.model ?? "" } set: { store.choose($0) }) {
                    ForEach(store.models) { Text($0.label).tag($0.id) }
                    Label("Images (FLUX.2)", systemImage: "photo").tag("images")
                }
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Text(store.showImages ? "Images" : store.modelLabel).font(.headline)
                        if store.switching != nil { OnyxSpinner(size: 14) }
                        else { Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                    }
                    ChatTitle(name: store.showImages ? "FLUX.2 on your PC" : store.title, began: store.showImages ? nil : store.titleBegan[store.threadID ?? ""]).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(.rect)
            }
            .disabled(store.switching != nil)
            Spacer(minLength: 6)
            if store.showImages {
                Menu {
                    Picker("Shape", selection: Binding { store.shape } set: { store.shape = $0 }) {
                        Label("Square", systemImage: "square").tag("square")
                        Label("Portrait", systemImage: "rectangle.portrait").tag("portrait")
                        Label("Landscape", systemImage: "rectangle").tag("landscape")
                    }
                } label: {
                    Label(store.shape.capitalized, systemImage: store.shape == "square" ? "square" : store.shape == "portrait" ? "rectangle.portrait" : "rectangle")
                        .font(.subheadline).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 30).background(Color.raised, in: .capsule)
                }
                .accessibilityLabel("Shape")
            } else {
            BrowserButton()
            Menu {
                Picker("Access", selection: Binding { store.fullAccess } set: { store.setAccess(full: $0) }) {
                    Label("Folder", systemImage: "folder").tag(false)
                    Label("Full PC", systemImage: "desktopcomputer").tag(true)
                }
            } label: {
                Text(store.fullAccess ? "Full PC" : "Folder").font(.subheadline.weight(store.fullAccess ? .semibold : .regular))
                    .foregroundStyle(store.fullAccess ? .black : .white)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(store.fullAccess ? Color.warn : .raised, in: .capsule)
            }
            .accessibilityLabel("Access")
            }
            if !store.showImages, store.temporary || (store.items.isEmpty && !store.loadingChat) { TemporaryButton(size: 34).transition(.scale.combined(with: .opacity)) }
            Button { store.panel = .stats } label: {
                ZStack {
                    Circle().stroke(Color.line, lineWidth: 2.5)
                    Circle().trim(from: 0, to: max(0.02, store.usage?.fraction ?? 0)).stroke(theme.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: 19, height: 19).frame(width: 38, height: 42).contentShape(.rect)
            }
            .accessibilityLabel("Stats")
            if !store.listShown {  // the open chat list has its own
                Button { store.startNew() } label: { Image(systemName: "square.and.pencil").font(.title3).frame(width: 40, height: 42) }
                    .contextMenu { ForEach(store.homes) { computer in Button("On " + computer.name, systemImage: computer.icon) { store.chooseFolder(on: computer.id) } } }
                    .accessibilityLabel("New chat")
                    .transition(.opacity)
            }
        }
        .buttonStyle(PressStyle())
        .tint(.white)
        .padding(.horizontal, 8)
        .containerCornerOffset(.leading, sizeToFit: true)  // beside the window buttons of an iPad
        .frame(height: 50)
    }

    // MARK: messages

    private func row(_ item: Item, _ ends: [String: TurnCard]) -> some View {
        ItemView(item: item, live: store.working && (item.running || item.id == store.items.last?.id), notes: store.notes(under: item), card: ends[item.id]).equatable().modifier(Arrival(at: store.timeline.came[item.id]))
    }

    private var messages: some View {
        let ends = store.more.ends(store.items)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if store.timeline.reserve.isEmpty && store.timeline.cursor != nil {
                    OnyxSpinner(size: 26).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                ForEach(store.items) { row($0, ends) }
                if let study = store.more.study { StudyBox(study: study) { store.more.asked += 1 } }
                if let card = store.more.live { TurnCardView(card: card, live: true).transition(.opacity) }
                OutgoingRows()
                if store.working {
                    if let remote = store.remote {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("On " + (store.devices.first { $0.id == remote.device }?.name ?? "another computer"), systemImage: "desktopcomputer").font(.subheadline)
                                Spacer()
                                Button("Stop control") { store.send(["op": "deviceStop", "device": remote.device]) }.font(.subheadline)
                            }
                            Text(remote.text.split(separator: "\n").suffix(5).joined(separator: "\n")).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        .padding(12).background(Color.panel, in: .rect(cornerRadius: 12))
                    }
                }
                // always the last line of a chat: what it is doing, and what it thinks
                WorkingRow(on: store.working, words: store.spark.words, known: store.isPaused ? "Paused" : store.doing, thought: store.isPaused ? "" : store.thinking).foregroundStyle(theme.accent)
            }
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 6).column()
            .background { PlaceKeeper { (store.grownUp, end.following) } }
        }
        .follows(end, $position, chat: store.threadID ?? "", growingUp: store.growingUp) { store.backAtBottom() }
        .onChange(of: store.sentCount) { end.follow(); position.scrollTo(edge: .bottom) }
        .onChange(of: store.caughtUp) { if end.following { end.renew($position) { store.toEnd() } } }
        .onChange(of: phase) { old, now in
            if old == .active { end.leave() }
            if now == .background { wasAway = true }
            if now == .active, wasAway { wasAway = false; end.renew($position) { store.toEnd() } }
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Int.self) { $0.contentSize.height > $0.containerSize.height ? Int(min($0.contentOffset.y, 2600) / 100) : 26 } action: { _, place in
            end.top = place < 26
            if end.top { store.showEarlier() }
        }
        .onChange(of: store.growingUp) { _, growing in if !growing, end.top { store.showEarlier() } }
        .onChange(of: store.items.count) { if end.following, !store.growingUp { store.backAtBottom() } }
        .id("\(store.threadID ?? "") \(end.jumps)")
        .overlay(alignment: .bottom) { Group {
            if end.away {
                Button { Task { await end.go($position) { store.toEnd() } } } label: {
                    Image(systemName: "arrow.down").font(.subheadline.weight(.semibold)).frame(width: 38, height: 38)
                        .background(Color.raised, in: .circle).overlay { Circle().strokeBorder(Color.line) }
                }
                .buttonStyle(PressStyle())
                .padding(.bottom, 10)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                .accessibilityLabel("Scroll to latest")
            }
        }.animation(.snappy(duration: 0.25), value: end.away) }
    }

    // MARK: approvals, notices and the message box

    private var footer: some View {
        VStack(spacing: 8) {
            if !store.showImages, let ask = store.asks.first {
                AskCard(ask: ask, change: store.items.last { $0.id == ask.itemID }, more: store.asks.count - 1)
                    .id(ask.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !store.showImages, let id = store.threadID, let page = store.pages[id] {
                Button { store.browsing = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "globe")
                        Text(page.doing.isEmpty ? page.title.isEmpty ? "Onyx has a page open" : page.title : page.doing).lineLimit(1)
                        Spacer(minLength: 6)
                        Text("Watch").fontWeight(.semibold)
                    }
                    .font(.subheadline).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 38).background(Color.raised, in: .capsule)
                }
                .buttonStyle(PressStyle()).transition(.move(edge: .bottom).combined(with: .opacity)).accessibilityLabel("Watch the browser")
            }
            if store.vault.fill != nil {
                VaultCardBox(vault: store.vault).padding(16).background(Color.raised, in: .rect(cornerRadius: 24))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            PowerCard()
            if store.power == nil && store.unreachable || !store.notice.isEmpty {
                Text(store.power == nil && store.unreachable ? "Reconnecting to your PC…" : store.notice)
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture { store.notice = "" }
                    .transition(.opacity)
            }
            if let saved = store.saved, !store.showImages {
                Label(saved, systemImage: "lock").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Color.raised, in: .rect(cornerRadius: 20))
            } else { if !store.showImages { MoreChips() }; Composer() }
        }
        .sheet(isPresented: Binding { store.outputFile != nil } set: { if !$0 { store.outputFile = nil } }) { if let file = store.outputFile { OutputPage(file: file) } }
        .padding(.horizontal, 10).padding(.bottom, 8).column()
        .animation(.snappy, value: store.notice)
        .animation(.snappy, value: store.unreachable)
        .animation(.snappy, value: store.more.undone)
        .animation(.snappy, value: store.vault.fill?.ask)
    }
}

/// Opens the browser of this chat. White and pulsing while the AI is using it.
struct BrowserButton: View {
    @Environment(Store.self) private var store
    private var used: Bool { store.threadID.map { store.pages[$0] != nil || store.surfing[$0] != nil } ?? false }

    var body: some View {
        Button { store.browsing = true } label: {
            Image(systemName: "globe").font(.system(size: 15, weight: .medium)).foregroundStyle(used ? .black : .white)
                .symbolEffect(.pulse, isActive: used)
                .frame(width: 30, height: 30).background(used ? Color.white : .raised, in: .circle).contentShape(.circle)
        }
        .disabled(store.threadID == nil).accessibilityLabel(used ? "Browser, in use" : "Browser")
    }
}

struct ItemView: View, Equatable {
    let item: Item
    let live: Bool
    var notes: [Remembered] = []  // saved to memory because of this message
    var card: TurnCard?           // plan, helpers and files of the turn that ends here
    @Environment(\.theme) private var theme
    @State private var expanded = false

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.live == b.live && a.notes == b.notes && a.card == b.card }

    var body: some View {
        if let card {
            VStack(alignment: .leading, spacing: 14) { content; TurnCardView(card: card) }
        } else { content }
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .user(let parts):
            VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array((parts.filter { !$0.isText } + parts.filter(\.isText)).enumerated()), id: \.offset) { _, part in  // the pictures above the words, as while it was sent
                    switch part {
                    case .media(let media): MediaTile(media: media)
                    case .skill(let name): Label(name == "deep-research" ? "Deep research" : name, systemImage: "sparkles").font(.footnote).foregroundStyle(.secondary)
                    case .picture: Label("Picture", systemImage: "photo").font(.subheadline).bubble(theme.bubble)
                    case .text(let text):
                        ForEach(Array(Pastes.parts(text).enumerated()), id: \.offset) { _, part in
                            switch part {
                            case .typed(let words): Text(words).bubble(theme.bubble)
                            case .pasted(let long): Pasted(text: long, color: theme.bubble)
                            }
                        }
                    }
                }
                if let versions = item.versions, !item.later { VersionSwitch(versions: versions) }
            }
            .contentShape(.rect)
            .contextMenu { userActions(parts) }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 54)
            ForEach(notes) { RememberedLine(note: $0).transition(.opacity) }
            }
        case .agent(let text):
            VStack(alignment: .leading, spacing: 8) {
                MarkdownView(text: text).equatable()
                if !live && !text.isEmpty { CopyButton(text: text).font(.footnote).padding(.leading, -4) }
            }
        case let .tool(icon, title, _) where icon == Parser.compacted:
            HStack(spacing: 10) {
                Rectangle().fill(Color.line).frame(height: 1)
                Text(title).font(.caption).foregroundStyle(.secondary).fixedSize()
                Rectangle().fill(Color.line).frame(height: 1)
            }
        case let .tool(icon, title, detail):
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(.snappy(duration: 0.28)) { expanded.toggle() } } label: {
                    HStack(spacing: 8) {
                        if live, item.running { OnyxSpinner(size: 15).frame(width: 18).transition(.opacity) } else { Image(systemName: icon).frame(width: 18) }
                        Text(title).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(expanded ? 90 : 0))
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline).foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if expanded {
                    Text(detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Color.panel, in: .rect(cornerRadius: 12))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    if item.cut { Button("Show all of the output") { sharedStore.askOutput(item.id) }.font(.footnote) }
                }
                if !item.found.isEmpty { FoundRow(found: item.found) }
                ForEach(item.media) { MediaTile(media: $0) }
            }
            .clipped()
        }
    }

    @ViewBuilder private func userActions(_ parts: [Item.Part]) -> some View {
        if item.turn != nil, !item.later, sharedStore.pins != nil {
            Button(sharedStore.working ? "Stop and edit" : "Edit", systemImage: "pencil") { sharedStore.beginEdit(item) }
        }
        let text = parts.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n\n")
        if !text.isEmpty { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = Pastes.plain(text) } }
    }
}

extension View {
    func bubble(_ color: Color) -> some View { padding(.horizontal, 16).padding(.vertical, 10).background(color, in: .rect(cornerRadius: 20)) }
}

struct AskCard: View {
    let ask: Ask
    let change: Item?
    let more: Int
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        Group { if ask.isQuestion { QuestionCard(ask: ask) } else { approval } }
            .padding(16)
            .background(Color.raised, in: .rect(cornerRadius: 24))
            .sensoryFeedback(.warning, trigger: ask.id, condition: { _, _ in true })
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Allow this?").font(.headline)
                Spacer()
                if more > 0 { Text("\(more) more").font(.caption).foregroundStyle(.secondary) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ask.what).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                    if ask.isFileChange, let change, case let .tool(_, _, detail) = change.kind {
                        Text(detail).font(.system(size: 12, design: .monospaced))
                    }
                    ForEach(Array(ask.notes.enumerated()), id: \.offset) { _, note in Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 210)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { store.answer(ask, ok: false) } label: { Text("Deny").frame(maxWidth: .infinity).frame(height: 44).background(Color(hex: 0x2C2C2E), in: .capsule) }
                Button { store.answer(ask, ok: true) } label: {
                    Text("Approve once").fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 44)
                        .background(theme.accent, in: .capsule).foregroundStyle(.black)
                }
            }
            .buttonStyle(PressStyle())
        }
    }
}
