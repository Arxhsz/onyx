// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Changing a message after it was sent, and going back to how the chat went before.
import SwiftUI

/// Every version of an edited message is a chat of its own.
struct Versions: Equatable {
    let at: Int, threads: [String]

    init?(_ raw: Any?) {
        guard let raw = raw as? [String: Any], let threads = raw["threads"] as? [String], threads.count > 1,
              let at = (raw["at"] as? NSNumber)?.intValue, (1...threads.count).contains(at) else { return nil }
        self.at = at; self.threads = threads
    }
}

/// The message that is being changed, and what the message box held before.
struct Editing {
    let item: Item, turn: String
    let draft: String, attachments: [Attachment]
}

struct VersionSwitch: View {
    let versions: Versions
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 0) {
            step("chevron.left", "Earlier version", versions.at - 1)
            Text("\(versions.at)/\(versions.threads.count)").monospacedDigit()
            step("chevron.right", "Later version", versions.at + 1)
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func step(_ icon: String, _ label: String, _ to: Int) -> some View {
        let there = (1...versions.threads.count).contains(to)
        return Button { store.open(versions.threads[to - 1]) } label: { Image(systemName: icon).frame(width: 34, height: 30).contentShape(.rect) }
            .buttonStyle(.plain).disabled(!there).opacity(there ? 1 : 0.3).help(label).accessibilityLabel(label)
    }
}

/// Above the message box while a sent message is being changed.
struct EditingLine: View {
    @Environment(Store.self) private var store
    var body: some View {
        HStack {
            Label("Editing your message", systemImage: "pencil").foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { store.cancelEdit() }.accessibilityLabel("Cancel editing")
        }
        .font(.subheadline).padding(.horizontal, 16).padding(.top, 12)
    }
}