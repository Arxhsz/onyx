// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Several chats and projects at once: rename, move, archive, delete. Shared by the iPhone and the Mac.
import SwiftUI

@MainActor @Observable
final class Selecting {
    var on = false
    var chats: Set<String> = []
    var projects: Set<String> = []
    var failed: [(name: String, why: String)] = []

    @ObservationIgnored private unowned let store: Store
    init(_ store: Store) { self.store = store }

    var count: Int { chats.count + projects.count }
    var words: String {
        [chats.isEmpty ? nil : Self.many(chats.count, "chat"), projects.isEmpty ? nil : Self.many(projects.count, "project")].compactMap { $0 }.joined(separator: " and ")
    }
    /// Chats in the selected projects that are not selected themselves.
    var inside: Int { Set((store.projects.all ?? []).filter { projects.contains($0.id) }.flatMap(\.chats)).subtracting(chats).count }

    static func many(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    func start(with chat: String? = nil) { withAnimation(.snappy) { on = true; chats = chat.map { [$0] } ?? []; projects = [] } }
    func stop() { withAnimation(.snappy) { on = false; chats = []; projects = [] } }
    func toggle(chat id: String) { withAnimation(.snappy(duration: 0.15)) { if chats.remove(id) == nil { chats.insert(id) } } }
    func toggle(project id: String) { withAnimation(.snappy(duration: 0.15)) { if projects.remove(id) == nil { projects.insert(id) } } }

    /// `order` is how the list stands, so that numbers go from top to bottom.
    func run(_ what: String, order: [String], _ more: JSON = [:]) {
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var message: JSON = ["op": "many", "do": what, "chats": chats.sorted { place[$0] ?? .max < place[$1] ?? .max }]
        if what == "rename" || what == "delete" { message["projects"] = (store.projects.all ?? []).map(\.id).filter(projects.contains) }
        store.send(message.merging(more) { $1 })
        stop()
    }

    func receive(_ msg: JSON) {
        let n = { (key: String) in (msg[key] as? NSNumber)?.intValue ?? 0 }
        let did = ["rename": "Renamed", "delete": "Deleted", "archive": "Archived", "move": "Moved"][msg["do"] as? String ?? ""] ?? "Done"
        let what = [n("chats") > 0 ? Self.many(n("chats"), "chat") : nil, n("projects") > 0 ? Self.many(n("projects"), "project") : nil].compactMap { $0 }.joined(separator: " and ")
        failed = (msg["failed"] as? [JSON] ?? []).map { item in
            (store.chats.first { $0.id == item["id"] as? String }?.name ?? "A chat", item["why"] as? String ?? "")
        }
        if failed.isEmpty { store.notice = did + ": " + (what.isEmpty ? "nothing" : what) }
    }
}

/// The circle in front of a row while things are being selected.
struct Tick: View {
    let on: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.secondary))
            .contentTransition(.symbolEffect(.replace)).transition(.move(edge: .leading).combined(with: .opacity))
    }
}

/// What can be done with everything that is selected. Stands under the chat list.
struct SelectBar: View {
    let order: [String]  // the chats as the list shows them
    @Environment(Store.self) private var store
    @State private var name = ""
    @State private var renaming = false
    @State private var moving = false
    @State private var archiving = false
    @State private var deleting = false

    private var selecting: Selecting { store.selecting }

    var body: some View {
        let all = !order.isEmpty && selecting.chats.isSuperset(of: order)
        VStack(spacing: 6) {
            Text(selecting.count == 0 ? "Nothing selected" : selecting.words).font(.footnote).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
            HStack(spacing: 4) {
                button(all ? "None" : "All", all ? "circle" : "checkmark.circle", !order.isEmpty) { withAnimation(.snappy) { selecting.chats = all ? [] : Set(order); if all { selecting.projects = [] } } }
                button("Rename", "pencil", selecting.count > 0) { name = ""; renaming = true }
                button("Move", "folder", !selecting.chats.isEmpty && store.projects.all != nil) { moving = true }
                button("Archive", "archivebox", !selecting.chats.isEmpty) { archiving = true }
                button("Delete", "trash", selecting.count > 0, red: true) { deleting = true }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .sensoryFeedback(trigger: selecting.count) { _, _ in
            #if os(macOS)
            .alignment
            #else
            .selection
            #endif
        }
        #if os(iOS)
        .sensoryFeedback(.warning, trigger: deleting) { _, now in now }
        #endif
        .alert("Rename " + selecting.words, isPresented: $renaming) {
            TextField("New name", text: $name)
            Button("Rename") { if !name.trimmingCharacters(in: .whitespaces).isEmpty { selecting.run("rename", order: order, ["name": name]) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(selecting.count > 1 ? "The first gets this name, the others get (1), (2) and so on." : "If the name is taken, it gets a number.") }
        .confirmationDialog("Move " + Selecting.many(selecting.chats.count, "chat") + " to a project", isPresented: $moving, titleVisibility: .visible) {
            ForEach(store.projects.all ?? []) { project in Button(project.name) { selecting.run("move", order: order, ["id": project.id]) } }
            Button("Out of their projects") { selecting.run("move", order: order, ["id": NSNull()]) }
        } message: { Text("From their next message on, the chats work in the folder of the project.") }
        .confirmationDialog("Archive " + Selecting.many(selecting.chats.count, "chat") + "?", isPresented: $archiving, titleVisibility: .visible) {
            Button("Archive") { selecting.run("archive", order: order) }
        } message: { Text("They leave the list but are not deleted.") }
        .confirmationDialog("Delete " + selecting.words + "?", isPresented: $deleting, titleVisibility: .visible) {
            let inside = selecting.inside
            Button(inside > 0 ? "Delete, but Keep the Other Chats" : "Delete", role: .destructive) { selecting.run("delete", order: order) }
            if inside > 0 { Button("Delete, with All \(inside + selecting.chats.count) Chats", role: .destructive) { selecting.run("delete", order: order, ["inside": true]) } }
        } message: { Text((selecting.chats.isEmpty && selecting.inside == 0 ? "" : "Deleted chats are gone on every device. This cannot be undone. ") + (selecting.projects.isEmpty ? "" : "The folders of the projects and their files stay on the PC.")) }
    }

    private func button(_ label: String, _ icon: String, _ on: Bool, red: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) { Image(systemName: icon).frame(height: 18); Text(label).font(.caption2) }
                .foregroundStyle(red ? AnyShapeStyle(.red) : AnyShapeStyle(.primary)).frame(maxWidth: .infinity).padding(.vertical, 6).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!on).opacity(on ? 1 : 0.35)
    }
}

extension View {
    /// Tells which chats of a selection could not be done, and why.
    func selectionProblems(_ selecting: Selecting) -> some View {
        alert(Selecting.many(selecting.failed.count, "chat") + " could not be done", isPresented: Binding { !selecting.failed.isEmpty } set: { if !$0 { selecting.failed = [] } }) {
            Button("OK") {}
        } message: { Text(selecting.failed.prefix(6).map { $0.name + ": " + $0.why }.joined(separator: "\n") + (selecting.failed.count > 6 ? "\n…" : "")) }
    }
}
