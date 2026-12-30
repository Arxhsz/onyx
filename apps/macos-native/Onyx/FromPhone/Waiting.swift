// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Messages written while the AI works: some it takes in at its next step, others wait for the end of its reply. The PC keeps them.
import SwiftUI

struct Waiting: Equatable {
    struct Message: Identifiable, Equatable { let id: String, text: String, extra: Int, joins: Bool }
    let held: Bool, messages: [Message]

    init(_ raw: [String: Any]) {
        held = raw["held"] as? Bool ?? false
        messages = (raw["items"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["id"] as? String else { return nil }
            return .init(id: id, text: $0["text"] as? String ?? "", extra: $0["extra"] as? Int ?? 0, joins: $0["joins"] as? Bool ?? false)
        }
    }
}

struct WaitingLine: View {
    @Environment(Store.self) private var store

    var body: some View {
        if let line = store.waitingLine {
            ViewThatFits(in: .vertical) {
                rows(line)
                ScrollView { rows(line) }
            }
            .frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true)
            .background(Color.raised, in: .rect(cornerRadius: 18))
        }
    }

    private func rows(_ line: Waiting) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if line.held {
                Text("On hold, because the reply was stopped").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 10)
            }
            ForEach(line.messages) { row($0) }
        }
    }

    private func row(_ message: Waiting.Message) -> some View {
        HStack(spacing: 4) {
            Image(systemName: message.joins ? "arrow.turn.down.right" : "clock").font(.footnote).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(message.text.isEmpty ? "Files" : Pastes.plain(message.text)).lineLimit(1)
                Text(message.joins ? "The AI reads it at its next step" : "Queued, sent when the reply is done").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !message.joins {
                button("arrow.up", store.working ? "Add to the reply now" : "Send now") { store.waiting(message.id, "now") }
                if message.extra == 0 { button("pencil", "Edit") { let text = [store.pastes.fold(message.text), store.draft].filter { !$0.isEmpty }.joined(separator: "\n\n"); store.pastes.known = text; store.draft = text; store.waiting(message.id, "drop") } }
                button("xmark", "Cancel") { store.waiting(message.id, "drop") }
            }
        }
        .font(.subheadline).padding(.leading, 10).padding(.trailing, 4).frame(minHeight: 48)
    }

    private func button(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { action() } } label: { Image(systemName: icon).font(.footnote.weight(.semibold)).frame(width: 34, height: 40).contentShape(.rect) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
    }
}
