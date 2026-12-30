// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Messages that were sent before their pictures and files were on the PC. Each stands at the end of its chat at once and goes out by itself.
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct Outgoing: Identifiable {
    let id = UUID()
    let chat: String, title: String, text: String
    var message: JSON
    var attachments: [Attachment]
    var sent = false
    var share: Double { attachments.isEmpty ? 1 : attachments.reduce(0) { $0 + ($1.going ? $1.share : 1) } / Double(attachments.count) }
    var going: Bool { attachments.contains(where: \.going) }
    var trouble: String? { attachments.compactMap(\.failed).first }
}

/// Tells how much of an upload has left this device.
final class UploadWatch: NSObject, URLSessionTaskDelegate, Sendable {
    private let told: @Sendable (Double) -> Void
    init(_ told: @escaping @Sendable (Double) -> Void) { self.told = told }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData sent: Int64, totalBytesSent all: Int64, totalBytesExpectedToSend whole: Int64) {
        if whole > 0 { told(Double(all) / Double(whole)) }
    }
}

extension Store {
    var outgoingHere: [Outgoing] { outgoing.filter { $0.chat == threadID } }

    /// The parts of a message that are on the PC already.
    static func parts(_ attachments: [Attachment], into message: inout JSON) {
        var pictures: [String] = [], files: [String] = [], stored: [String] = [], again: [String] = []
        for attachment in attachments {
            switch attachment.kind {
            case .sending, .sendingFile: break
            case .picture(let name): pictures.append(name)
            case .file(let name): files.append(name)
            case .library(let id, _): stored.append(id)
            case .media(let media): again.append(media.id)
            }
        }
        (message["images"], message["files"]) = (pictures, files)
        if !stored.isEmpty { message["library"] = stored }
        if !again.isEmpty { message["media"] = again }
    }

    /// Sends what is complete, in the order it was written.
    func sendComplete() {
        guard !unreachable else { return }
        var held: Set<String> = []
        for n in outgoing.indices where !outgoing[n].sent {
            let one = outgoing[n]
            guard !held.contains(one.chat), !one.going, one.trouble == nil else { held.insert(one.chat); continue }
            var message = one.message
            Self.parts(one.attachments, into: &message)
            send(message)
            outgoing[n].sent = true
            if one.chat == threadID { withAnimation(.snappy) { working = true }; places.answer() }
            background.began(one.chat, title: one.title)
            Task { try? await Task.sleep(for: .seconds(60)); outgoing.removeAll { $0.id == one.id } }  // normally the chat shows it long before; one that has to be opened first takes a while
        }
    }

    /// The chat itself shows it now.
    func arrived(in chat: String) { if outgoing.contains(where: { $0.sent && $0.chat == chat }) { outgoing.removeAll { $0.sent && $0.chat == chat } } }

    /// The whole chat was read again: what it has in it by now needs no second place.
    func arrived(with items: [Item], in chat: String) {
        let said = items.suffix(40).compactMap { item -> String? in
            guard case .user(let parts) = item.kind else { return nil }
            return parts.compactMap { if case .text(let words) = $0 { words } else { nil } }.joined(separator: "\n")
        }
        outgoing.removeAll { one in one.sent && one.chat == chat && (one.text.isEmpty || said.contains { $0.contains(one.text) }) }
    }

    func takeOut(_ one: Outgoing) {
        withAnimation(.snappy) { outgoing.removeAll { $0.id == one.id } }
        if draft.isEmpty { draft = one.text }
        sendComplete()
    }

    func tryAgain(_ one: Outgoing) { for piece in one.attachments where piece.failed != nil { Task { await bring(piece.id) } } }
}

struct OutgoingRows: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        ForEach(store.outgoingHere) { one in
            VStack(alignment: .trailing, spacing: 6) {
                let pictures = one.attachments.filter(\.isPicture), files = one.attachments.filter { !$0.isPicture }
                if !pictures.isEmpty {
                    HStack(spacing: 6) { ForEach(pictures) { AttachedPicture(image: $0.thumbnail, going: $0.going && $0.failed == nil, size: pictures.count > 1 ? 88 : 150) } }
                }
                ForEach(files) { file in
                    HStack(spacing: 8) {
                        if file.going, file.failed == nil { OnyxSpinner(size: 14) } else { Image(systemName: "doc") }
                        Text(file.label).lineLimit(1)
                    }
                    .font(.subheadline).bubble(theme.bubble)
                }
                if !one.text.isEmpty { Text(one.text).lineLimit(12).bubble(theme.bubble) }
                if !one.sent {
                    HStack(spacing: 12) {
                        if let trouble = one.trouble {
                            Text(trouble).foregroundStyle(Color.warn)
                            Button("Try again") { store.tryAgain(one) }
                        } else {
                            Text(one.going ? "Uploading, \(min(99, Int(one.share * 100)))%" : store.unreachable ? "Waiting for the connection" : "Waiting for the message before it").monospacedDigit()
                        }
                        Button("Cancel") { store.takeOut(one) }
                    }
                    .font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 54)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
