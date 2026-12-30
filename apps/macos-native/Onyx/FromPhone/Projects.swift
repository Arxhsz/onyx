// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Projects: chats around one folder on the PC. What the chats make goes into it by itself.
import SwiftUI
import UniformTypeIdentifiers

struct Project: Identifiable, Equatable {
    let id: String, name: String, folder: String, about: String, chats: [String], there: Bool

    init(_ raw: JSON) {
        let text = { (key: String) in raw[key] as? String ?? "" }
        id = text("id"); name = text("name"); folder = text("folder"); about = text("about")
        chats = raw["chats"] as? [String] ?? []; there = raw["there"] as? Bool ?? true
    }
}

struct ProjectFile: Equatable { let name: String, size: Int64 }

@MainActor @Observable
final class Projects {
    enum Sheet: Identifiable, Equatable {
        case new(chat: String?), edit(String), move(Chat)
        var id: String { switch self { case .new: "new"; case .edit(let id): id; case .move(let chat): "move " + chat.id } }
    }

    var all: [Project]?          // nothing until the PC says that it knows projects
    var usual = ""
    var open: Set<String> = []
    var files: [String: [ProjectFile]] = [:]
    var older: [String: [Chat]] = [:]  // chats that are not in the list any more
    var sheet: Sheet?

    @ObservationIgnored private unowned let store: Store
    init(_ store: Store) { self.store = store }

    func of(_ chat: String) -> Project? { all?.first { $0.chats.contains(chat) } }

    func chats(_ project: Project) -> [Chat] {
        let known = store.chats + (older[project.id] ?? []), pins = store.pins?.chats ?? []
        return project.chats.filter { !pins.contains($0) }.compactMap { id in known.first { $0.id == id } }.sorted { $0.updated > $1.updated }
    }

    func receive(_ type: String, _ msg: JSON) {
        let id = msg["id"] as? String ?? ""
        switch type {
        case "projects": withAnimation(.snappy) { usual = msg["usual"] as? String ?? ""; all = (msg["projects"] as? [JSON] ?? []).map(Project.init) }
        case "project":
            withAnimation(.snappy) {
                files[id] = (msg["files"] as? [JSON] ?? []).map { ProjectFile(name: $0["name"] as? String ?? "", size: ($0["size"] as? NSNumber)?.int64Value ?? 0) }
                older[id] = Parser.chats(msg["threads"] as? [JSON] ?? [])
            }
        case "projectMade":
            let moved: Bool = if case .new(let chat?) = sheet { !chat.isEmpty } else { false }
            open.insert(id); sheet = nil
            if !moved { start(id) }
        default: break
        }
    }

    func toggle(_ id: String) {
        withAnimation(.snappy) { if open.remove(id) == nil { open.insert(id); look(id) } }
    }
    func look(_ id: String) { store.send(["op": "projectOpen", "id": id]) }
    func start(_ id: String) {
        open.insert(id)
        store.showImages = false; store.drawerOpen = false
        store.newChat(in: nil, project: id)
    }
    func put(_ chat: String, into id: String?) { store.send(["op": "projectChat", "threadId": chat, "id": id ?? NSNull()]) }
    func remove(_ id: String) { store.send(["op": "projectRemove", "id": id]) }
    func add(_ urls: [URL], to id: String) async {
        var names: [String] = []
        for url in urls { if let name = await store.uploadFile(url) { names.append(name) } }
        guard !names.isEmpty else { return }
        store.send(["op": "projectAdd", "id": id, "files": names]); look(id)
    }
}

/// The part of the chat list with the projects. `row` draws a chat the way the list does.
struct ProjectRows<Row: View>: View {
    let row: (Chat) -> Row
    @Environment(Store.self) private var store
    @State private var removing: Project?
    #if os(macOS)
    private let height: CGFloat = 32, inset: CGFloat = 10
    #else
    private let height: CGFloat = 44, inset: CGFloat = 12
    #endif

