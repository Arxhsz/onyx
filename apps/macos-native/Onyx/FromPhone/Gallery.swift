// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Pictures large, inside the app: swipe to the next one, pinch or tap twice to come closer, pull down to close.
import SwiftUI
#if os(iOS)
import Photos
import UIKit
#endif

struct GalleryPicture: Identifiable, Equatable {
    enum Source: Equatable { case chat(Media), library(LibraryItem) }
    let source: Source
    var id: String { switch source { case .chat(let media): media.id; case .library(let item): item.id } }
    var name: String { switch source { case .chat(let media): media.name; case .library(let item): item.name } }
}

/// What is opened: all the pictures around it, and the one that was tapped.
struct GalleryStart: Identifiable { let pictures: [GalleryPicture], first: String; var id: String { first } }

extension Store {
    /// The pictures of the chat on the screen, in the order they were sent.
    var chatPictures: [GalleryPicture] {
        var seen: Set<String> = []
        return (timeline.reserve + items).flatMap { item -> [Media] in
            guard case .user(let parts) = item.kind else { return item.media }
            return parts.compactMap { if case .media(let media) = $0 { media } else { nil } } + item.media
        }
        .filter { $0.isImage && seen.insert($0.id).inserted }.map { GalleryPicture(source: .chat($0)) }
    }

    func file(of picture: GalleryPicture) async -> URL? {
        switch picture.source {
        case .chat(let media): if case .here(let url) = await self.media(media, thumb: false) { url } else { nil }
        case .library(let item): await libraryFile(item)
        }
    }

    /// The small copy, which is here already, for the moment until the whole picture is.
    fileprivate func small(of picture: GalleryPicture) async -> CGImage? {
        switch picture.source {
        case .chat(let media):
            guard case .here(let url) = await self.media(media, thumb: true) else { return nil }
            return await Task.detached { MediaShelf.small(url, 780) }.value
        case .library(let item):
            let image = await libraryThumb(item)
            #if os(iOS)
            return image?.cgImage
            #else
            return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #endif
        }
    }
}

struct GalleryView: View {
    let start: GalleryStart
    var change: ((LibraryItem) -> Void)?      // for pictures that were made here
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var at: String?
    @State private var bare = false           // only the picture
    @State private var close = false          // one is enlarged: swiping moves it, not the row
    @State private var saved: String?
    @State private var problem = ""

    private var place: Int { start.pictures.firstIndex { $0.id == (at ?? start.first) } ?? 0 }

    init(start: GalleryStart, change: ((LibraryItem) -> Void)? = nil) {
        self.start = start
        self.change = change
        _at = State(initialValue: start.first)
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(start.pictures) { picture in
                    GalleryPage(picture: picture, close: $close) { withAnimation(.easeOut(duration: 0.18)) { bare.toggle() } }
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $at)
        .scrollIndicators(.hidden)
        .scrollDisabled(close)
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) { if !bare { bar.transition(.opacity) } }
        .overlay(alignment: .bottom) { if !problem.isEmpty { Text(problem).font(.footnote).padding(10).background(Color.raised, in: .capsule).padding(20) } }
        .preferredColorScheme(.dark)
        .onChange(of: at) { close = false; problem = "" }
        #if os(iOS)
        .statusBarHidden(bare)
        #else
        .focusable().focusEffectDisabled()
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        #endif
        .accessibilityAction(.escape) { dismiss() }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: { icon("xmark") }.accessibilityLabel("Close")
                #if os(macOS)
                .keyboardShortcut(.cancelAction)
                #endif
            Spacer()
            if start.pictures.count > 1 {
                Text("\(place + 1) of \(start.pictures.count)").font(.subheadline.weight(.medium)).monospacedDigit().contentTransition(.numericText())
                    .padding(.horizontal, 14).frame(height: 36).background(.black.opacity(0.55), in: .capsule)
                Spacer()
            }
            if let change, case .library(let item) = start.pictures[place].source, item.generated {
                Button { change(item) } label: { icon("wand.and.outline") }.accessibilityLabel("Change picture")
            }
            Button { save(start.pictures[place]) } label: { icon(saved == start.pictures[place].id ? "checkmark" : "arrow.down.to.line").contentTransition(.symbolEffect(.replace)) }
                .accessibilityLabel("Save")
        }
        .buttonStyle(PressStyle()).foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.medium)).frame(width: 44, height: 44).background(.black.opacity(0.55), in: .circle)
    }

    private func go(_ step: Int) {
        let to = place + step
        if start.pictures.indices.contains(to) { withAnimation(.snappy) { at = start.pictures[to].id } }
    }

    private func save(_ picture: GalleryPicture) {
        problem = ""
        Task {
            guard let file = await store.file(of: picture) else { problem = "Could not get it from your PC."; return }
            #if os(iOS)
            guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { problem = "Allow Photos in \(ThisDevice.name) Settings, Onyx."; return }
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: nil) }
                withAnimation(.snappy) { saved = picture.id }
            } catch { problem = "Could not save it." }
            #else
            do { if try Files.copy(file) { withAnimation(.snappy) { saved = picture.id } } } catch { problem = "Could not save it." }
            #endif
        }
    }
}

