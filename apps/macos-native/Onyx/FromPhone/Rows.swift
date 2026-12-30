// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import SwiftUI

struct ItemView: View, Equatable {
    let item: Item
    let live: Bool
    var notes: [Remembered] = []  // saved to memory because of this message
    var card: TurnCard?           // plan, helpers and files of the turn that ends here
    @Environment(\.theme) private var theme
    @State private var expanded = false

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.live == b.live && a.notes == b.notes && a.card == b.card }

    var body: some View {
        if let card {
            VStack(alignment: .leading, spacing: 14) { content; TurnCardView(card: card) }
        } else { content }
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .user(let parts):
            VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(Array((parts.filter { !$0.isText } + parts.filter(\.isText)).enumerated()), id: \.offset) { _, part in  // the pictures above the words, as while it was sent
                    switch part {
                    case .media(let media): MediaTile(media: media)
                    case .skill(let name): Label(name == "deep-research" ? "Deep research" : name, systemImage: "sparkles").font(.footnote).foregroundStyle(.secondary)
                    case .picture: Label("Picture", systemImage: "photo").font(.subheadline).bubble(theme.bubble)
                    case .text(let text):
                        ForEach(Array(Pastes.parts(text).enumerated()), id: \.offset) { _, part in
                            switch part {
                            case .typed(let words): Text(words).bubble(theme.bubble)
                            case .pasted(let long): Pasted(text: long, color: theme.bubble)
                            }
                        }
                    }
                }
                if let versions = item.versions, !item.later { VersionSwitch(versions: versions) }
            }
            .contentShape(.rect)
            .contextMenu { userActions(parts) }
            .editOnHover(item)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 54)
            ForEach(notes) { RememberedLine(note: $0).transition(.opacity) }
            }
        case .agent(let text):
            VStack(alignment: .leading, spacing: 8) {
                MarkdownView(text: text).equatable()
                if !live && !text.isEmpty { CopyButton(text: text).font(.footnote).padding(.leading, -4) }
            }
        case let .tool(icon, title, _) where icon == Parser.compacted:
            HStack(spacing: 10) {
                Rectangle().fill(Color.line).frame(height: 1)
                Text(title).font(.caption).foregroundStyle(.secondary).fixedSize()
                Rectangle().fill(Color.line).frame(height: 1)
            }
        case let .tool(icon, title, detail):
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(.snappy(duration: 0.28)) { expanded.toggle() } } label: {
                    HStack(spacing: 8) {
                        if live, item.running { OnyxSpinner(size: 15).frame(width: 18).transition(.opacity) } else { Image(systemName: icon).frame(width: 18) }
                        Text(title).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(expanded ? 90 : 0))
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline).foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if expanded {
                    Text(detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Color.panel, in: .rect(cornerRadius: 12))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    if item.cut { Button("Show all of the output") { sharedStore.askOutput(item.id) }.font(.footnote) }
                }
                if !item.found.isEmpty { FoundRow(found: item.found) }
                ForEach(item.media) { MediaTile(media: $0) }
            }
            .clipped()
        }
    }

    @ViewBuilder private func userActions(_ parts: [Item.Part]) -> some View {
        if item.turn != nil, !item.later, sharedStore.pins != nil {
            Button(sharedStore.working ? "Stop and edit" : "Edit", systemImage: "pencil") { sharedStore.beginEdit(item) }
        }
        let text = parts.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n\n")
        if !text.isEmpty { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = Pastes.plain(text) } }
    }
}

extension View {
    func bubble(_ color: Color) -> some View { padding(.horizontal, 16).padding(.vertical, 10).background(color, in: .rect(cornerRadius: 20)) }
}

struct AskCard: View {
    let ask: Ask
    let change: Item?
    let more: Int
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        Group { if ask.isQuestion { QuestionCard(ask: ask) } else { approval } }
            .padding(16)
            .background(Color.raised, in: .rect(cornerRadius: 24))
            .sensoryFeedback(.warning, trigger: ask.id, condition: { _, _ in true })
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Allow this?").font(.headline)
                Spacer()
                if more > 0 { Text("\(more) more").font(.caption).foregroundStyle(.secondary) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ask.what).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                    if ask.isFileChange, let change, case let .tool(_, _, detail) = change.kind {
                        Text(detail).font(.system(size: 12, design: .monospaced))
                    }
                    ForEach(Array(ask.notes.enumerated()), id: \.offset) { _, note in Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 210)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { store.answer(ask, ok: false) } label: { Text("Deny").frame(maxWidth: .infinity).frame(height: 44).background(Color(hex: 0x2C2C2E), in: .capsule) }
                Button { store.answer(ask, ok: true) } label: {
                    Text("Approve once").fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 44)
                        .background(theme.accent, in: .capsule).foregroundStyle(.black)
                }
            }
            .buttonStyle(PressStyle())
        }
    }
}
