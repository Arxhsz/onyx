// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Skills, connected apps, scheduled tasks, and taking back what a message changed. The PC keeps all of it; this shows it.
import SwiftUI

struct Skill: Identifiable, Equatable {
    let name: String, about: String, from: String
    let on: Bool
    var id: String { name }
    var source: String { switch from { case "you": "Added by you"; case "claude": "From Claude"; case "onyx": "Comes with Onyx"; default: "Built in" } }

    init?(_ raw: JSON) {
        guard let name = raw["name"] as? String else { return nil }
        self.name = name
        about = raw["about"] as? String ?? ""
        from = raw["from"] as? String ?? ""
        on = raw["on"] as? Bool ?? false
    }
}

struct SkillText: Equatable { let name: String, text: String, files: [String] }

struct Connected: Identifiable, Equatable {
    let id: String, name: String, url: String, ask: String, state: String, problem: String
    struct Tool: Equatable, Identifiable { let name: String, about: String, reads: Bool; var id: String { name } }
    let source: String, program: Bool, byAI: Bool, needs: [String], list: [Tool]
    let on: Bool
    let tools: Int
    var count: String { tools == 1 ? "1 tool" : "\(tools) tools" }
    var origin: String { [state == "ready" ? count : nil, program ? "program on the PC" : "web", byAI ? "added by the AI" : nil].compactMap { $0 }.joined(separator: " · ") }
    var word: String { !on ? "Off" : state == "ready" ? "Connected" : state == "signIn" ? "Sign in" : state == "keys" ? "Needs a key" : state == "own" ? "Needs an app ID" : "Problem" }

    init?(_ raw: JSON) {
        guard let id = raw["id"] as? String else { return nil }
        let text = { (key: String) in raw[key] as? String ?? "" }
        self.id = id
        name = text("name"); url = text("url"); ask = text("ask"); state = text("state"); problem = text("problem")
        on = raw["on"] as? Bool ?? true
        tools = (raw["tools"] as? NSNumber)?.intValue ?? 0
        source = raw["source"] as? String ?? text("url"); program = text("kind") == "program"; byAI = text("by") == "AI"; needs = raw["needs"] as? [String] ?? []
        list = (raw["list"] as? [JSON] ?? []).map { Tool(name: $0["name"] as? String ?? "", about: $0["about"] as? String ?? "", reads: $0["reads"] as? Bool ?? false) }
    }
}

struct KnownApp: Identifiable, Hashable {
    let name: String, url: String, about: String, signIn: String
    var id: String { url }
    var note: String { about + (signIn == "own" ? " · needs an app ID you make there" : signIn == "open" ? " · no sign-in" : signIn == "program" ? " · program on the PC" : "") }
}

struct Planned: Identifiable, Equatable {
    struct When: Equatable { var kind = "daily", time = "08:00", date = "", days: Set<Int> = [], every = 4 }
    var id = "", name = "", prompt = "", when = When(), words = "", model = "chat", full = false, research = false, cwd = ""
    var on = true, running = false, waits = false, problem = "", thread: String?

    init() {}
    init?(_ raw: JSON) {
        guard let id = raw["id"] as? String else { return nil }
        self.id = id
        name = raw["name"] as? String ?? ""; prompt = raw["prompt"] as? String ?? ""; words = raw["words"] as? String ?? ""
        model = raw["model"] as? String ?? "chat"; full = raw["mode"] as? String == "full"; research = raw["research"] as? Bool ?? false
        cwd = raw["cwd"] as? String ?? ""; on = raw["on"] as? Bool ?? true; running = raw["running"] as? Bool ?? false
        waits = raw["waits"] as? Bool ?? false; problem = raw["problem"] as? String ?? ""; thread = raw["thread"] as? String
        let w = raw["when"] as? JSON ?? [:]
        when = When(kind: w["kind"] as? String ?? "daily", time: w["time"] as? String ?? "08:00", date: w["date"] as? String ?? "",
                    days: Set(w["days"] as? [Int] ?? []), every: (w["every"] as? NSNumber)?.intValue ?? 4)
    }