private struct GalleryPage: View {
    let picture: GalleryPicture
    @Binding var close: Bool
    let tapped: () -> Void
    @Environment(Store.self) private var store
    @State private var image: CGImage?
    @State private var whole = false
    @State private var gone = false

    var body: some View {
        ZStack {
            if let image {
                #if os(iOS)
                Closer(image: image, close: $close, tapped: tapped)
                #else
                Image(decorative: image, scale: 1).resizable().scaledToFit().onTapGesture(perform: tapped)
                #endif
            }
            if gone { Text("No longer on the PC").foregroundStyle(.secondary) } else if !whole { OnyxSpinner(size: 34) }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(picture.name).accessibilityAddTraits(.isImage)
        .task(id: picture.id) {
            guard !whole else { return }
            if image == nil { image = await store.small(of: picture) }
            guard let file = await store.file(of: picture) else { gone = !Task.isCancelled && image == nil; whole = image != nil; return }
            if let big = await Task.detached(operation: { MediaShelf.small(file, 3000) }).value { image = big }
            whole = true
        }
    }
}

#if os(iOS)
/// Pinching and tapping twice, by the scroll view that Photos uses too.
private struct Closer: UIViewRepresentable {
    let image: CGImage
    @Binding var close: Bool
    let tapped: () -> Void

    final class Sheet: UIScrollView {
        let picture = UIImageView()
        private var laid = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != laid { laid = bounds.size; zoomScale = 1; picture.frame = bounds; contentSize = bounds.size }
        }
    }

    @MainActor final class Hand: NSObject, UIScrollViewDelegate {
        var parent: Closer
        init(_ parent: Closer) { self.parent = parent }
        func viewForZooming(in view: UIScrollView) -> UIView? { (view as? Sheet)?.picture }
        func scrollViewDidZoom(_ view: UIScrollView) {
            view.isScrollEnabled = view.zoomScale > 1.01
            let now = view.zoomScale > 1.01
            if parent.close != now { parent.close = now }
        }
        @objc func once() { parent.tapped() }
        @objc func twice(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view as? Sheet else { return }
            if view.zoomScale > 1.01 { view.setZoomScale(1, animated: true); return }
            let spot = tap.location(in: view.picture), size = CGSize(width: view.bounds.width / 2.5, height: view.bounds.height / 2.5)
            view.zoom(to: CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    func makeCoordinator() -> Hand { Hand(self) }
    func makeUIView(context: Context) -> Sheet {
        let view = Sheet()
        view.delegate = context.coordinator
        view.maximumZoomScale = 5
        view.showsVerticalScrollIndicator = false; view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.isScrollEnabled = false  // so that the row gets the swipe until it is enlarged
        view.picture.contentMode = .scaleAspectFit
        view.addSubview(view.picture)
        let once = UITapGestureRecognizer(target: context.coordinator, action: #selector(Hand.once))
        let twice = UITapGestureRecognizer(target: context.coordinator, action: #selector(Hand.twice))
        twice.numberOfTapsRequired = 2
        once.require(toFail: twice)
        view.addGestureRecognizer(once); view.addGestureRecognizer(twice)
        return view
    }
    func updateUIView(_ view: Sheet, context: Context) {
        context.coordinator.parent = self
        if view.picture.image?.cgImage !== image { view.picture.image = UIImage(cgImage: image) }
        if !close, view.zoomScale > 1.01 { view.setZoomScale(1, animated: false) }  // it was left enlarged
    }
}
#endif
