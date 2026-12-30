// Pictures and files inside a chat, from whichever device they were sent. Kept on this device up to a limit.
import ImageIO
import QuickLook
import SwiftUI

struct Media: Equatable, Identifiable {
    let id: String, name: String
    let isImage: Bool
    var width = 0.0, height = 0.0, size = 0
}

/// Files fetched from the PC, oldest thrown away first.
actor MediaShelf {
    enum Result { case here(URL), gone, failed }
    static let most = 250 * 1024 * 1024
    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "media")
    private var running: [String: Task<Result, Never>] = [:]

    func file(_ key: String, name: String, fetch: @escaping @Sendable () async -> Result) async -> Result {
        let place = folder.appending(path: key.replacing(/[^A-Za-z0-9_-]/, with: "_"))
        let file = place.appending(path: name.replacing(/[\/:]/, with: "-"))
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: place.path)
            return .here(file)
        }
        if let task = running[key] { return await task.value }
        let task = Task { () -> Result in
            let result = await fetch()
            guard case let .here(loaded) = result else { return result }
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            do { try FileManager.default.moveItem(at: loaded, to: file) } catch { return .failed }
            return .here(file)
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        tidy()
        return result
    }

    private func tidy() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let places = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        var total = 0
        let newest = places.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }.sorted { $0.1 > $1.1 }
        for (place, _) in newest {
            let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            total += files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            if total > Self.most { try? FileManager.default.removeItem(at: place) }
        }
    }

    func empty() { try? FileManager.default.removeItem(at: folder) }

    /// A small copy ready to draw, made without reading the whole picture into memory.
    nonisolated static func small(_ url: URL, _ pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary)
    }
}

struct MediaTile: View {
    let media: Media
    @Environment(Store.self) private var store
    @State private var image: CGImage?
    @State private var gone = false
    @State private var opening = false
    @State private var look: URL?
    @State private var gallery: GalleryStart?
    @Namespace private var space

    private var box: CGSize {  // reserved from the start, so nothing jumps when the picture arrives
        let w = max(1, media.width), h = max(1, media.height), scale = min(230 / w, 260 / h)
        return media.width > 0 ? CGSize(width: max(70, w * scale), height: max(50, h * scale)) : CGSize(width: 200, height: 150)
    }

    var body: some View {
        Button(action: open) {
            if gone {
                Label("No longer on the PC", systemImage: media.isImage ? "photo" : "doc").font(.footnote).foregroundStyle(.secondary)
                    .padding(14).background(Color.panel, in: .rect(cornerRadius: 14))
            } else if media.isImage {
                Color.raised.frame(width: box.width, height: box.height)
                    .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().transition(.opacity) } }
                    .overlay { if opening { OnyxSpinner(size: 30) } }
                    .clipShape(.rect(cornerRadius: 16))
                    .matchedTransitionSource(id: media.id, in: space)
            } else {
                HStack(spacing: 10) {
                    if opening { OnyxSpinner(size: 20) } else { Image(systemName: "doc.text").font(.title3) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                        if media.size > 0 { Text(media.size.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10).background(Color.raised, in: .rect(cornerRadius: 16))
            }
        }
        .buttonStyle(PressStyle())
        .disabled(gone)
        .accessibilityLabel(gone ? "No longer on the PC" : media.isImage ? "Sent picture" : "File " + media.name)
        .quickLookPreview($look)  // for files; pictures stay in the app
        .fullScreenCover(item: $gallery) { GalleryView(start: $0).navigationTransition(.zoom(sourceID: media.id, in: space)) }
        .task(id: media.id) {
            guard media.isImage, image == nil else { return }
            switch await store.media(media, thumb: true) {
            case .here(let url):
                let made = await Task.detached { MediaShelf.small(url, 780) }.value
                withAnimation(.easeOut(duration: 0.2)) { image = made }
            case .gone: gone = true
            case .failed: break
            }
        }
    }

    private func open() {
        guard !opening else { return }
        if media.isImage {
            let all = store.chatPictures
            gallery = GalleryStart(pictures: all.contains { $0.id == media.id } ? all : [GalleryPicture(source: .chat(media))], first: media.id)
            return
        }
        opening = true
        Task {
            let result = await store.media(media, thumb: false)
            opening = false
            if case let .here(url) = result { look = url } else if case .gone = result { gone = true }
        }
    }
}