    var message: JSON {
        var out: JSON = ["op": "scheduleSet", "name": name, "prompt": prompt, "model": model, "mode": full ? "full" : "safe", "research": research, "cwd": cwd,
                         "when": ["kind": when.kind, "time": when.time, "date": when.date, "days": when.days.sorted(), "every": when.every] as JSON]
        if !id.isEmpty { out["id"] = id }
        return out
    }
    var state: String { running ? "Running" : waits ? "Waiting until the PC is free" : on ? "" : "Off" }
}

/// What one message changed in the folder of its chat.
struct Changed: Equatable {
    struct File: Equatable { let name: String, how: String, plus: Int?, minus: Int? }
    let turn: String, files: Int, show: [String], list: [File]

    init(_ turn: String, _ raw: JSON) {
        self.turn = turn
        files = (raw["files"] as? NSNumber)?.intValue ?? 0; show = raw["show"] as? [String] ?? []
        list = (raw["list"] as? [JSON] ?? []).map { File(name: $0["name"] as? String ?? "", how: $0["how"] as? String ?? "edited", plus: ($0["plus"] as? NSNumber)?.intValue, minus: ($0["minus"] as? NSNumber)?.intValue) }
    }
}

struct UndoPlan: Identifiable, Equatable {
    struct File: Equatable { let name: String, how: String }
    let turn: String, files: [File]
    var id: String { turn }
    var does: Int { files.count { $0.how != "kept" } }
}

struct Diff: Identifiable, Equatable { let id: String, text: String?, cut: Bool }

@MainActor @Observable
final class More {
    static let kinds: Set<String> = ["skills", "skill", "skillAdded", "connectors", "connectorOpen", "schedule", "undoPoints", "changed", "changes", "research", "undoPlan", "undone", "preview", "exported", "work", "projects", "project", "projectMade", "many", "look", "coding", "agents", "paused", "priority", "quick"]

    var skills: [Skill]?
    var reading: SkillText?
    var connected: [Connected]?
    var known: [KnownApp] = []
    var tasks: [Planned]?
    var points: [String: Changed] = [:]
    var work: [String: Work] = [:]  // plans and helpers, by turn
    var plan: UndoPlan?
    var diff: Diff?
    var undone: String?          // what was taken back, while it can still be put back
    var note = ""                // what the pages say
    var picked: [String] = []    // skills for the next message
    var research = false
    var asked = 0                // counts up when the message box should get the cursor
    var study: Study?            // the box of a deep research in this chat
    var answers: [String] = []   // buttons under the last reply, when it wants something
    var first: Set<String> = []  // chats that the model serves before all others

    @ObservationIgnored private unowned let store: Store
    init(_ store: Store) { self.store = store }

    func chatChanged() { store.desk.chatChanged(); points = [:]; work = [:]; plan = nil; diff = nil; undone = nil; picked = []; research = false; study = nil; answers = [] }

    /// For the next message, and used up by it.
    func take() -> [String] {
        defer { withAnimation(.snappy) { picked = []; research = false } }
        return picked + (research ? ["deep-research"] : [])
    }

