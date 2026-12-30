// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Your name, what the AI should know about you, and your own instructions. Kept on the PC, the same on every device.
import SwiftUI

struct Personal: Equatable {
    static let nameLimit = 60, aboutLimit = 1000, limit = 8000
    var name = "", about = "", all = "", chat = "", coding = ""

    var message: [String: Any] { ["op": "personalSet", "name": name, "about": about, "all": all, "chat": chat, "coding": coding] }

    var trimmed: Personal {
        func cut(_ text: String, _ most: Int) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(most)) }
        return Personal(name: cut(name, Self.nameLimit), about: cut(about, Self.aboutLimit), all: cut(all, Self.limit), chat: cut(chat, Self.limit), coding: cut(coding, Self.limit))
    }

    /// Puts the name into a greeting, or takes its place out when there is none.
    func fill(_ greeting: String) -> String {
        name.isEmpty ? greeting.replacing(/,?\s*\{name\}/, with: "") : greeting.replacing("{name}", with: name)
    }
}

struct PersonalPage: View {
    @Environment(Store.self) private var store
    @State private var mine = Personal()
    @State private var loaded = false

    var body: some View {
        Form {
            if loaded {
                Section("Your name") { TextField("", text: $mine.name, prompt: Text("Not given")).multilineTextAlignment(.leading).autocorrectionDisabled() }
                field("About you", $mine.about, Personal.aboutLimit, "Anything that helps it to help you.")
                field("Instructions for every chat", $mine.all, Personal.limit, "For example how long or in what tone it should answer.")
                field("Only for the chat model", $mine.chat, Personal.limit, nil)
                field("Only for the coding model", $mine.coding, Personal.limit, "They count from your next message on, in open chats too. Folder, Full PC and approvals stay as you set them.")
            } else {
                Section {} footer: { Text(store.personal == nil ? "Waiting for your PC. If this stays, it needs the newest version of Onyx." : "") }
            }
        }
        .scrollContentBackground(.hidden)
        .formStyle(.grouped)
        .navigationTitle("Personal")
        .onAppear { load(); store.send(["op": "personal"]) }
        .onChange(of: store.personal) { load() }
        .onDisappear(perform: save)
    }

    private func load() {
        guard !loaded, let saved = store.personal else { return }
        mine = saved
        loaded = true
    }

    private func save() { if loaded, mine.trimmed != store.personal { store.savePersonal(mine.trimmed) } }

    private func field(_ title: String, _ text: Binding<String>, _ most: Int, _ note: String?) -> some View {
        Section {
            TextField("", text: text, prompt: Text("Nothing"), axis: .vertical).multilineTextAlignment(.leading).lineLimit(3...12).accessibilityLabel(title)
        } header: { Text(title) } footer: {
            let left = most - text.wrappedValue.count
            if left < 200 { Text(left < 0 ? "\(-left) characters too long; the end is cut off." : "\(left) characters left").foregroundStyle(left < 0 ? Color.warn : .secondary) }
            else if let note { Text(note) }
        }
    }
}