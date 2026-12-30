// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Pictures the AI found on the web, in a row inside the chat. They come from the PC; this device never opens the foreign addresses by itself.
import SwiftUI

struct Found: Equatable, Identifiable {
    let media: Media
    let title: String, site: String
    let link: URL?
    var direct: URL?             // looked up by this device itself, so it is not on the PC
    var id: String { media.id }

    static func list(_ raw: Any?) -> [Found] {
        (raw as? [[String: Any]] ?? []).compactMap { one in
            guard let id = one["media"] as? String else { return nil }
            let number = { (key: String) in (one[key] as? NSNumber)?.doubleValue ?? 0 }
            let link = (one["link"] as? String).flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            let title = one["title"] as? String ?? ""
            return Found(media: Media(id: id, name: (title.isEmpty ? "Picture" : String(title.prefix(60))) + ".jpg", isImage: true, width: number("width"), height: number("height")),
                         title: title, site: one["site"] as? String ?? link?.host() ?? "", link: link)
        }
    }
}

struct FoundRow: View {
    let found: [Found]
    @State private var opened: Found?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 10) {
                ForEach(found) { one in
                    Button { opened = one } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            FoundImage(one: one, thumb: true).frame(width: width(one.media), height: 150).background(Color.raised).clipShape(.rect(cornerRadius: 14))
                            Text(one.title.isEmpty ? one.site : one.title).font(.caption).lineLimit(1)
                            if !one.title.isEmpty { Text(one.site).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        .frame(width: width(one.media), alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Web picture: " + (one.title.isEmpty ? one.site : one.title))
                }
            }
        }
        .frame(height: 188)
        .sheet(item: $opened) { FoundPage(one: $0) {}.frame(width: 720, height: 640) }
    }

    private func width(_ media: Media) -> CGFloat { media.height > 0 ? min(240, max(90, 150 * media.width / media.height)) : 170 }
}

struct FoundImage: View {
    let one: Found, thumb: Bool
    @Environment(Store.self) private var store
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: thumb ? .fill : .fit).transition(.opacity) }
            else if failed { Image(systemName: "photo").foregroundStyle(.secondary) }
            else { OnyxSpinner(size: 24).foregroundStyle(.secondary) }
        }
        .task(id: one.id) {
            guard image == nil else { return }
            var file: URL?
            if let direct = one.direct { file = await Openverse.load(direct, full: !thumb) } else if case let .here(url) = await store.media(one.media, thumb: thumb) { file = url }
            guard let url = file else { failed = true; return }
            let made = await Task.detached { [thumb] in MediaShelf.small(url, thumb ? 600 : 2400) }.value
            withAnimation(.easeOut(duration: 0.2)) { image = made; failed = made == nil }
        }
    }
}

struct FoundPage: View {
    let one: Found
    let used: () -> Void         // it went into the chat
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var kept = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                FoundImage(one: one, thumb: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 4) {
                    Text(one.title).font(.subheadline)
                    if let link = one.link { Link(destination: link) { Label(one.site, systemImage: "arrow.up.right") }.font(.footnote) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    Button { use() } label: { Label("Use in chat", systemImage: "plus.bubble").frame(maxWidth: .infinity).frame(height: 44).background(Color.raised, in: .capsule) }
                    if one.direct == nil { Button { store.send(["op": "librarySave", "media": one.media.id]); withAnimation(.snappy) { kept = true } } label: {
                        Label(store.savedMedia.contains(one.media.id) ? "Saved" : kept ? "Saving" : "Save to Library", systemImage: store.savedMedia.contains(one.media.id) ? "checkmark" : "square.and.arrow.down").frame(maxWidth: .infinity).frame(height: 44).background(Color.raised, in: .capsule)
                    }
                    .disabled(kept) }
                }
                .buttonStyle(PressStyle()).font(.subheadline)
            }
            .padding(16).background(Color.black)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func use() {
        if let direct = one.direct {
            Task { if let file = await Openverse.load(direct, full: true), let data = try? Data(contentsOf: file) { store.addPicture { data } } else { store.notice = "That picture could not be loaded." } }
        } else { store.attach(one.media) }
        used()
        dismiss()
    }
}