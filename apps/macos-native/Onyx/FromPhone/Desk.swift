// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Beside a chat: its web pages, the code while Onyx writes it, and files to look at, each in a tab of its own. Shared with the Mac.
import AVKit
import PDFKit
import SwiftUI

struct PageTab: Identifiable, Equatable {
    let id: Int, title: String, url: String, on: Bool
    init?(_ raw: JSON) {
        guard let id = (raw["id"] as? NSNumber)?.intValue else { return nil }
        self.id = id; title = raw["title"] as? String ?? ""; url = raw["url"] as? String ?? ""; on = raw["on"] as? Bool == true
    }
    var name: String { !title.isEmpty ? title : URL(string: url)?.host() ?? "New page" }
}

struct CodeLine: Identifiable, Equatable { let id: Int, mark: Character, text: String }

/// One call of the AI: a file it writes, or a command.
struct CodePart: Identifiable, Equatable {
    let id: Int
    var title = "", path = "", isCode = false, done = false, lines: [CodeLine] = []
}

struct Look: Equatable {
    struct Entry: Identifiable, Equatable { let name: String, folder: Bool, size: Int, kind: String; var id: String { name } }
    let path: String, name: String, folder: Bool, up: String?, entries: [Entry], recent: [String], size: Int, kind: String, why: String, cut: Bool, lines: [CodeLine]