    var body: some View {
        let projects = store.projects
        if let all = projects.all {
            HStack {
                Text("Projects").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { projects.sheet = .new(chat: nil) } label: { Image(systemName: "plus").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(width: 34, height: 26).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("New project")
            }
            .padding(.leading, inset).padding(.trailing, 4).padding(.top, 12)
            if all.isEmpty {
                Button { projects.sheet = .new(chat: nil) } label: { line("New project", "folder.badge.plus") }.buttonStyle(.plain)
            }
            ForEach(all) { project in
                let open = projects.open.contains(project.id)
                let ticked = store.selecting.projects.contains(project.id)
                HStack(spacing: 0) {
                    if store.selecting.on {
                        Button { store.selecting.toggle(project: project.id) } label: { Tick(on: ticked).frame(width: 36, height: height).contentShape(.rect) }
                            .buttonStyle(.plain).accessibilityLabel("Select " + project.name).accessibilityAddTraits(ticked ? .isSelected : [])
                    }
                    Button { projects.toggle(project.id) } label: { line(project.name, open ? "folder.fill" : "folder") }.buttonStyle(.plain)
                    if !open { state(project) }
                    if !store.selecting.on { Button { projects.start(project.id) } label: { Image(systemName: "square.and.pencil").font(.footnote).foregroundStyle(.secondary).frame(width: 34, height: height).contentShape(.rect) }
                        .buttonStyle(.plain).accessibilityLabel("New chat in " + project.name) }
                }
                .padding(.trailing, 4)
                .contextMenu {
                    Button("Select", systemImage: "checkmark.circle") { store.selecting.start(); store.selecting.toggle(project: project.id) }
                    Button("New chat", systemImage: "square.and.pencil") { projects.start(project.id) }
                    Button("Files and settings", systemImage: "folder.badge.gearshape") { projects.sheet = .edit(project.id) }
                    Button("Remove project", systemImage: "minus.circle", role: .destructive) { removing = project }
                }
                if open {
                    let chats = projects.chats(project)
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(chats) { row($0) }
                        if chats.isEmpty { Text("No chats yet").font(.footnote).foregroundStyle(.secondary).padding(.leading, inset + 20).padding(.vertical, 6) }
                    }
                    .padding(.leading, 14).transition(.opacity)
                }
            }
            .confirmationDialog("Remove \"\(removing?.name ?? "")\" from the list? Its chats stay, and so does the folder with all files.",
                                isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { project in
                Button("Remove", role: .destructive) { projects.remove(project.id) }
            }
        }
    }

    private func line(_ name: String, _ icon: String) -> some View {
        HStack(spacing: 10) { Image(systemName: icon).frame(width: 22); Text(name).lineLimit(1); Spacer(minLength: 0) }
            .padding(.leading, inset).frame(height: height).contentShape(.rect)
    }

    @ViewBuilder private func state(_ project: Project) -> some View {
        if project.chats.contains(where: store.waiting.contains) { Circle().fill(Color.warn).frame(width: 8, height: 8).accessibilityLabel("Needs approval") }
        else if project.chats.contains(where: store.busy.contains) { OnyxSpinner(size: 15) }
        else if project.chats.contains(where: store.unread.contains) { Circle().fill(.white).frame(width: 8, height: 8).accessibilityLabel("New reply") }
    }
}

struct ProjectSheet: View {
    let sheet: Projects.Sheet
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var about = ""
    @State private var own = false
    @State private var place = ""
    @State private var looking = false
    @State private var picking = false
    @State private var sending = false
    private var projects: Projects { store.projects }