    func receive(_ data: Data) {
        guard let msg = try? JSONSerialization.jsonObject(with: data) as? JSON, let type = msg["type"] as? String else { return }
        let here = msg["threadId"] as? String == store.threadID, turn = msg["turnId"] as? String ?? ""
        let list = { (key: String) in msg[key] as? [JSON] ?? [] }
        switch type {
        case "skills": withAnimation(.snappy) { skills = list("skills").compactMap(Skill.init) }
        case "skill": reading = SkillText(name: msg["name"] as? String ?? "", text: msg["text"] as? String ?? "", files: msg["files"] as? [String] ?? [])
        case "skillAdded": note = "Added " + (msg["names"] as? [String] ?? []).joined(separator: ", ") + ". It is off: read it, then switch it on."
        case "connectors":
            note = ""
            withAnimation(.snappy) { connected = list("connected").compactMap(Connected.init) }
            known = list("known").map { app in
                let text = { (key: String) in app[key] as? String ?? "" }
                return KnownApp(name: text("name"), url: text("url"), about: text("about"), signIn: text("signIn"))
            }
        case "connectorOpen":
            note = ""
            guard let url = (msg["url"] as? String).flatMap(URL.init), url.scheme == "https" else { return }
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url)
            #endif
        case "schedule": withAnimation(.snappy) { tasks = list("tasks").compactMap(Planned.init) }
        case "undoPoints" where here:
            let turns = msg["turns"] as? [String: JSON] ?? [:]
            points = Dictionary(uniqueKeysWithValues: turns.map { ($0, Changed($0, $1)) })
        case "changed" where here:
            withAnimation(.snappy) { points[turn] = Changed(turn, msg); undone = nil }
            store.desk.changed()
        case "look", "coding": store.desk.receive(msg)
        case "priority": withAnimation(.snappy) { first = Set(msg["chats"] as? [String] ?? []) }
        case "quick" where here: withAnimation(.snappy) { answers = msg["answers"] as? [String] ?? [] }
        case "paused": store.took(paused: Set(msg["chats"] as? [String] ?? []))
        #if os(iOS)
        case "agents": store.background.agents = (msg["chats"] as? JSON ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
        #endif
        case "work" where here:
            let new = (msg["turns"] as? [String: JSON] ?? [:]).mapValues(Work.init)
            withAnimation(.snappy) { work = msg["part"] as? Bool == true ? work.merging(new) { $1 } : new }
        case "projects", "project", "projectMade": store.projects.receive(type, msg)
        case "many": store.selecting.receive(msg)
        case "changes" where here && diff != nil: diff = Diff(id: turn, text: msg["diff"] as? String ?? "", cut: msg["cut"] as? Bool ?? false)
        case "research" where here: withAnimation(.snappy) { study = (msg["plan"] as? JSON).map(Study.init) }
        case "undoPlan" where here:
            plan = UndoPlan(turn: turn, files: list("files").map { .init(name: $0["name"] as? String ?? "", how: $0["how"] as? String ?? "") })
        case "undone" where here:
            let count = (msg["files"] as? [Any])?.count ?? 0, failed = msg["failed"] as? [String] ?? []
            let words = "\(count) \(count == 1 ? "file" : "files")" + (failed.isEmpty ? "" : ". Not possible for " + failed.joined(separator: ", "))
            if msg["back"] as? Bool == true { undone = nil; store.notice = "Put back again: " + words } else { withAnimation(.snappy) { undone = "Undone: " + words } }
        case "preview" where here:
            #if os(macOS)
            sharedBrowser.mine = false; withAnimation(.snappy) { sharedBrowser.shown = true }
            #else
            store.browsing = true
            #endif
        case "exported":
            guard let id = msg["id"] as? String else { return }
            let item = LibraryItem(id: id, name: msg["name"] as? String ?? "Chat.md", isImage: false, generated: true, size: 0, at: .now, chat: nil)
            store.notice = ""
            Task { if let file = await store.libraryFile(item) { store.outputFile = file } else { store.notice = "The chat is in the Library." } }
        default: break
        }
    }

    // MARK: what a message changed

    func look(_ turn: String) { ask("undoLook", turn) }
    func undo(_ turn: String) { ask("undo", turn) }
    func putBack() { withAnimation(.snappy) { undone = nil }; ask("undoBack", nil) }
    func changes(_ turn: String) { diff = Diff(id: turn, text: nil, cut: false); ask("changes", turn) }
    func preview(file: String) { preview(["file": file]) }
    func preview(code: String, _ language: String) { preview(["code": code, "lang": language]) }

    private func preview(_ what: JSON) {
        guard let id = store.threadID else { return }
        store.send(what.merging(["op": "preview", "threadId": id]) { $1 })
    }
    private func ask(_ op: String, _ turn: String?) {
        guard let id = store.threadID else { return }
        var message: JSON = ["op": op, "threadId": id]
        message["turnId"] = turn
        store.send(message)
    }

    /// The reply that is being written; its card stands at the end of the chat.
    private var liveTurn: String? { store.working ? store.items.last?.turn : nil }
    var live: TurnCard? {
        guard let turn = liveTurn, let work = work[turn], !work.isEmpty else { return nil }
        return TurnCard(turn: turn, work: work, changed: nil)
    }