    init?(_ raw: JSON) {
        guard let path = raw["path"] as? String else { return nil }
        self.path = path; name = raw["name"] as? String ?? ""; folder = raw["folder"] as? Bool == true; up = raw["up"] as? String
        entries = (raw["items"] as? [JSON] ?? []).map { Entry(name: $0["name"] as? String ?? "", folder: $0["folder"] as? Bool == true, size: ($0["size"] as? NSNumber)?.intValue ?? 0, kind: $0["kind"] as? String ?? "") }
        recent = raw["recent"] as? [String] ?? []; size = (raw["size"] as? NSNumber)?.intValue ?? 0; kind = raw["kind"] as? String ?? ""; why = raw["why"] as? String ?? ""; cut = raw["cut"] as? Bool == true
        lines = (raw["text"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { CodeLine(id: $0.offset + 1, mark: " ", text: String($0.element)) }
    }
}

enum DeskTab: Hashable { case page, code, agents, files, file(String) }

@MainActor @Observable
final class Desk {
    var shown = DeskTab.page
    private(set) var files: [String] = []        // open tabs, by path
    private(set) var parts: [CodePart] = []
    private(set) var version = 0                 // counts up with every piece of code
    private(set) var look: [String: Look] = [:]
    private(set) var place: Look?                // the folder in the list
    private(set) var writing = false
    @ObservationIgnored private unowned let store: Store
    @ObservationIgnored private var asked: String?

    init(_ store: Store) { self.store = store }

    var unfolded: [String: Bool] = [:]           // sub-agents that the user opened or closed
    /// All sub-agents of this chat, the newest first.
    var agents: [Helper] { store.more.work.values.flatMap(\.helpers).sorted { $0.since > $1.since } }

    /// Opens the side of the chat with one sub-agent.
    func show(_ helper: Helper) {
        unfolded[helper.id] = true
        withAnimation(.snappy(duration: 0.2)) { shown = .agents }
        #if os(iOS)
        store.browsing = true
        #else
        if !sharedBrowser.shown { sharedBrowser.toggle() }
        #endif
    }

    func chatChanged() { shown = .page; files = []; parts = []; look = [:]; place = nil; writing = false }

    func receive(_ raw: JSON) {
        guard raw["threadId"] as? String == store.threadID else { return }
        if raw["type"] as? String == "look" {
            guard let now = Look(raw) else { return }
            if now.folder { place = now } else { look[now.path] = now; if now.path != asked, let asked, let at = files.firstIndex(of: asked) { files[at] = now.path; if shown == .file(asked) { shown = .file(now.path) } } }
            asked = nil
            return
        }
        if raw["first"] as? Bool == true { parts = [] }
        guard let id = (raw["id"] as? NSNumber)?.intValue, id > 0 else { writing = false; return }
        var part = parts.last?.id == id ? parts.removeLast() : CodePart(id: id)
        let keep = min((raw["keep"] as? NSNumber)?.intValue ?? 0, part.lines.count), marks = Array(raw["marks"] as? String ?? "")
        part.title = raw["title"] as? String ?? ""; part.path = raw["path"] as? String ?? ""
        part.isCode = raw["what"] as? String == "code"; part.done = raw["done"] as? Bool == true
        part.lines.removeLast(part.lines.count - keep)
        for (n, text) in (raw["lines"] as? [String] ?? []).enumerated() { part.lines.append(CodeLine(id: id * 100_000 + keep + n, mark: n < marks.count ? marks[n] : " ", text: text)) }
        parts.append(part)
        if parts.count > 30 { parts.removeFirst(parts.count - 30) }
        writing = !part.done
        version += 1
    }

    func watch(_ on: Bool) { if let id = store.threadID { store.send(["op": "watchCode", "threadId": id, "on": on]) } }

    func ask(_ path: String?) {
        guard let id = store.threadID else { return }
        var message: JSON = ["op": "look", "threadId": id]
        message["path"] = path
        store.send(message)
    }

    /// The files of a chat's project, beside that chat.
    func showProject(_ chat: String) async {
        if store.threadID != chat { store.show(chat) }
        for _ in 0..<100 where store.threadID != chat || store.loadingChat { try? await Task.sleep(for: .milliseconds(100)) }
        guard store.threadID == chat, !store.loadingChat else { return }
        #if os(iOS)
        store.drawerOpen = false
        store.browsing = true
        #else
        if !sharedBrowser.shown { sharedBrowser.toggle() }
        #endif
        shown = .files
    }

    func open(_ path: String) {
        if !files.contains(path) { files.append(path); if files.count > 8 { look[files.removeFirst()] = nil } }
        asked = path
        withAnimation(.snappy(duration: 0.2)) { shown = .file(path) }
        ask(path)
    }

    func close(_ path: String) {
        let at = files.firstIndex(of: path) ?? 0
        withAnimation(.snappy(duration: 0.2)) {
            files.removeAll { $0 == path }
            if shown == .file(path) { shown = files.isEmpty ? .files : .file(files[min(at, files.count - 1)]) }
        }
        look[path] = nil
    }

    /// The AI has changed files: what is on screen is read again.
    func changed() {
        if case .file(let path) = shown { ask(path) } else if shown == .files { ask(place?.path) }
    }

    static func last(_ path: String) -> String { path.split { $0 == "\\" || $0 == "/" }.last.map(String.init) ?? path }

    static func icon(_ kind: String, _ name: String = "") -> String {
        switch kind {
        case "folder": "folder.fill"
        case "image": "photo"
        case "video": "film"
        case "audio": "waveform"
        case "pdf": "doc.richtext"
        case "other": "doc"
        default: ["md", "txt", "log", "csv"].contains(name.split(separator: ".").last?.lowercased() ?? "") ? "doc.text" : "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// A sign-in page is on screen. Some sites turn a browser away that a program steers, so an ordinary window on the PC takes over.
struct SignInHint: View {
    let page: LiveBrowser
    @Environment(Store.self) private var store
    var body: some View {
        if !page.signin.isEmpty {
            let google = page.signin == "google", waiting = store.vault.window
            HStack(spacing: 12) {
                Image(systemName: "person.badge.key").foregroundStyle(.secondary)
                Text(waiting ? "The sign-in window is open on your PC." : google ? "Google wants an ordinary browser window for this. Onyx stays signed in afterwards." : "Refused here? Sign in in an ordinary window.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Group {
                    Menu {
                        if waiting { Button("Show it here", systemImage: Vault.hereIcon) { store.vault.signInHere(place: "page") } } else {
                            Button(Vault.here, systemImage: Vault.hereIcon) { google ? store.vault.signInHere("google", place: "page") : store.vault.signInHere(at: page.url, place: "page") }
                            Button("Sign in on the PC", systemImage: "desktopcomputer") { google ? store.vault.signIn("google") : store.vault.signIn(at: page.url) }
                        }
                    } label: {
                        Text(waiting ? "Show" : "Sign in").font(.subheadline.weight(.semibold)).foregroundStyle(google ? .black : .white).padding(.horizontal, 14).frame(height: 34).background(google ? Color.white : .white.opacity(0.12), in: .capsule).fixedSize().contentShape(.capsule)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6).background(Color.raised, in: .rect(cornerRadius: 16, style: .continuous))
        }
    }
}

// MARK: the row of tabs

struct DeskTabs: View {
    let pages: [PageTab]
    let pick: (Int) -> Void, close: (Int) -> Void, add: () -> Void
    @Environment(Store.self) private var store
    private var desk: Desk { store.desk }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { row in
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        chip("Live code", "chevron.left.forwardslash.chevron.right", desk.shown == .code, dot: store.working && desk.writing) { show(.code) }.id(DeskTab.code)
                        if pages.isEmpty { chip("Browser", "globe", desk.shown == .page) { show(.page) } }
                        ForEach(pages) { page in
                            chip(page.name, "globe", desk.shown == .page && page.on, close: { close(page.id) }) { if !page.on { pick(page.id) }; show(.page) }
                        }
                        let busy = desk.agents.count(where: \.runs)
                        chip(busy > 0 ? "Sub-agents · \(busy)" : "Sub-agents", "person.2", desk.shown == .agents, dot: busy > 0) { show(.agents) }.id(DeskTab.agents)
                        chip("Files", "folder", desk.shown == .files) { show(.files) }.id(DeskTab.files)
                        ForEach(desk.files, id: \.self) { path in
                            chip(Desk.last(path), Desk.icon(desk.look[path]?.kind ?? "text", path), desk.shown == .file(path), close: { desk.close(path) }) { show(.file(path)); desk.ask(path) }.id(DeskTab.file(path))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: desk.shown) { _, now in withAnimation(.snappy) { row.scrollTo(now) } }
                .onAppear { row.scrollTo(desk.shown) }
            }
            Menu {
                Button("New page", systemImage: "globe") { show(.page); add() }
                Button("Open a file", systemImage: "folder") { show(.files) }
            } label: { Image(systemName: "plus").font(.subheadline.weight(.semibold)).frame(width: 34, height: 34).background(Color.raised, in: .circle).contentShape(.circle) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Open a tab")
        }
    }

    private func show(_ tab: DeskTab) { withAnimation(.snappy(duration: 0.2)) { desk.shown = tab } }

    private func chip(_ name: String, _ icon: String, _ on: Bool, dot: Bool = false, close: (() -> Void)? = nil, _ then: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: then) {
                HStack(spacing: 6) {
                    Image(systemName: icon).font(.caption)
                    Text(name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130).fixedSize()
                    if dot { Circle().fill(.green).frame(width: 6, height: 6) }
                }
                .padding(.leading, 12).padding(.trailing, on && close != nil ? 4 : 12).frame(height: 34).contentShape(.rect)
            }
            .accessibilityAddTraits(on ? .isSelected : [])
            if on, let close { Button(action: close) { Image(systemName: "xmark").font(.caption2.weight(.bold)).frame(width: 28, height: 34).contentShape(.rect) }.accessibilityLabel("Close " + name) }
        }
        .buttonStyle(.plain).foregroundStyle(on ? .black : .secondary).background(on ? Color.white : Color.raised, in: .capsule)
    }
}

/// What the chosen tab shows when it is not a web page.
struct DeskBody: View {
    @Environment(Store.self) private var store
    var body: some View {
        switch store.desk.shown {
        case .page: EmptyView()
        case .code: LiveCode()
        case .agents: AgentList()
        case .files: FileList()
        case .file(let path): FilePage(path: path).id(path)
        }
    }
}

// MARK: code

/// Colors for the words of a line, without knowing the language exactly.
enum Paint {
    private static let words: Set<String> = Set("""
    abstract and as async await auto bool boolean break byte case catch char class const constexpr continue def default defer del delete do double elif else enum export extends extern false final finally float fn for from \
    func function global guard if impl implements import in include define ifdef ifndef endif pragma inline int int8_t int16_t int32_t int64_t interface internal is lambda let long match mod module mut namespace new nil none None not null \
    or override package param pass private protected protocol pub public raise ref return self short signed sizeof some static str string String struct super switch template this throw throws true True False try type typedef typename uint8_t \
    uint16_t uint32_t uint64_t union unsigned use using var virtual void volatile where while with yield
    """.split { $0 == " " || $0 == "\n" }.map(String.init))

    static func line(_ text: String) -> AttributedString {
        var out = AttributedString(), plain = "", signs = Array(text.prefix(400))[...]
        func flush() { if !plain.isEmpty { out += AttributedString(plain); plain = "" } }
        func add(_ s: String, _ color: Color) { flush(); var a = AttributedString(s); a.foregroundColor = color; out += a }
        while let c = signs.first {
            if c == "/" && signs.dropFirst().first == "/" || c == "#" && signs.dropFirst().first.map({ $0 == " " || $0 == "!" }) != false || c == "/" && signs.dropFirst().first == "*" {
                add(String(signs), .white.opacity(0.42)); return out
            }
            if c == "\"" || c == "'" || c == "`" {
                var end = signs.index(after: signs.startIndex)
                while end < signs.endIndex, signs[end] != c { end += signs[end] == "\\" ? 2 : 1 }
                end = min(end + 1, signs.endIndex)
                add(String(signs[signs.startIndex..<end]), Color(red: 0.65, green: 0.85, blue: 0.6)); signs = signs[end...]
            } else if c.isLetter || c == "_" {
                let word = String(signs.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
                if words.contains(word) { add(word, Color(red: 0.56, green: 0.72, blue: 1)) } else { plain += word }
                signs = signs.dropFirst(word.count)
            } else if c.isNumber {
                let number = String(signs.prefix { $0.isLetter || $0.isNumber || $0 == "." })
                add(number, Color(red: 0.95, green: 0.74, blue: 0.5)); signs = signs.dropFirst(number.count)
            } else { plain.append(c); signs = signs.dropFirst() }
        }
        flush()
        return out
    }
}

private struct CodeRow: View, Equatable {
    let line: CodeLine, number: Int?, wide: CGFloat
    nonisolated static func == (a: Self, b: Self) -> Bool { a.line == b.line && a.number == b.number && a.wide == b.wide }
    var body: some View {
        if line.mark == "~" {
            HStack(spacing: 8) { Rectangle().fill(.white.opacity(0.12)).frame(height: 1); if !line.text.isEmpty { Text(line.text).font(.caption).foregroundStyle(.secondary).fixedSize() }; Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }.padding(.vertical, 6)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(number.map(String.init) ?? (line.mark == " " ? "" : String(line.mark))).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(line.mark == "+" ? .green : line.mark == "-" ? .red : .white.opacity(0.3)).frame(width: wide, alignment: .trailing)
                Text(Paint.line(line.text.isEmpty ? " " : line.text)).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(.white.opacity(line.mark == "-" ? 0.5 : 0.9))
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.trailing, 10).padding(.vertical, 1.5)
            .background(line.mark == "+" ? Color.green.opacity(0.1) : line.mark == "-" ? Color.red.opacity(0.1) : .clear)
        }
    }
}

private struct LiveCode: View {
    @Environment(Store.self) private var store
    @State private var spot = ScrollPosition(edge: .bottom)
    @State private var follow = true
    private var desk: Desk { store.desk }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if desk.parts.isEmpty {
                DeskHint(icon: "chevron.left.forwardslash.chevron.right", title: "No code yet", words: "When Onyx writes code or runs a command in this chat, you see it here, line by line.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(desk.parts) { part in
                            Section { ForEach(part.lines) { CodeRow(line: $0, number: nil, wide: 16).equatable() }; Color.clear.frame(height: 14) } header: { head(part) }
                        }
                    }
                    .padding(.bottom, 10)
                }
                .scrollPosition($spot).defaultScrollAnchor(.bottom)
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY < 60 } action: { _, end in if end { follow = true } }
                .onScrollPhaseChange { _, phase in if phase == .interacting { follow = false } }
                .onChange(of: desk.version) { if follow { spot.scrollTo(edge: .bottom) } }
                if !follow {
                    Button { follow = true; withAnimation(.snappy) { spot.scrollTo(edge: .bottom) } } label: { Label("Follow", systemImage: "arrow.down").font(.subheadline.weight(.semibold)).foregroundStyle(.black).padding(.horizontal, 14).frame(height: 36).background(.white, in: .capsule) }
                        .buttonStyle(.plain).padding(12).transition(.opacity)
                }
            }
        }
        .onAppear { desk.watch(true) }
        .onDisappear { desk.watch(false) }
    }

    private func head(_ part: CodePart) -> some View {
        Button { if !part.path.isEmpty { desk.open(part.path) } } label: {
            HStack(spacing: 8) {
                Image(systemName: part.isCode ? "doc.text" : "terminal").font(.caption).foregroundStyle(.secondary)
                Text(part.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                let plus = part.lines.count { $0.mark == "+" }, minus = part.lines.count { $0.mark == "-" }
                if plus > 0 { Text("+\(plus)").font(.caption.monospacedDigit()).foregroundStyle(.green) }
                if minus > 0 { Text("\u{2212}\(minus)").font(.caption.monospacedDigit()).foregroundStyle(.red) }
                Spacer(minLength: 4)
                if !part.done, store.working { OnyxSpinner(size: 15) } else if !part.path.isEmpty { Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).frame(height: 36).frame(maxWidth: .infinity).background(Color(white: 0.11)).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: sub-agents

/// What each sub-agent of the chat does, step by step, and what it reported.
private struct AgentList: View {
    @Environment(Store.self) private var store

    var body: some View {
        let all = store.desk.agents, now = all.filter(\.runs), over = all.filter { !$0.runs }
        if all.isEmpty {
            DeskHint(icon: "person.2", title: "No sub-agents yet", words: "Onyx starts them by itself when a part of a task stands alone, or when you ask for them. You can watch each one here.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !now.isEmpty { title("Working now · \(now.count)"); ForEach(now) { AgentCard(helper: $0) } }
                    if !over.isEmpty { title("Finished · \(over.count)"); ForEach(over) { AgentCard(helper: $0) } }
                }
                .padding(12)
            }
            .animation(.snappy, value: all)
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 4) }
}

private struct AgentCard: View {
    let helper: Helper
    @Environment(Store.self) private var store

    var body: some View {
        let open = store.desk.unfolded[helper.id] ?? helper.runs
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { withAnimation(.snappy) { store.desk.unfolded[helper.id] = !open } } label: {
                    HStack(spacing: 10) {
                        HelperMark(state: helper.state, size: 19).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(helper.title).font(.subheadline.weight(.semibold))
                            HStack(spacing: 4) {
                                Text((helper.title == helper.kind ? "" : helper.kind + " · ") + "\(helper.steps) \(helper.steps == 1 ? "step" : "steps")")
                                if helper.since > 0 {
                                    Text("·")
                                    let began = Date(timeIntervalSince1970: helper.since)
                                    if helper.runs { Text(began, style: .timer).monospacedDigit() }
                                    else if let end = helper.until { Text(Duration.seconds(max(0, end - helper.since)), format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow)) }
                                }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityValue(helper.words)
                if helper.runs { HelperStop(helper: helper) }
            }
            if open {
                part("Task") { Text(helper.task).font(.footnote).lineLimit(8).textSelection(.enabled) }
                if !helper.log.isEmpty || helper.runs {
                    part("What it does") {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(helper.log.enumerated()), id: \.offset) { _, row in step(row.text, row.state) }
                            if helper.runs, !helper.log.contains(where: { $0.state == "now" }) { step(helper.words, helper.state) }
                        }
                    }
                }
                if !helper.report.isEmpty { part(helper.runs ? "What it says" : "Report") { MarkdownView(text: helper.report).equatable().font(.footnote) } }
            } else {
                Text(helper.runs || helper.result.isEmpty ? helper.words : helper.result).font(.footnote).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 32)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.raised.opacity(0.6), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private func step(_ text: String, _ state: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            HelperMark(state: state, size: 14).frame(width: 16, height: 14)
            Text(text).font(.footnote).foregroundStyle(["now", "working", "waiting"].contains(state) ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary); content() }.padding(.leading, 2).padding(.top, 2)
    }
}

struct DeskHint: View {
    let icon: String, title: String, words: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 28, weight: .light)).foregroundStyle(.secondary).padding(.bottom, 4)
            Text(title).font(.title3.weight(.semibold))
            Text(words).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: files

private struct FileList: View {
    @Environment(Store.self) private var store
    private var desk: Desk { store.desk }

    var body: some View {
        Group {
            if let place = desk.place, !place.why.isEmpty { DeskHint(icon: "folder", title: "No files here", words: place.why) }
            else if let place = desk.place {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !place.recent.isEmpty {
                            title("Written by Onyx")
                            ForEach(place.recent, id: \.self) { path in row(Desk.icon("text", path), Desk.last(path), nil) { desk.open(path) } }
                        }
                        title(place.name)
                        if let up = place.up { row("arrow.up", "Back", nil) { desk.ask(up) } }
                        ForEach(place.entries) { one in
                            row(Desk.icon(one.kind, one.name), one.name, one.folder ? nil : one.size) {
                                let path = place.path + (place.path.hasSuffix("\\") ? "" : "\\") + one.name
                                one.folder ? desk.ask(path) : desk.open(path)
                            }
                        }
                        if place.entries.isEmpty { Text("This folder is empty.").font(.subheadline).foregroundStyle(.secondary).padding(16) }
                    }
                    .padding(.vertical, 8)
                }
                .id(place.path)
            } else { OnyxSpinner(size: 28).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .onAppear { desk.ask(desk.place?.why.isEmpty == true ? desk.place?.path : nil) }
    }

    private func title(_ text: String) -> some View { Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4) }

    private func row(_ icon: String, _ name: String, _ size: Int?, _ then: @escaping () -> Void) -> some View {
        Button(action: then) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.subheadline).foregroundStyle(.secondary).frame(width: 22)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if let size { Text(Int64(size), format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 16).frame(minHeight: 42).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct FilePage: View {
    let path: String
    @Environment(Store.self) private var store
    @State private var loaded: URL?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var zoom = 1.0
    private var file: Look? { store.desk.look[path] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                if let file, ["html", "htm", "svg", "md"].contains(file.name.split(separator: ".").last?.lowercased() ?? "") {
                    Button("Show as a page") { store.desk.shown = .page; store.more.preview(file: path) }.font(.caption.weight(.semibold)).buttonStyle(.plain)
                }
                if let file, file.kind == "text" {
                    Button { copy(file.lines.map(\.text).joined(separator: "\n")) } label: { Image(systemName: "doc.on.doc").font(.caption).frame(width: 30, height: 30).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Copy all")
                } else if let loaded { ShareLink(item: loaded) { Image(systemName: "square.and.arrow.up").font(.caption).frame(width: 30, height: 30).contentShape(.rect) }.buttonStyle(.plain) }
            }
            .padding(.leading, 14).padding(.trailing, 8).frame(height: 36).background(Color(white: 0.11))
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: file?.kind) { await load() }
        .onDisappear { player?.pause() }
    }

    @ViewBuilder private var content: some View {
        if let file {
            switch file.kind {
            case "text":
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(file.lines) { CodeRow(line: $0, number: $0.id, wide: CGFloat(String(file.lines.count).count) * 7 + 8).equatable() }
                        if file.cut { Text("The file goes on. Only its beginning is shown.").font(.footnote).foregroundStyle(.secondary).padding(16) }
                    }
                    .padding(.vertical, 8).textSelection(.enabled)
                }
            case "gone": DeskHint(icon: "doc", title: "It did not open", words: file.why)
            case "other": DeskHint(icon: "doc", title: "No preview", words: "This kind of file cannot be shown here.")
            case _ where failed: DeskHint(icon: "exclamationmark.triangle", title: "It did not open", words: "The file could not be loaded from your PC.")
            case "video", "audio": if let player { VideoPlayer(player: player) } else { OnyxSpinner(size: 28) }
            case "pdf": if let loaded { PDFPage(url: loaded) } else { OnyxSpinner(size: 28) }
            default:
                if let loaded, let image = UIImage(contentsOfFile: loaded.path) {
                    ScrollView([.horizontal, .vertical]) { Image(uiImage: image).resizable().scaledToFit().containerRelativeFrame([.horizontal, .vertical]) { size, _ in size * zoom } }
                        .gesture(MagnifyGesture().onChanged { zoom = min(max($0.magnification, 1), 6) }).onTapGesture(count: 2) { withAnimation(.snappy) { zoom = zoom > 1 ? 1 : 2.5 } }
                } else { OnyxSpinner(size: 28) }
            }
        } else { OnyxSpinner(size: 28) }
    }

    private func load() async {
        guard let file, !["text", "other", "gone"].contains(file.kind), loaded == nil, player == nil, let id = store.threadID else { return }
        let ask = store.fileRequest(id, path)
        if ["video", "audio"].contains(file.kind), let url = ask.url {
            player = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ask.allHTTPHeaderFields ?? [:]])))
            return
        }
        guard let (place, answer) = try? await store.download(ask), (answer as? HTTPURLResponse)?.statusCode == 200 else { failed = true; return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "desk/" + UUID().uuidString), target = folder.appending(path: file.name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: place, to: target)
            loaded = target
        } catch { failed = true }
    }

    private func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

#if os(iOS)
private struct PDFPage: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView { let v = PDFView(); v.autoScales = true; v.backgroundColor = .black; v.document = PDFDocument(url: url); return v }
    func updateUIView(_ view: PDFView, context: Context) {}
}
#else
private struct PDFPage: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView { let v = PDFView(); v.autoScales = true; v.backgroundColor = .black; v.document = PDFDocument(url: url); return v }
    func updateNSView(_ view: PDFView, context: Context) {}
}
#endif
