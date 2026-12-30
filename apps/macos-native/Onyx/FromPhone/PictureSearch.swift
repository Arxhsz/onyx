// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Looking for pictures without the AI: the PC looks, and if it does not answer this device asks Openverse itself.
// Only the words you typed are sent.
import SwiftUI

struct FoundAnswer: Equatable { let seq: Int, found: [Found], message: String }

enum Openverse {
    private static let net: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    static func search(_ words: String) async -> [Found] {
        var parts = URLComponents(string: "https://api.openverse.org/v1/images/")!
        parts.queryItems = [URLQueryItem(name: "q", value: words), URLQueryItem(name: "page_size", value: "20")]
        guard let (data, _) = try? await net.data(from: parts.url!), let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        return (reply["results"] as? [[String: Any]] ?? []).compactMap { one in
            guard let id = one["id"] as? String, UUID(uuidString: id) != nil else { return nil }
            let title = one["title"] as? String ?? "", link = (one["foreign_landing_url"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            return Found(media: Media(id: id, name: (title.isEmpty ? "Picture" : String(title.prefix(60))) + ".jpg", isImage: true,
                                      width: (one["width"] as? NSNumber)?.doubleValue ?? 0, height: (one["height"] as? NSNumber)?.doubleValue ?? 0),
                         title: title, site: link?.host() ?? "Openverse", link: link, direct: URL(string: "https://api.openverse.org/v1/images/\(id)/thumb/"))
        }
    }

    /// Always Openverse's own copy, never the site the picture is from.
    static func load(_ address: URL, full: Bool) async -> URL? {
        let url = full ? address.appending(queryItems: [URLQueryItem(name: "full_size", value: "true")]) : address
        guard url.host() == "api.openverse.org", let (file, response) = try? await net.download(from: url), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return file
    }
}

struct PictureSearchPage: View {
    @Environment(Store.self) private var store
    @State private var words = ""
    @State private var asked = ""
    @State private var found: [Found] = []
    @State private var note = ""
    @State private var looking = false
    @State private var opened: Found?
    @State private var round = 0

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 14) {
                ForEach(found) { one in
                    Button { opened = one } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Color.raised.frame(height: 130).overlay { FoundImage(one: one, thumb: true) }.clipShape(.rect(cornerRadius: 14))
                            Text(one.title.isEmpty ? one.site : one.title).font(.caption).lineLimit(1)
                            Text(one.site).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain).accessibilityLabel("Web picture: " + (one.title.isEmpty ? one.site : one.title))
                }
            }
            .padding(14)
        }
        .overlay {
            if looking { OnyxSpinner(size: 40) }
            else if found.isEmpty { ContentUnavailableView(asked.isEmpty ? "Find pictures" : "Nothing found", systemImage: "photo.on.rectangle.angled", description: Text(note.isEmpty ? "Type what you want to see." : note)) }
        }
        .searchable(text: $words, prompt: "What do you want to see?")
        .onSubmit(of: .search) { Task { await look() } }
        .task { if !store.wantedPictures.isEmpty { words = store.wantedPictures; store.wantedPictures = ""; await look() } }
        .sheet(item: $opened) { FoundPage(one: $0) { store.panel = nil }.frame(width: 720, height: 600) }
    }

    private func look() async {
        let want = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !want.isEmpty else { return }
        round += 1
        let mine = round
        asked = want; found = []; note = ""; looking = true
        store.foundAnswer = nil
        store.send(["op": "pictures", "query": want, "seq": mine])
        for _ in 0..<70 where store.foundAnswer?.seq != mine && round == mine { try? await Task.sleep(for: .milliseconds(100)) }
        guard round == mine else { return }
        if let answer = store.foundAnswer, answer.seq == mine { found = answer.found; note = answer.message } else {
            let own = await Openverse.search(want)
            guard round == mine else { return }
            found = own
        }
        looking = false
    }
}