// The chat list and the chat side by side; both move together under your finger.
import SwiftUI
import UIKit

struct MainView: View {
    @Environment(Store.self) private var store
    @State private var offset: CGFloat = 0      // how far the chat list is pulled out
    @State private var dragStart: CGFloat?

    var body: some View {
        @Bindable var store = store
        GeometryReader { space in
            let wide = space.size.width >= 700  // an iPad window: the list stays, and the chat takes the rest
            let width = wide ? min(340, space.size.width * 0.36) : min(space.size.width * 0.82, 350)
            let progress = width > 0 && !wide ? offset / width : 0
            let room = space.size.width - (wide ? offset : 0)
            ZStack(alignment: .leading) {
                ChatView(width: space.size.width - (wide && store.docked ? width : 0))
                    .frame(width: room)
                    .overlay {
                        Color.white.opacity(0.07 * progress).ignoresSafeArea()
                            .contentShape(.rect)
                            .allowsHitTesting(offset > 0 && !wide)
                            .onTapGesture { store.drawerOpen = false }
                            .accessibilityHidden(true)
                    }
                    .offset(x: offset)
                Sidebar()
                    .frame(width: width)
                    .overlay(alignment: .trailing) { if wide { Rectangle().fill(Color.line).frame(width: 1).ignoresSafeArea() } }
                    .offset(x: offset - width)
                    .accessibilityHidden(!store.listShown)
            }
            .gesture(DrawerPan(isOpen: store.listShown, on: !wide) { moved in
                if dragStart == nil { dragStart = offset; hideKeyboard() }
                offset = min(width, max(0, dragStart! + moved))
            } ended: { speed in
                dragStart = nil
                let open = abs(speed) > 250 ? speed > 0 : offset > width / 2
                settle(open ? width : 0, speed: speed)
                if store.drawerOpen != open { store.drawerOpen = open }
            })
            .onChange(of: store.drawerOpen) { _, open in
                if wide {  // "/resume" and the like
                    if open { store.docked = true; store.drawerOpen = false }
                    return
                }
                if open { hideKeyboard(); store.send(["op": "list"]) }
                if dragStart == nil, offset != (open ? width : 0) { settle(open ? width : 0, speed: 0) }
            }
            .onChange(of: store.docked) { _, open in if wide { settle(open ? width : 0, speed: 0) } }
            .onChange(of: wide ? width : 0, initial: true) {  // turned, or the window has another size
                store.wide = wide
                if wide { store.drawerOpen = false }
                offset = store.listShown ? width : 0
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: store.listShown)
        .sheet(item: $store.panel) { PanelView(panel: $0) }
        .background { Color.clear.signInWindow("chat") }
        .fullScreenCover(isPresented: Binding { sharedTalk.shown } set: { if !$0 { sharedTalk.stop() } }) { TalkView() }
        .environment(\.openURL, OpenURLAction { url in  // links in replies: web pages only, opened in the browser
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
    }

    private func settle(_ target: CGFloat, speed: CGFloat) {
        let distance = target - offset
        let push = abs(distance) > 1 ? min(12, max(-12, speed / distance)) : 0
        withAnimation(.interpolatingSpring(duration: 0.38, bounce: 0, initialVelocity: push)) { offset = target }
    }
}

@MainActor func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// A sideways pan that leaves up-and-down scrolling, and sideways-scrolling code, alone.
struct DrawerPan: UIGestureRecognizerRepresentable {
    let isOpen: Bool
    var on = true
    let moved: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let speed = pan.velocity(in: view)
            guard abs(speed.x) > abs(speed.y) * 1.3, isOpen ? speed.x < 0 : speed.x > 0 else { return false }
            if isOpen { return true }
            var under = view.hitTest(pan.location(in: view), with: nil)
            while let now = under {
                if let scroll = now as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                under = now.superview
            }
            return true
        }

        func gestureRecognizer(_ mine: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView && other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = on
        context.coordinator.isOpen = isOpen
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) { context.coordinator.isOpen = isOpen; recognizer.isEnabled = on }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed: moved(pan.translation(in: pan.view).x)
        case .ended, .cancelled, .failed: ended(pan.velocity(in: pan.view).x)
        default: break
        }
    }
}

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
                     : store.matching { ($0.name + " " + $0.folder).localizedCaseInsensitiveContains(want) })
            .sorted { $0.updated > $1.updated }
        let live = shown.filter { store.busy.contains($0.id) || store.waiting.contains($0.id) }
        let pins = store.pins?.chats ?? []
        let pinnedChats = pins.compactMap { id in shown.first { $0.id == id } }.filter { chat in !live.contains { $0.id == chat.id } }
        let rest = shown.filter { chat in !live.contains { $0.id == chat.id } && !pins.contains(chat.id) }
        let calendar = Calendar.current, week = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: .now))!
        let today = rest.filter { calendar.isDateInToday($0.updated) }
        let yesterday = rest.filter { calendar.isDateInYesterday($0.updated) }
        let recent = rest.filter { !calendar.isDateInToday($0.updated) && !calendar.isDateInYesterday($0.updated) && $0.updated >= week }
        let older = rest.filter { $0.updated < week }
        return [("Active", live), ("Pinned", pinnedChats), ("Today", today), ("Yesterday", yesterday), ("Previous 7 days", recent), ("Older", older)]
            .filter { !$0.1.isEmpty }
    }

    /// The chats as the list shows them, from top to bottom.
    private var order: [String] {
        let open = search.isEmpty ? (store.projects.all ?? []).filter { store.projects.open.contains($0.id) }.flatMap(store.projects.chats).map(\.id) : []
        return open + groups.flatMap(\.chats).map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $search).autocorrectionDisabled().submitLabel(.done)
                }
                .padding(.horizontal, 14).frame(height: 40).background(Color.raised, in: .capsule)
                Button(selecting ? "Done" : "Select") { selecting ? store.selecting.stop() : store.selecting.start() }
                    .font(.subheadline.weight(selecting ? .semibold : .regular)).foregroundStyle(selecting ? .primary : .secondary).frame(minWidth: 48, minHeight: 40).contentShape(.rect)
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .containerCornerOffset(.leading, sizeToFit: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Button { store.startNew() } label: {
                        Label("New chat", systemImage: "square.and.pencil").frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 44).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    Button { store.choose("images") } label: {
                        HStack {
                            Label("Images", systemImage: "photo.on.rectangle.angled")
                            Spacer()
                            if let percent = store.pictures.first(where: { $0.percent != nil })?.percent { Text("\(percent)%").font(.caption).monospacedDigit().foregroundStyle(.secondary).contentTransition(.numericText()) }
                        }
                        .padding(.horizontal, 12).frame(height: 44)
                        .background(store.showImages ? Color.raised : .clear, in: .rect(cornerRadius: 12)).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    Button { store.panel = .library } label: {
                        Label("Library", systemImage: "square.stack").frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 44).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    Button { store.panel = .schedule } label: {
                        Label("Scheduled", systemImage: "clock").frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 44).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    if search.isEmpty { ProjectRows { row($0) } }
                    ForEach(groups, id: \.name) { group in
                        Text(group.name).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 12).padding(.top, 14).padding(.bottom, 4)
                        ForEach(group.chats) { chat in row(chat) }
                    }
                    Color.clear.frame(height: 1).id(store.chats.count).onAppear { store.moreChats() }
                }
                .padding(.horizontal, 8)
                .animation(.snappy(duration: 0.25), value: groups.flatMap { [$0.name] + $0.chats.map(\.id) })
            }
            .scrollDismissesKeyboard(.immediately)

            if selecting { SelectBar(order: order) } else { HStack {
                Button { store.panel = .settings } label: {
                    Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).frame(maxHeight: .infinity).contentShape(.rect)
                }
            }
            .font(.subheadline).foregroundStyle(.secondary).frame(height: 46)
            .overlay(alignment: .top) { Divider() } }
        }
        .buttonStyle(.plain)
        .background(Color.panel.ignoresSafeArea())
        .onChange(of: search) { _, words in store.search(words) }
        .selectionProblems(store.selecting)
        .alert("Rename chat", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { chat in
            TextField("Name", text: $newName)
            Button("Save") { store.send(["op": "rename", "threadId": chat.id, "name": newName]) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Archive this chat? It leaves the list but is not deleted.",
                            isPresented: Binding { archiving != nil } set: { if !$0 { archiving = nil } }, titleVisibility: .visible, presenting: archiving) { chat in
            Button("Archive") { store.send(["op": "archive", "threadId": chat.id]) }
        }
        .confirmationDialog("Delete \"\(deleting?.name ?? "")\"? This cannot be undone. Archive keeps a chat.",
                            isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible, presenting: deleting) { chat in
            Button("Delete", role: .destructive) { store.delete(chat.id) }
        }
    }

    private func row(_ chat: Chat) -> some View {
        let current = chat.id == store.threadID && !store.showImages
        let ticked = store.selecting.chats.contains(chat.id)
        return Button { selecting ? store.selecting.toggle(chat: chat.id) : store.open(chat.id) } label: {  // the list stays open while the chat behind it changes
            HStack(spacing: 10) {
                if selecting { Tick(on: ticked) }
                VStack(alignment: .leading, spacing: 1) {
                    ChatTitle(name: chat.name, began: store.titleBegan[chat.id]).lineLimit(1)
                    HStack(spacing: 5) {
                        if store.leaving[chat.id] != nil { Text("Deleting…") }
                        else if store.waiting.contains(chat.id) { Text("Needs approval").foregroundStyle(Color.warn) }
                        else if store.busy.contains(chat.id) { Text(store.paused.contains(chat.id) ? "Paused" : "Working") }
                        Text(search.isEmpty ? chat.folder : chat.found ?? chat.folder)
                        if let home = chat.home, !home.isPC { HomeLabel(home: home) }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if store.pins?.chats.contains(chat.id) == true { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                if store.more.first.contains(chat.id) { Image(systemName: "arrow.up.circle.fill").font(.caption).foregroundStyle(theme.accent).accessibilityLabel("Priority") }
                if store.surfing[chat.id] != nil { Image(systemName: "globe").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Uses the browser") }
                if store.busy.contains(chat.id) {
                    if store.paused.contains(chat.id) { Image(systemName: "pause.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Paused") } else { OnyxSpinner(size: 16) }
                }
                else if store.unread.contains(chat.id) && !current {
                    Circle().fill(.white).frame(width: 9, height: 9).transition(.scale).accessibilityLabel("New reply")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background((selecting ? ticked : current) ? Color.raised : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12)).contentShape(.hoverEffect, .rect(cornerRadius: 12)).hoverEffect(.highlight)
        }
        .buttonStyle(PressStyle())
        .modifier(Leaving(on: store.leaving[chat.id] != nil))
        .accessibilityAddTraits(selecting && ticked ? .isSelected : [])
        .contextMenu {
            Button("Select", systemImage: "checkmark.circle") { store.selecting.start(with: chat.id) }
            if let pins = store.pins {
                let on = pins.chats.contains(chat.id)
                Button(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin") { store.pin("chat", chat.id, !on) }
            }
            let first = store.more.first.contains(chat.id)
            Button(first ? "Remove priority" : "Make priority", systemImage: first ? "arrow.up.circle.fill" : "arrow.up.circle") { store.putFirst(chat.id, !first) }
            if store.busy.contains(chat.id) {
                let paused = store.paused.contains(chat.id)
                Button(paused ? "Continue" : "Pause", systemImage: paused ? "play" : "pause") { store.pause(chat.id, !paused) }
                Button("Stop", systemImage: "stop") { store.send(["op": "stop", "threadId": chat.id]) }
            }
            Button("Rename", systemImage: "pencil") { newName = chat.name; renaming = chat }
            if store.projects.all != nil, chat.home?.isPC ?? true { Button("Project…", systemImage: "folder") { store.projects.sheet = .move(chat) } }
            if !chat.path.isEmpty { Button("Open project folder", systemImage: "folder.badge.gearshape") { Task { await store.desk.showProject(chat.id) } } }
            Button("Fork", systemImage: "arrow.triangle.branch") { store.fork(chat.id) }
            if chat.home?.isPC ?? true {
                Menu("Continue in a new chat", systemImage: "arrow.right.circle") {
                    ForEach(store.models) { model in Button(model.label) { store.continueInNew(chat.id, with: model.id) } }
                }
            }
            Button("Archive", systemImage: "archivebox") { archiving = chat }
            if store.pins != nil, !store.busy.contains(chat.id) { Button("Delete", systemImage: "trash", role: .destructive) { deleting = chat }.tint(.red) }
        }
        .animation(.snappy(duration: 0.2), value: current)
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Which computer a chat or folder is on, with a dot that is green while it can be reached.
struct HomeLabel: View {
    let home: Home
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(home.online ? Color.green : .secondary).frame(width: 6, height: 6)
            Text(home.online ? home.name : home.name + ", offline")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(home.name + (home.online ? ", online" : ", offline"))
    }
}
