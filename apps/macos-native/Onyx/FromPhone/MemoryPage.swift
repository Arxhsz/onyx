// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// What all chats and both models remember about you. Kept on the PC.
import SwiftUI

struct Memory: Equatable {
    struct Note: Identifiable, Equatable {
        let id: String, text: String, chat: String, thread: String?, by: String
        let at: Date
    }
    var on: Bool, notes: [Note]

    init(_ raw: [String: Any]) {
        on = raw["on"] as? Bool ?? true
        notes = (raw["notes"] as? [[String: Any]] ?? []).compactMap { n in
            guard let id = n["id"] as? String, let text = n["text"] as? String else { return nil }
            return Note(id: id, text: text, chat: n["chat"] as? String ?? "", thread: n["threadId"] as? String, by: n["by"] as? String ?? "", at: Date(timeIntervalSince1970: (n["at"] as? NSNumber)?.doubleValue ?? 0))
        }
    }
}

/// 'Saved to memory', shown under the message it belongs to.
struct Remembered: Equatable, Identifiable { let id: String, text: String; var forgot = false; var turn: String? }

struct MemoryPage: View {
    @Environment(Store.self) private var store
    @State private var search = ""
    @State private var editing: NoteDraft?
    @State private var clearing = false

    private var shown: [Memory.Note] {
        let all = store.memory?.notes ?? []
        return search.isEmpty ? all : all.filter { ($0.text + " " + $0.chat).localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if let memory = store.memory {
                Section {
                    Toggle("Remember things", isOn: Binding { memory.on } set: { store.send(["op": "memorySwitch", "on": $0]) })
                } footer: { Text("Short notes that all your chats, both models and all your devices share. Passwords and codes are never kept here.") }
                Section {
                    Button { editing = NoteDraft(note: nil) } label: { Label("Add a note", systemImage: "plus") }
                    ForEach(shown) { note in
                        Button { editing = NoteDraft(note: note) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(note.text)
                                Text((note.by == "you" ? "By you, " : note.chat.isEmpty ? "" : note.chat + ", ") + note.at.formatted(.dateTime.day().month())).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .swipeActions { Button("Delete", role: .destructive) { store.send(["op": "memoryForget", "id": note.id]) } }
                        .contextMenu {
                            if let thread = note.thread { Button("Open its chat", systemImage: "bubble.left") { store.panel = nil; store.show(thread) } }
                            Button("Delete", systemImage: "trash", role: .destructive) { store.send(["op": "memoryForget", "id": note.id]) }.tint(.red)
                        }
                    }
                    if shown.isEmpty { Text(search.isEmpty ? "Nothing remembered yet." : "Nothing found.").foregroundStyle(.secondary) }
                }
                if !memory.notes.isEmpty { Section { Button("Delete all", role: .destructive) { clearing = true } } }
            } else { Text("Waiting for your PC. If this stays, it needs the newest version of Onyx.").foregroundStyle(.secondary) }
        }
        .scrollContentBackground(.hidden)
        .searchable(text: $search, prompt: "Search")
        .navigationTitle("Memory")
        .animation(.snappy, value: store.memory)
        .task { store.send(["op": "memory"]) }
        .sheet(item: $editing) { NoteEditor(draft: $0) }
        .confirmationDialog("Delete all \(store.memory?.notes.count ?? 0) notes? This cannot be undone.", isPresented: $clearing, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { store.send(["op": "memoryClear"]) }
        }
    }
}

/// A note that is being written or changed. No note means a new one.
struct NoteDraft: Identifiable { let id = UUID(); let note: Memory.Note? }

/// The whole note in one roomy box.
struct NoteEditor: View {
    let draft: NoteDraft
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var words: String
    @FocusState private var writing: Bool
    private static let most = 300  // the server keeps no more

    init(draft: NoteDraft) {
        self.draft = draft
        _words = State(initialValue: draft.note?.text ?? "")
    }

    private var clean: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var changed: Bool { clean != (draft.note?.text ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).foregroundStyle(.secondary)
                Spacer()
                Button(action: save) {
                    Text("Save").fontWeight(.semibold).foregroundStyle(.black).padding(.horizontal, 18).frame(height: 36).background(.white, in: .capsule).contentShape(.capsule)
                }
                .keyboardShortcut(.return, modifiers: .command).disabled(clean.isEmpty || !changed).opacity(clean.isEmpty || !changed ? 0.35 : 1)
            }
            .overlay { Text(draft.note == nil ? "New note" : "Edit note").font(.headline) }
            TextEditor(text: $words).font(.title3).lineSpacing(4).scrollContentBackground(.hidden).focused($writing)
                .overlay(alignment: .topLeading) {
                    if words.isEmpty { Text("Something Onyx should know").font(.title3).foregroundStyle(.tertiary).padding(.leading, 5).padding(.top, 8).allowsHitTesting(false) }
                }
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.raised, in: .rect(cornerRadius: 20, style: .continuous))
            HStack {
                if let note = draft.note {
                    Button("Delete", systemImage: "trash", role: .destructive) { store.send(["op": "memoryForget", "id": note.id]); dismiss() }.foregroundStyle(.red)
                }
                Spacer()
                Text("\(words.count) of \(Self.most)").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain).padding(20)
        #if os(macOS)
        .frame(width: 560, height: 380)
        #endif
        .background(Color.black)
        .presentationDetents([.large])
        .interactiveDismissDisabled(changed)
        .onChange(of: words) { if words.count > Self.most { words = String(words.prefix(Self.most)) } }
        .onAppear { writing = true }
    }

    private func save() {
        var message: [String: Any] = ["op": "memorySet", "text": clean]
        if let note = draft.note { message["id"] = note.id }
        store.send(message)
        dismiss()
    }
}

struct RememberedLine: View {
    let note: Remembered
    @Environment(Store.self) private var store
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: note.forgot ? "minus.circle" : "checkmark.circle")
            Text((note.forgot ? "Removed from memory: " : "Saved to memory: ") + note.text).lineLimit(2)
            Spacer(minLength: 4)
            Button("Undo") { store.undo(note) }.foregroundStyle(.primary).help("Undo remembering").accessibilityLabel("Undo remembering")
        }
        .font(.footnote).foregroundStyle(.secondary)
    }
}