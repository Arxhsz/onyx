// Everything you uploaded and every picture that was made, from all your devices.
import CryptoKit
import QuickLook
import SwiftUI

struct LibraryItem: Identifiable, Equatable {
    let id: String, name: String
    let isImage: Bool, generated: Bool
    let size: Int
    let at: Date
    let chat: String?

    /// The PC derives a made picture's id here from the picture's own id.
    static func id(ofPicture id: String) -> String {
        SHA256.hash(data: Data("generated/\(id).png".utf8)).map { String(format: "%02x", $0) }.joined().prefix(20).description
    }
}

/// What the PC found by looking inside the pictures and files, best first.
struct LibraryHits: Equatable {
    struct Hit: Equatable { let id: String, why: String, snippet: String }
    let seq: Int, query: String, hits: [Hit], indexing: Int
}

struct LibraryView: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var kind = 0
    @State private var opened: Picture?
    @State private var look: URL?
    @State private var gallery: GalleryStart?
    @State private var next: Picture?
    @State private var sharing: Shared?
    @State private var removing: LibraryItem?
    @State private var fetching: String?
    @State private var problem = ""

    private struct Shared: Identifiable { let url: URL; var id: URL { url } }

    private var want: String { search.trimmingCharacters(in: .whitespaces) }
    /// The PC's answer, once it is about what is typed now.
    private var found: LibraryHits? { store.libraryHits.flatMap { !want.isEmpty && $0.query == want ? $0 : nil } }

    private var shown: [LibraryItem] {
        let all = (store.library ?? []).filter { kind == 0 || $0.isImage == (kind == 1) }
        let pins = store.pins?.files ?? []
        guard !want.isEmpty else { return pins.compactMap { id in all.first { $0.id == id } } + all.filter { !pins.contains($0.id) } }
        let named = all.filter { $0.name.localizedCaseInsensitiveContains(want) }
        guard let found else { return named }
        let byID = Dictionary(all.map { ($0.id, $0) }) { a, _ in a }, listed = Set(found.hits.map(\.id))
        return found.hits.compactMap { byID[$0.id] } + named.filter { !listed.contains($0.id) }
    }

    private func hint(_ item: LibraryItem) -> String? {
        guard let hit = found?.hits.first(where: { $0.id == item.id }), hit.why != "name" else { return nil }
        return hit.why == "looks" || hit.snippet.isEmpty ? "Looks like it" : hit.snippet
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 14) {
                ForEach(shown) { item in cell(item).transition(.scale(scale: 0.8).combined(with: .opacity)) }
            }
            .padding(14)
        }
        .overlay { if shown.isEmpty { empty } }
        .safeAreaInset(edge: .top) {
            Picker("Show", selection: $kind) { Text("All").tag(0); Text("Pictures").tag(1); Text("Files").tag(2) }
                .pickerStyle(.segmented).padding(.horizontal, 14).padding(.vertical, 6)
        }
        .safeAreaInset(edge: .bottom) {
            let reading = found?.indexing ?? 0
            if !problem.isEmpty || reading > 0 { Text(problem.isEmpty ? "Still reading \(reading) items" : problem).font(.footnote).foregroundStyle(.secondary).padding(8).frame(maxWidth: .infinity).background(.bar) }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search by name or what's in it")
        .task(id: want) {
            guard !want.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { store.searchLibrary(want) }
        }
        .animation(.snappy, value: shown.map(\.id))
        .task { await store.loadLibrary() }
        .quickLookPreview($look)  // for files; pictures stay in the app
        .fullScreenCover(item: $gallery, onDismiss: { opened = next; next = nil }) { start in
            GalleryView(start: start) { item in next = made(item); gallery = nil }
        }
        .fullScreenCover(item: $opened) { PictureViewer(picture: $0) { dismiss() } }
        .sheet(item: $sharing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .confirmationDialog("Remove \"\(removing?.name ?? "")\"? The file stays on your PC in the 'removed' folder.",
                            isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { item in
            Button("Remove", role: .destructive) { store.send(["op": "libraryRemove", "id": item.id]) }
        }
    }

    @ViewBuilder private var empty: some View {
        if store.library == nil { OnyxSpinner(size: 40) } else {
            ContentUnavailableView(search.isEmpty ? "Nothing here yet" : "Nothing found", systemImage: search.isEmpty ? "square.stack" : "magnifyingglass",
                                   description: Text(search.isEmpty ? "Files you attach and pictures you make show up here." : "Try another name."))
        }
    }

    private func cell(_ item: LibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { open(item) } label: {
                Thumb(item: item)
                    .overlay(alignment: .topTrailing) { if store.pins?.files.contains(item.id) == true { Image(systemName: "pin.fill").font(.caption2).padding(6).background(.black.opacity(0.55), in: .circle).padding(5) } }
                    .overlay { if fetching == item.id { OnyxSpinner(size: 34).padding(12).background(.black.opacity(0.5), in: .circle) } }
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(item.name)
            HStack(alignment: .top, spacing: 2) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                    Text(hint(item) ?? item.at.formatted(.dateTime.day().month()) + " · " + item.size.formatted(.byteCount(style: .file))).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu { actions(item) } label: { Image(systemName: "ellipsis").font(.caption).foregroundStyle(.secondary).frame(width: 26, height: 26).contentShape(.rect) }
                    .accessibilityLabel("More for " + item.name)
            }
        }
        .contextMenu { actions(item) }
    }

    @ViewBuilder private func actions(_ item: LibraryItem) -> some View {
        Button("Use in chat", systemImage: "plus.bubble") {
            Task {
                let small = item.isImage ? await store.libraryThumb(item) : nil
                if store.attach(item, small) { dismiss() } else { problem = store.notice }
            }
        }
        if let chat = item.chat, store.chats.contains(where: { $0.id == chat }) {
            Button("Open its chat", systemImage: "bubble.left") { store.show(chat); dismiss() }
        }
        if let pins = store.pins {
            let on = pins.files.contains(item.id)
            Button(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin") { store.pin("file", item.id, !on) }
        }
        Button("Save or share", systemImage: "square.and.arrow.up") { fetch(item) { sharing = Shared(url: $0) } }
        Button("Remove", systemImage: "trash", role: .destructive) { removing = item }.tint(.red)
    }

    private func made(_ item: LibraryItem) -> Picture? { store.pictures.first { $0.percent == nil && LibraryItem.id(ofPicture: $0.id) == item.id } }

    private func open(_ item: LibraryItem) {
        if item.isImage { gallery = GalleryStart(pictures: shown.filter(\.isImage).map { GalleryPicture(source: .library($0)) }, first: item.id) }
        else { fetch(item) { look = $0 } }
    }

    private func fetch(_ item: LibraryItem, then: @escaping (URL) -> Void) {
        guard fetching == nil else { return }
        problem = ""
        fetching = item.id
        Task {
            let file = await store.libraryFile(item)
            fetching = nil
            if let file { then(file) } else { problem = "Could not get \(item.name) from your PC." }
        }
    }
}

private struct Thumb: View {
    let item: LibraryItem
    @Environment(Store.self) private var store
    @State private var image: UIImage?

    var body: some View {
        Color.white.opacity(0.08)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
                else {
                    VStack(spacing: 6) {
                        Image(systemName: item.isImage ? "photo" : "doc.text").font(.title2)
                        if !item.isImage { Text((item.name as NSString).pathExtension.uppercased().prefix(5)).font(.caption2.weight(.semibold)) }
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
            .task(id: item.id) {
                guard item.isImage, image == nil else { return }
                let loaded = await store.libraryThumb(item)
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}