    /// The last item of every turn that has a card, so that it can stand there.
    func ends(_ items: [Item]) -> [String: TurnCard] {
        guard !points.isEmpty || !work.isEmpty else { return [:] }
        let live = liveTurn
        var last: [String: String] = [:]
        for item in items { if let turn = item.turn, turn != live, points[turn] != nil || work[turn] != nil { last[turn] = item.id } }
        var out: [String: TurnCard] = [:]
        for (turn, item) in last {
            let done = work[turn].flatMap { $0.isEmpty ? nil : $0 }, changed = points[turn].flatMap { $0.files > 0 ? $0 : nil }
            if done != nil || changed != nil { out[item] = TurnCard(turn: turn, work: done, changed: changed) }
        }
        return out
    }

    static func canShow(_ language: String, _ code: String) -> Bool {
        ["html", "htm", "svg", "css", "js", "javascript", "md", "markdown"].contains(language.lowercased())
            || code.prefix(200).firstMatch(of: /(?i)^\s*(?:<!doctype html|<html|<svg)/) != nil
    }
}

// MARK: in the chat

/// A deep research: its plan waits for Start, on every device.
struct Study: Equatable {
    var state = "", title = "", steps: [String] = [], searches = 0, pages = 0, now = ""

    init(_ raw: JSON) {
        let number = { (key: String) in (raw[key] as? NSNumber)?.intValue ?? 0 }
        state = raw["state"] as? String ?? ""; title = raw["title"] as? String ?? ""; steps = raw["steps"] as? [String] ?? []
        searches = number("searches"); pages = number("pages"); now = raw["now"] as? String ?? ""
    }
}

struct StudyBox: View {
    let study: Study
    let edit: () -> Void
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(study.state == "planning" ? "Making a plan…" : study.state == "running" ? "Researching…" : "Deep research", systemImage: "binoculars")
                Spacer(minLength: 6)
                if study.state != "ready" { OnyxSpinner(size: 18) }
            }
            .font(.footnote).foregroundStyle(.secondary)
            if !study.steps.isEmpty {
                Text(study.title).font(.headline)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(study.steps.enumerated()), id: \.offset) { n, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(n + 1)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 12, alignment: .trailing)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.subheadline)
            }
            if study.state == "running" {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(study.searches) \(study.searches == 1 ? "search" : "searches") · \(study.pages) \(study.pages == 1 ? "page" : "pages") read").contentTransition(.numericText())
                    if !study.now.isEmpty { Text(study.now).lineLimit(1).truncationMode(.tail) }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            if study.state == "ready" {
                HStack(spacing: 8) {
                    act("Cancel") { tell("researchCancel") }
                    act("Edit", edit)
                    Spacer(minLength: 4)
                    Button { tell("researchStart") } label: {
                        Text("Start").fontWeight(.semibold).foregroundStyle(.black).padding(.horizontal, 20).frame(height: 38).background(.white, in: .capsule).contentShape(.capsule)
                    }
                    .accessibilityLabel("Start research")
                }
                .buttonStyle(.plain).font(.subheadline)
            }
        }
        .padding(16).frame(maxWidth: 560, alignment: .leading).background(Color.panel, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain).accessibilityIdentifier("study")
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func act(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(name).padding(.horizontal, 15).frame(height: 38).background(Color.raised, in: .capsule).contentShape(.capsule) }
    }
    private func tell(_ op: String) {
        guard let id = store.threadID else { return }
        store.send(["op": op, "threadId": id])
    }
}

/// The sheets of the chat: what was changed, and what undoing would do.
struct MoreSheets: ViewModifier {
    let more: More
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        @Bindable var more = more
        content
            .sheet(item: $more.diff) { diff in DiffPage(diff: diff) }
            .sheet(item: Bindable(sharedStore.projects).sheet) { ProjectSheet(sheet: $0) }
            .sheet(item: $more.plan) { plan in UndoPage(plan: plan) { more.undo(plan.turn) } }
    }
}