    var body: some View {
        NavigationStack {
            Form {
                if !store.notice.isEmpty { Section { Text(store.notice).font(.footnote).foregroundStyle(Color.warn) } }
                switch sheet {
                case .new(let chat): making(chat)
                case .edit(let id): if let project = projects.all?.first(where: { $0.id == id }) { editing(project) }
                case .move(let chat): moving(chat)
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            .navigationTitle(title)
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() } } }
        }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(width: 480, height: 540)
        #endif
        .onAppear(perform: begin)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .edit(let id) = sheet, let urls = try? result.get() else { return }
            Task { sending = true; await projects.add(urls, to: id); sending = false }
        }
    }

    private var title: String {
        switch sheet {
        case .new: "New project"
        case .edit(let id): projects.all?.first { $0.id == id }?.name ?? "Project"
        case .move: "Move to a project"
        }
    }

    private func begin() {
        store.notice = ""
        place = projects.usual
        if case .edit(let id) = sheet, let project = projects.all?.first(where: { $0.id == id }) { name = project.name; about = project.about; projects.look(id) }
    }

    /// Changes to a project are kept when the page closes.
    private func save() {
        guard case .edit(let id) = sheet, let old = projects.all?.first(where: { $0.id == id }) else { return }
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !new.isEmpty, new != old.name || about != old.about { store.send(["op": "projectEdit", "id": id, "name": new, "about": about]) }
    }

    @ViewBuilder private func making(_ chat: String?) -> some View {
        Section("Name") { TextField("", text: $name, prompt: Text("Tea shop")) }
        Section {
            Picker("Folder", selection: $own) { Text("New folder").tag(false); Text("One I have").tag(true) }.pickerStyle(.segmented).labelsHidden()
            Button { looking.toggle(); if looking { store.browse(own ? "" : place, on: nil) } } label: {
                HStack {
                    Text(place.isEmpty ? "Pick a folder" : own ? place : "In " + place).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                    Spacer()
                    Text(looking ? "Done" : "Choose")
                }
            }
            .buttonStyle(.plain)
            if looking { folders }
        } header: { Text("Folder on your PC") }
        .onChange(of: own) { place = own ? "" : projects.usual; looking = own; if own { store.browse("", on: nil) } }
        Section("What the AI should know") { TextField("", text: $about, prompt: Text("What it is about, and how you want things done"), axis: .vertical).lineLimit(3...8) }
        Section {
            Button("Create project") {
                store.notice = ""
                var message: JSON = ["op": "projectNew", "name": name.trimmingCharacters(in: .whitespacesAndNewlines), "about": about]
                message["threadId"] = chat
                if own { message["folder"] = place } else if place != projects.usual { message["inside"] = place }
                store.send(message)
            }
            .disabled(own ? place.isEmpty : name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder private var folders: some View {
        if let here = store.directory {
            Group {
                if let parent = here.parent { folder("Back", "chevron.left", parent) }
                ForEach(here.shortcuts, id: \.self) { folder(Parser.lastPart($0), "star", $0) }
                ForEach(here.folders, id: \.self) { folder(here.path.isEmpty ? $0 : Parser.lastPart($0), here.path.isEmpty ? "internaldrive" : "folder", $0) }
            }
            .onChange(of: here.path, initial: true) { place = here.path }
        } else { OnyxSpinner(size: 24).frame(maxWidth: .infinity) }
    }
    private func folder(_ name: String, _ icon: String, _ path: String) -> some View {
        Button { store.browse(path, on: nil) } label: { Label(name, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain)
    }

    @ViewBuilder private func editing(_ project: Project) -> some View {
        if !project.there { Section { Text("The folder of this project is not there any more.").foregroundStyle(Color.warn) } }
        Section("Name") { TextField("", text: $name) }
        Section("What the AI should know") { TextField("", text: $about, prompt: Text("What it is about, and how you want things done"), axis: .vertical).lineLimit(3...10) }
        Section {
            Button { picking = true } label: { HStack { Label("Add files", systemImage: "plus"); Spacer(); if sending { OnyxSpinner(size: 16) } } }.disabled(sending)
            if let files = projects.files[project.id] {
                if files.isEmpty { Text("Nothing in it yet. What the chats of this project make goes in here.").foregroundStyle(.secondary) }
                ForEach(files.prefix(100), id: \.name) { file in
                    HStack { Text(file.name).lineLimit(1).truncationMode(.middle); Spacer(); Text(file.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary) }.font(.subheadline)
                }
            } else { OnyxSpinner(size: 20) }
        } header: { Text("Files") } footer: { Text(project.folder) }
    }

    @ViewBuilder private func moving(_ chat: Chat) -> some View {
        let now = projects.of(chat.id)
        Section {
            ForEach(projects.all ?? []) { project in
                Button { projects.put(chat.id, into: project.id); dismiss() } label: {
                    HStack { Label(project.name, systemImage: "folder"); Spacer(); if project.id == now?.id { Image(systemName: "checkmark") } }.contentShape(.rect)
                }
            }
            Button { projects.sheet = .new(chat: chat.id) } label: { Label("New project", systemImage: "folder.badge.plus") }
            if now != nil { Button { projects.put(chat.id, into: nil); dismiss() } label: { Label("Take out of the project", systemImage: "minus.circle") } }
        } footer: { Text("From its next message on, the chat works in the folder of the project.") }
        .buttonStyle(.plain)
    }
}

/// What every chat may do; the PC keeps it for all devices.
struct Rights: Equatable {
    var browser = "folder", web = true, helpers = true
    /// What Full PC does without asking, and administrator rights: nil on a PC that does not know these yet.
    var free: [String: Bool] = [:], admin: String?
    static let kinds = [("delete", "Delete files"), ("install", "Install and remove programs"), ("system", "Change Windows settings"), ("close", "Close programs, restart, shut down"), ("control", "Use the mouse and keyboard")]
    init?(_ raw: Any?) {
        guard let raw = raw as? JSON else { return nil }
        browser = raw["browser"] as? String ?? "folder"; web = raw["web"] as? Bool ?? true; helpers = raw["helpers"] as? Bool ?? true
        admin = raw["admin"] as? String
        for (key, _) in Self.kinds { free[key] = raw[key] as? Bool ?? true }
    }
    /// Without the administrator rights: those change only through their own question.
    var message: JSON { ["op": "settings", "rights": (["browser": browser, "web": web, "helpers": helpers] as JSON).merging(admin == nil ? [:] : free) { $1 }] }
}

struct RightsSection: View {
    @Environment(Store.self) private var store
    @State private var wanted: String?

    var body: some View {
        if let rights = store.rights {
            Section {
                Picker("Ask before it buys, sends or deletes in its browser", selection: bind(rights, \.browser)) {
                    Text("Not in Full PC").tag("folder"); Text("Always").tag("always"); Text("Never").tag("never")
                }
                Toggle("Search the web and open pages", isOn: bind(rights, \.web))
                Toggle("Start sub-agents for parts of a task", isOn: bind(rights, \.helpers))
            } header: { Text("Permissions") } footer: { Text("These apply on all your devices, from the next message on.") }
            if let admin = rights.admin {
                Section {
                    ForEach(Rights.kinds, id: \.0) { key, label in
                        Toggle(label, isOn: Binding { rights.free[key] ?? true } set: { on in
                            var new = rights
                            new.free[key] = on
                            store.rights = new; store.send(new.message)
                        })
                    }
                } header: { Text("Full PC does without asking") } footer: {
                    Text("Switched off, it asks you first. A command is judged by its words, so this does not stop a script that does it later. For chats on the PC.")
                }
                Section {
                    Picker("Administrator rights", selection: Binding { admin } set: { to in
                        if to == "off" || admin == "free" { give(to) } else if to != admin { wanted = to }
                    }) { Text("Off").tag("off"); Text("Ask each time").tag("ask"); Text("Without asking").tag("free") }
                    .confirmationDialog("Give the AI administrator rights?", isPresented: Binding { wanted != nil } set: { if !$0 { wanted = nil } }, titleVisibility: .visible, presenting: wanted) { to in
                        Button(to == "free" ? "Allow without asking" : "Allow, ask each time") { give(to) }
                    } message: { _ in
                        Text("The AI can then change everything on the PC, and a web page or file that tricks it could too. Programs that run under your account could also use the helper."
                             + (admin == "off" ? " Windows asks once on the PC. Click Yes there." : ""))
                    }
                } footer: { Text("In Full PC the AI runs commands as administrator without a Windows prompt. Turning off protection, erasing disks and changing accounts always asks. Every command is written down on the PC.") }
            }
        }
    }

    private func give(_ to: String) { store.send(["op": "settings", "rights": ["admin": to] as JSON]) }

    private func bind<T>(_ rights: Rights, _ key: WritableKeyPath<Rights, T>) -> Binding<T> {
        Binding { rights[keyPath: key] } set: { value in
            var new = rights
            new[keyPath: key] = value
            store.rights = new; store.send(new.message)
        }
    }
}
