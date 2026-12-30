// Images, Library and every chat, whichever computer it lives on.
import SwiftUI

struct Sidebar: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var search = ""
    @State private var renaming: Chat?
    @State private var newName = ""
    @State private var archiving: Chat?
    @State private var deleting: Chat?
    private var selecting: Bool { store.selecting.on }

    private var groups: [(name: String, chats: [Chat])] {
        let want = search.trimmingCharacters(in: .whitespaces)
        let pinned = store.pins?.chats ?? []
        let shown = (want.isEmpty ? store.chats.filter { pinned.contains($0.id) || store.projects.of($0.id) == nil }
                     : store.matching { ($0.name + " " + $0.folder + " " + (store.hub.homes[$0.id]?.name ?? "")).localizedCaseInsensitiveContains(want) })
            .sorted { $0.updated > $1.updated }
        let calendar = Calendar.current, week = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: .now))!
        let pins = store.pins?.chats ?? []
        let names = ["Active", "Pinned", "Today", "Yesterday", "Previous 7 days", "Older"]
        let sorted = Dictionary(grouping: shown) { chat in
            store.busy.contains(chat.id) || store.waiting.contains(chat.id) ? 0 : pins.contains(chat.id) ? 1 : calendar.isDateInToday(chat.updated) ? 2
                : calendar.isDateInYesterday(chat.updated) ? 3 : chat.updated >= week ? 4 : 5
        }
        return names.enumerated().compactMap { index, name in sorted[index].map { chats in (name, index == 1 ? chats.sorted { pins.firstIndex(of: $0.id) ?? 0 < pins.firstIndex(of: $1.id) ?? 0 } : chats) } }
    }

    /// The chats as the list shows them, from top to bottom.
    private var order: [String] {
        let open = search.isEmpty ? (store.projects.all ?? []).filter { store.projects.open.contains($0.id) }.flatMap(store.projects.chats).map(\.id) : []
        return open + groups.flatMap(\.chats).map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 11).frame(height: 30).background(Color.raised, in: .capsule)
                Button(selecting ? "Done" : "Select") { selecting ? store.selecting.stop() : store.selecting.start() }
                    .font(.callout.weight(selecting ? .semibold : .regular)).foregroundStyle(selecting ? .primary : .secondary).frame(minWidth: 46, minHeight: 30).contentShape(.rect)
                    .help("Select several chats. Command-click a chat does it too.")
            }
            .padding(.leading, 12).padding(.trailing, 8).padding(.top, 12).padding(.bottom, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    Button { store.showImages = false; store.newChat(in: nil) } label: { line("New chat", "square.and.pencil") }.hoverRow().help("New chat (\u{2318}N)")
                    Button { store.choose("images") } label: {
                        line("Images", "photo.on.rectangle.angled", store.pictures.first { $0.percent != nil }?.percent.map { "\($0)%" })
                    }
                    .hoverRow(store.showImages && store.panel != .library).help("Draw pictures on your PC")
                    Button { store.panel = .library } label: { line("Library", "square.stack") }.hoverRow(store.panel == .library).help("All pictures and files (\u{2318}L)")
                    Button { store.panel = .schedule } label: { line("Scheduled", "clock") }.hoverRow().help("Tasks the AI does by itself")
                    if search.isEmpty { ProjectRows { row($0) } }
                    ForEach(groups, id: \.name) { group in
                        Text(group.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 14).padding(.bottom, 3)
                        ForEach(group.chats) { row($0) }
                    }
                    Color.clear.frame(height: 1).id(store.chats.count).onAppear { store.moreChats() }
                }
                .padding(.horizontal, 8).padding(.bottom, 10)
                .animation(.snappy(duration: 0.25), value: groups.flatMap { [$0.name] + $0.chats.map(\.id) })
            }

            if selecting { SelectBar(order: order) } else {
                Button { store.panel = .settings } label: { line("Settings", "gearshape", trouble) }.hoverRow().help("Settings (\u{2318},)").padding(8)
                    .overlay(alignment: .top) { Rectangle().fill(Color.line).frame(height: 1) }
            }
        }
        .buttonStyle(.plain)
        .background(Color.panel.ignoresSafeArea())
        .onChange(of: search) { _, words in store.search(words) }
        .onExitCommand { if selecting { store.selecting.stop() } }
        .selectionProblems(store.selecting)
        .alert("Rename chat", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { chat in
            TextField("Name", text: $newName)
            Button("Save") { store.send(["op": "rename", "threadId": chat.id, "name": newName]) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Archive this chat?", isPresented: Binding { archiving != nil } set: { if !$0 { archiving = nil } }, presenting: archiving) { chat in
            Button("Archive") { store.send(["op": "archive", "threadId": chat.id]) }
        } message: { _ in Text("It leaves the list but is not deleted.") }
        .confirmationDialog("Delete \"\(deleting?.name ?? "")\"?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { chat in
            Button("Delete", role: .destructive) { store.delete(chat.id) }
        } message: { _ in Text("This cannot be undone. Older versions of its messages go with it. Archive keeps a chat.") }
    }

    private var trouble: String? { if case .failed = sharedAgent.state { "Needs a look" } else { nil } }

    private func line(_ name: String, _ icon: String, _ note: String? = nil) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).frame(width: 18)
            Text(name)
            Spacer()
            if let note { Text(note).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 10).frame(height: 32).contentShape(.rect)
    }

    private func row(_ chat: Chat) -> some View {
        let current = chat.id == store.threadID && !store.showImages && store.panel != .library, home = store.hub.homes[chat.id]
        let ticked = store.selecting.chats.contains(chat.id)
        return Button { press(chat.id) } label: {
            HStack(spacing: 8) {
                if selecting { Tick(on: ticked) }
                VStack(alignment: .leading, spacing: 1) {
                    ChatTitle(name: chat.name, began: store.titleBegan[chat.id]).lineLimit(1)
                    HStack(spacing: 4) {
                        if store.leaving[chat.id] != nil { Text("Deleting…") }
                        else if store.waiting.contains(chat.id) { Text("Needs approval").foregroundStyle(Color.warn) }
                        if let home {
                            Text((home.id == Hub.deviceID ? "This Mac" : home.name) + (home.online ? "" : ", offline"))
                        }
                        Text(search.isEmpty ? chat.folder : chat.found ?? chat.folder)
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if store.pins?.chats.contains(chat.id) == true { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                if store.more.first.contains(chat.id) { Image(systemName: "arrow.up.circle.fill").font(.caption).foregroundStyle(theme.accent).help("Priority") }
                if store.surfing[chat.id] != nil { Image(systemName: "globe").font(.caption).foregroundStyle(.secondary).help("Uses the browser") }
                if store.busy.contains(chat.id), store.paused.contains(chat.id) { Image(systemName: "pause.fill").font(.caption).foregroundStyle(.secondary).help("Paused") }
                else if store.busy.contains(chat.id) { OnyxSpinner(size: 15) }
                else if store.unread.contains(chat.id) && !current { Circle().fill(.white).frame(width: 7, height: 7).accessibilityLabel("New reply") }
            }
            .padding(.horizontal, 10).padding(.vertical, 6).contentShape(.rect)  // the whole row, not only its words
        }
        .hoverRow(selecting ? ticked : current)
        .help(chat.name + "\n" + chat.folder)
        .modifier(Leaving(on: store.leaving[chat.id] != nil))
        .contextMenu { options(chat) }
    }

    /// Command-click selects, as in the Finder.
    private func press(_ id: String) {
        if selecting { store.selecting.toggle(chat: id) }
        else if NSEvent.modifierFlags.contains(.command) { store.selecting.start(with: id) }
        else { store.open(id) }
    }

    @ViewBuilder private func options(_ chat: Chat) -> some View {
        Button("Select") { store.selecting.start(with: chat.id) }
        if let pins = store.pins {
            let on = pins.chats.contains(chat.id)
            Button(on ? "Unpin" : "Pin") { store.pin("chat", chat.id, !on) }
        }
        Button(store.more.first.contains(chat.id) ? "Remove Priority" : "Make Priority") { store.putFirst(chat.id, !store.more.first.contains(chat.id)) }
        Button("Rename") { newName = chat.name; renaming = chat }
        if store.projects.all != nil, (store.hub.homes[chat.id]?.id ?? "pc") == "pc" { Button("Project…") { store.projects.sheet = .move(chat) } }
        if !chat.path.isEmpty { Button(store.hub.isMine(chat.id) ? "Open Project Folder in Finder" : "Show Project Folder") { store.openProject(chat.id, chat.path) } }
        Button("Fork") { store.fork(chat.id) }
        Menu("Continue in a new chat") {
            ForEach(store.models) { model in Button("With " + model.label) { store.continueInNew(chat.id, with: model.id) } }
        }
        Button("Archive") { archiving = chat }
        if store.busy.contains(chat.id) { Button(store.paused.contains(chat.id) ? "Continue" : "Pause") { store.pause(chat.id, !store.paused.contains(chat.id)) }; Button("Stop") { store.send(["op": "stop", "threadId": chat.id]) } }
        else if store.pins != nil { Divider(); Button(role: .destructive) { deleting = chat } label: {
            Text({ var red = AttributedString("Delete…"); red.foregroundColor = .red; return red }())
        } }
    }
}