struct DiffPage: View {
    let diff: Diff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let text = diff.text {
                    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(lines.indices, id: \.self) { n in
                                Text(lines[n].isEmpty ? " " : String(lines[n])).foregroundStyle(color(lines[n])).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if diff.cut { Text("Only the beginning is shown.").foregroundStyle(.secondary).padding(.top, 8) }
                        }
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(14)
                    }
                } else { OnyxSpinner(size: 34).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationTitle("Changes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(width: 720, height: 600)
        #endif
    }

    private func color(_ line: Substring) -> Color {
        if ["diff", "index", "---", "+++", "new file", "deleted file", "@@"].contains(where: line.hasPrefix) { return .secondary }
        return line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : .white
    }
}

struct UndoPage: View {
    let plan: UndoPlan
    let go: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Text(plan.does == 0 ? "Nothing is left to undo." : "The files go back to how they were before this message. Later messages of this chat are undone too. The chat itself stays.").foregroundStyle(.secondary)
                part("Put back", "restored")
                part("Removed, because they were new", "deleted")
                part("Left alone, because they were changed afterwards", "kept")
                if plan.does > 0 { Section { Button("Undo \(plan.does) \(plan.does == 1 ? "file" : "files")", role: .destructive) { go(); dismiss() } } }
            }
            .navigationTitle("Undo")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(width: 460, height: 460)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder private func part(_ title: String, _ how: String) -> some View {
        let files = plan.files.filter { $0.how == how }
        if !files.isEmpty { Section(title) { ForEach(files, id: \.name) { Text($0.name).font(.system(size: 13, design: .monospaced)) } } }
    }
}

/// Above the message box: what the next message is sent with, and the way back after an undo.
struct MoreChips: View {
    @Environment(Store.self) private var store

    var body: some View {
        let more = store.more
        if more.undone != nil || more.research || !more.picked.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let undone = more.undone {
                    HStack {
                        Text(undone).foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Button("Put back again") { more.putBack() }
                        Button { withAnimation(.snappy) { more.undone = nil } } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }.help("Close").accessibilityLabel("Close")
                    }
                }
                if more.research || !more.picked.isEmpty {
                    HStack(spacing: 8) {
                        if more.research { chip("Deep research", "binoculars") { more.research = false } }
                        ForEach(more.picked, id: \.self) { name in chip(name, "sparkles") { more.picked.removeAll { $0 == name } } }
                    }
                }
            }
            .buttonStyle(.plain).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func chip(_ name: String, _ icon: String, _ remove: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy, remove) } label: {
            HStack(spacing: 6) { Image(systemName: icon); Text(name).lineLimit(1); Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                .padding(.horizontal, 12).frame(height: 32).background(Color.raised, in: .capsule).contentShape(.capsule)
        }
        .help("Remove " + name).accessibilityLabel("Remove " + name)
    }
}

// MARK: skills

struct SkillsPage: View {
    @Environment(Store.self) private var store
    @State private var adding = false
    @State private var address = ""

    var body: some View {
        List {
            Section {
                Button { address = ""; adding = true } label: { Label("Add from GitHub", systemImage: "arrow.down.circle") }
                NavigationLink { SkillEditor() } label: { Label("Write a skill", systemImage: "square.and.pencil") }
            } footer: { Text(store.more.note.isEmpty ? "Instructions for special jobs, the same kind Claude uses. The AI picks a fitting one by itself, or you choose one with +." : store.more.note).hint() }
            if let skills = store.more.skills {
                Section {
                    ForEach(skills) { skill in
                        NavigationLink { SkillPage(name: skill.name) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(skill.name)
                                    Text(skill.source + " · " + skill.about).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer(minLength: 6)
                                if !skill.on { Text("Off").font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            } else { OnyxSpinner(size: 26).frame(maxWidth: .infinity) }
        }
        .scrollContentBackground(.hidden).navigationTitle("Skills")
        .task { store.more.note = ""; store.send(["op": "skills"]) }
        .alert("Add a skill", isPresented: $adding) {
            TextField("https://github.com/…", text: $address).autocorrectionDisabled()
            Button("Add") {
                store.more.note = "Getting it…"
                store.send(["op": "skillAdd", "url": address.trimmingCharacters(in: .whitespaces)])
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The address of the skill's folder on GitHub. It arrives switched off, so you can read it first.") }
    }
}

struct SkillPage: View {
    let name: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false

    static func body(_ text: String) -> String { text.replacing(/(?s)^\u{FEFF}?---.*?\n---\s*/, with: "", maxReplacements: 1) }

    var body: some View {
        let skill = store.more.skills?.first { $0.name == name }, read = store.more.reading.flatMap { $0.name == name ? $0 : nil }
        List {
            if let skill {
                Section {
                    Toggle("On", isOn: Binding { skill.on } set: { store.send(["op": "skillSet", "name": name, "on": $0]) })
                    if skill.on {
                        Button("Use in this chat") {
                            if !store.more.picked.contains(name) { withAnimation(.snappy) { store.more.picked.append(name) } }
                            store.panel = nil
                        }
                    }
                    if skill.from == "you" {
                        if let read { NavigationLink("Change") { SkillEditor(name: name, about: skill.about, text: Self.body(read.text)) } }
                        Button("Remove", role: .destructive) { removing = true }
                    }
                } footer: { Text(skill.source + ((read?.files.count ?? 0) > 1 ? " · files: " + read!.files.joined(separator: ", ") : "")) }
            }
            Section("What it tells the AI") {
                if let read { MarkdownView(text: Self.body(read.text)) } else { OnyxSpinner(size: 26).frame(maxWidth: .infinity) }
            }
        }
        .scrollContentBackground(.hidden).navigationTitle(name)
        .task { store.send(["op": "skillRead", "name": name]) }
        .confirmationDialog("Remove this skill? Its folder is deleted from the PC, for every device.", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { store.send(["op": "skillRemove", "name": name]); dismiss() }
        }
    }
}

struct SkillEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var name = ""
    @State var about = ""
    @State var text = ""
    @State private var known = false

    var body: some View {
        Form {
            Section("Name") { TextField("", text: $name, prompt: Text("weekly-report")).autocorrectionDisabled().disabled(known) }
            Section("When to use it") { TextField("", text: $about, prompt: Text("When I ask for my weekly report"), axis: .vertical).lineLimit(1...4) }
            Section("What to do") { TextField("", text: $text, prompt: Text("Step by step"), axis: .vertical).lineLimit(8...30) }
            Button("Save") {
                store.send(["op": "skillWrite", "name": name, "about": about, "text": text])
                dismiss()
            }
            .disabled(name.isEmpty || about.isEmpty || text.isEmpty)
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).navigationTitle(known ? "Change" : "Write a skill")
        .multilineTextAlignment(.leading)
        .onAppear { known = !name.isEmpty }
    }
}

// MARK: MCP servers

struct AppsPage: View {
    @Environment(Store.self) private var store

    var body: some View {
        List {
            Section {
                NavigationLink { OwnApp() } label: { Label("Add an MCP server", systemImage: "plus") }
                ForEach(store.more.connected ?? []) { app in
                    NavigationLink { AppPage(id: app.id) } label: {
                        LabeledContent { Text(app.word).foregroundStyle(app.on && app.state != "ready" ? Color.warn : .secondary).lineLimit(1).fixedSize() } label: {
                            VStack(alignment: .leading, spacing: 3) { Text(app.name).lineLimit(1); Text(app.origin).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                }
            } footer: { Text(store.more.note.isEmpty ? "They give the AI more tools and your other apps. Add one here, or ask the AI in a chat to add it. Before it changes anything there, it asks you." : store.more.note).hint() }
            if store.more.connected == nil { OnyxSpinner(size: 26).frame(maxWidth: .infinity) }
            if !store.more.known.isEmpty {
                Section("Available") {
                    ForEach(store.more.known) { app in
                        if app.signIn == "own" { NavigationLink { OwnApp(app: app) } label: { row(app) } } else {
                            Button {
                                store.more.note = "Connecting \(app.name)…"
                                store.send(["op": "connectorAdd", "name": app.name, "url": app.url])
                            } label: { row(app).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).navigationTitle("MCP servers")
        .task { store.more.note = ""; store.send(["op": "connectors"]) }
    }

    private func row(_ app: KnownApp) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(app.name); Text(app.note).font(.caption).foregroundStyle(.secondary) }
    }
}

struct AppPage: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false
    @State private var keys: [String: String] = [:]

    var body: some View {
        if let app = store.more.connected?.first(where: { $0.id == id }) {
            List {
                if !app.needs.isEmpty {
                    Section {
                        ForEach(app.needs, id: \.self) { key in
                            SecureField("", text: Binding { keys[key] ?? "" } set: { keys[key] = $0 }, prompt: Text(key)).autocorrectionDisabled()
                        }
                        Button("Save and connect") {
                            store.more.note = "Connecting…"
                            store.send(["op": "connectorKeys", "id": id, "values": keys.mapValues { $0.trimmingCharacters(in: .whitespaces) }])
                            keys = [:]
                        }
                        .disabled(app.needs.contains { (keys[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty })
                    } header: { Text("Your keys") } footer: { Text("Only this server gets them. The AI never sees them.") }
                }
                Section {
                    if app.state == "keys" {} else if app.state == "own" { NavigationLink("Enter the app ID") { OwnApp(app: KnownApp(name: app.name, url: app.url, about: "", signIn: "own")) } }
                    else if app.state != "ready" { Button(app.program || app.state == "problem" ? "Try again" : "Sign in") { store.send(["op": "connectorSignIn", "id": id]) } }
                    Toggle("On", isOn: Binding { app.on } set: { store.send(["op": "connectorSet", "id": id, "on": $0]) })
                    Picker("Asks you", selection: Binding { app.ask } set: { store.send(["op": "connectorSet", "id": id, "ask": $0]) }) {
                        Text("Before it changes something").tag("changes"); Text("Every time").tag("always"); Text("Never").tag("never")
                    }
                } footer: {
                    Text(!app.problem.isEmpty ? app.problem : app.ask == "never" ? "The AI can send, change and delete things in \(app.name) without asking." : app.state == "ready" ? "The AI can use \(app.count) of it." : app.state == "keys" ? "It needs a key from you." : "Not signed in.")
                }
                Section(app.program ? "Runs on the PC" : "Address") { Text(app.source).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) }
                Section { Button("Remove", role: .destructive) { removing = true } }
                if !app.list.isEmpty {
                    Section("Tools") {
                        ForEach(app.list) { tool in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(tool.name).font(.system(size: 14, design: .monospaced))
                                Text([tool.about, tool.reads ? "" : "can change things"].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).navigationTitle(app.name)
            .confirmationDialog("Remove \(app.name)? The AI can no longer use it.", isPresented: $removing, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { store.send(["op": "connectorRemove", "id": id]); dismiss() }
            }
        }
    }
}

struct OwnApp: View {
    var app: KnownApp?
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var client = ""
    @State private var secret = ""
    private var back: String { Store.base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/connect/done" }

    var body: some View {
        Form {
            if let app {
                Section { Text(back).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) } header: { Text("Return address") } footer: {
                    Text("\(app.name) only lets registered programs in. Create an OAuth client in its developer settings, allow this return address, and enter its ID here.")
                }
            } else {
                Section {
                    TextField("", text: $url, prompt: Text("https://…/mcp, npx -y package, or JSON"), axis: .vertical).lineLimit(3...10).autocorrectionDisabled().font(.system(size: 14, design: .monospaced))
                    TextField("", text: $name, prompt: Text("Name, optional"))
                } footer: { Text("Paste its web address, its command, or the JSON settings from its page. A command runs as a program on your PC, so add only what you trust.") }
            }
            Section {
                TextField("", text: $client, prompt: Text(app == nil ? "App ID, only if it needs one" : "App ID (client ID)")).autocorrectionDisabled()
                SecureField("", text: $secret, prompt: Text("App secret, if it gives you one"))
            }
            Button("Connect") {
                store.more.note = "Connecting…"
                store.send(["op": "connectorAdd", "name": app?.name ?? name, "url": app?.url ?? url.trimmingCharacters(in: .whitespaces), "clientId": client.trimmingCharacters(in: .whitespaces), "clientSecret": secret.trimmingCharacters(in: .whitespaces)])
                secret = ""
                dismiss()
            }
            .disabled(app == nil ? url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : client.isEmpty)
        }
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .formStyle(.grouped).multilineTextAlignment(.leading).scrollContentBackground(.hidden).navigationTitle(app?.name ?? "Add an MCP server")
    }
}

// MARK: scheduled tasks

struct SchedulePage: View {
    @Environment(Store.self) private var store

    var body: some View {
        List {
            Section { NavigationLink { TaskPage(task: Planned()) } label: { Label("New task", systemImage: "plus") } } footer: {
                Text("The AI does these by itself, each time in a new chat, while the PC is on.").hint()
            }
            if let tasks = store.more.tasks {
                ForEach(tasks) { task in
                    NavigationLink { TaskPage(task: task) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.name)
                                Text(task.words + (task.problem.isEmpty ? "" : " · " + task.problem)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            Text(task.state).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } else { OnyxSpinner(size: 26).frame(maxWidth: .infinity) }
        }
        .scrollContentBackground(.hidden).navigationTitle("Scheduled")
        .task { store.send(["op": "schedule"]) }
    }
}

struct TaskPage: View {
    @State var task: Planned
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var at = Date.now
    private static let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        Form {
            Section("Name") { TextField("", text: $task.name, prompt: Text("Morning news")) }
            Section("What to do") { TextField("", text: $task.prompt, prompt: Text("Look up … and give me a short summary."), axis: .vertical).lineLimit(3...12) }
            Section {
                Picker("How often", selection: $task.when.kind.animation(.snappy)) { Text("On chosen days").tag("daily"); Text("Once").tag("once"); Text("Every few hours").tag("hours") }
                switch task.when.kind {
                case "hours": Stepper("Every \(task.when.every) \(task.when.every == 1 ? "hour" : "hours")", value: $task.when.every, in: 1...168)
                case "once": DatePicker("When", selection: $at, in: Date.now...)
                default:
                    HStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { n in
                            let on = task.when.days.contains(n)
                            Button { if on { task.when.days.remove(n) } else { task.when.days.insert(n) } } label: {
                                Text(Self.days[n]).font(.caption.weight(.medium)).foregroundStyle(on ? .black : .white).frame(maxWidth: .infinity).frame(height: 32)
                                    .background(on ? Color.white : .raised, in: .rect(cornerRadius: 9)).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    DatePicker("Time", selection: $at, displayedComponents: .hourAndMinute)
                }
            } footer: { if task.when.kind == "daily", task.when.days.isEmpty { Text("No day chosen means every day.") } }
            Section {
                Picker("Model", selection: $task.model) { ForEach(store.models) { Text($0.label).tag($0.id) } }
                Picker("Access", selection: $task.full) { Text("Folder").tag(false); Text("Full PC").tag(true) }
                Toggle("Deep research, with a report", isOn: $task.research)
            } footer: { Text(task.full ? "Full PC never asks, also when nobody is there." : "Folder asks you before anything outside its folder, and waits for your answer.") }
            Button("Save") {
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
                task.when.time = String(format: "%02d:%02d", parts.hour!, parts.minute!)
                task.when.date = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
                store.send(task.message)
                dismiss()
            }
            .disabled(task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !task.id.isEmpty {
                Section {
                    Button("Run now") { store.send(["op": "scheduleRun", "id": task.id]); dismiss() }
                    Button(task.on ? "Pause" : "Switch on") { store.send(["op": "scheduleOn", "id": task.id, "on": !task.on]); dismiss() }
                    if let thread = task.thread { Button("Open the last run") { store.panel = nil; store.show(thread) } }
                    Button("Delete", role: .destructive) { store.send(["op": "scheduleRemove", "id": task.id]); dismiss() }
                }
            }
        }
        .formStyle(.grouped).multilineTextAlignment(.leading).scrollContentBackground(.hidden).navigationTitle(task.id.isEmpty ? "New task" : "Task")
        .onAppear {
            let form = DateFormatter()
            form.locale = Locale(identifier: "en_US_POSIX"); form.dateFormat = "yyyy-MM-dd HH:mm"
            let day = task.when.kind == "once" && !task.when.date.isEmpty ? task.when.date : String(form.string(from: .now).prefix(10))
            at = form.date(from: day + " " + task.when.time) ?? .now
        }
    }
}

private extension View {
    /// The small print under a list. Lists on the Mac make it bold and cut it off otherwise.
    func hint() -> some View {
        #if os(macOS)
        font(.callout).fontWeight(.regular).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        #else
        self
        #endif
    }
}
