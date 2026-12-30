// Pictures: the feed, the drawing animation, and the full-screen view with comments.
import Photos
import SwiftUI

struct Mark: Identifiable, Equatable {
    let id = UUID()
    var x: Double, y: Double, text: String
    static func == (a: Mark, b: Mark) -> Bool { a.x == b.x && a.y == b.y && a.text == b.text }
}

struct Picture: Identifiable, Equatable {
    let id: String, prompt: String, parent: String?
    let marks: [Mark]
    let width: Double, height: Double
    var seconds: Int?
    var percent: Int?      // nil once it is finished
    var stage = "", preview = 0
    var from: String?      // the picture that was sent along or changed
    var looked: String?    // what was looked up on the web for it
}

struct ImagesView: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var opened: Picture?
    @State private var position = ScrollPosition(edge: .bottom)
    @Namespace private var space

    var body: some View {
        if store.pictures.isEmpty { welcome } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(store.pictures) { picture in
                        request(picture)
                        VStack(alignment: .leading, spacing: 8) {
                            PictureCard(picture: picture).frame(maxWidth: 520)
                                .matchedTransitionSource(id: picture.id, in: space)
                                .onTapGesture { if picture.percent == nil { opened = picture } }
                            if picture.percent != nil {
                                Button("Stop") { store.send(["op": "imagineStop", "id": picture.id]) }.font(.footnote).foregroundStyle(.secondary)
                            } else if let seconds = picture.seconds {
                                if let looked = picture.looked { Text("Looked up \u{201C}\(looked)\u{201D} on the web").font(.caption).foregroundStyle(.secondary) }
                                Text("Made in \(seconds) s. Tap to save it or change it.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12).column()
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition($position)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: store.pictures.last?.id) { withAnimation(.snappy(duration: 0.5)) { position.scrollTo(edge: .bottom) } }
            .fullScreenCover(item: $opened) { picture in
                PictureViewer(picture: picture).navigationTransition(.zoom(sourceID: picture.id, in: space))
            }
        }
    }

    private func request(_ picture: Picture) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sent = picture.from { SentPicture(name: sent) }
            if picture.parent != nil { Label("Changing the picture", systemImage: "wand.and.outline").font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(picture.marks.enumerated()), id: \.offset) { index, mark in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1)").font(.caption2.bold()).foregroundStyle(.black).frame(width: 18, height: 18).background(theme.accent, in: .circle)
                    Text(mark.text)
                }
            }
            if !picture.prompt.isEmpty { Text(picture.prompt).textSelection(.enabled) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(theme.bubble, in: .rect(cornerRadius: 20))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 54)
    }

    @ViewBuilder private var welcome: some View {
        if store.imagesReady { Welcome(mode: "images") } else {
            Text("The image model isn't on your PC yet").font(.title2.bold()).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The picture that went along with a request, small, above its words.
private struct SentPicture: View {
    let name: String
    @Environment(Store.self) private var store
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { Color.raised.frame(width: 140) }
        }
        .frame(maxWidth: 220, maxHeight: 150).fixedSize(horizontal: image != nil, vertical: false).clipShape(.rect(cornerRadius: 12))
        .task { image = await store.picture(name) }
        .accessibilityLabel("The picture you sent")
    }
}

/// While it is drawn: a slow moving glow, the blurry picture coming through, and the percentage. Then it sharpens into view.
struct PictureCard: View {
    let picture: Picture
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @State private var image: UIImage?
    @State private var preview: UIImage?
    @State private var revealed = false

    var body: some View {
        Color.raised
            .overlay {
                if !revealed {
                    if picture.percent != nil { Glow(accent: theme.accent).transition(.opacity) }
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFill().blur(radius: 26 - 3 * Double(picture.preview)).opacity(0.75)
                            .id(picture.preview).transition(.opacity)
                    }
                }
            }
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .blur(radius: revealed ? 0 : 24).scaleEffect(revealed ? 1 : 1.06).opacity(revealed ? 1 : 0)
                }
            }
            .overlay {
                if let percent = picture.percent {
                    VStack(spacing: 4) {
                        Text("\(percent)%").font(.system(size: 44, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText(value: Double(percent)))
                        Text(picture.stage).font(.subheadline).foregroundStyle(.white.opacity(0.75)).contentTransition(.opacity)
                    }
                    .shadow(color: .black.opacity(0.5), radius: 10)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .aspectRatio(picture.width / max(1, picture.height), contentMode: .fit)
            .clipShape(.rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
            .animation(.smooth(duration: 0.5), value: picture.percent)
            .animation(.smooth(duration: 1), value: picture.preview)
            .task(id: "\(picture.percent == nil)") {
                guard picture.percent == nil else { return }
                image = await store.picture(picture.id)
                withAnimation(.smooth(duration: preview == nil ? 0.35 : 1.4)) { revealed = image != nil }
            }
            .task(id: picture.preview) {
                guard picture.preview > 0, picture.percent != nil, let next = await store.picture(picture.id + "-preview", keep: false) else { return }
                withAnimation(.smooth(duration: 1)) { preview = next }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(picture.percent.map { "Drawing, \($0) percent" } ?? "Picture: " + picture.prompt)
            .accessibilityAddTraits(.isButton)
    }
}

struct Glow: View {
    let accent: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { time in
            let t = time.date.timeIntervalSinceReferenceDate
            let x = Float(0.5 + 0.3 * sin(t * 0.7)), y = Float(0.5 + 0.3 * cos(t * 0.9))
            MeshGradient(width: 3, height: 3,
                         points: [[0, 0], [0.5, 0], [1, 0], [0, y], [x, y], [1, 1 - y], [0, 1], [1 - x, 1], [1, 1]],
                         colors: [.panel, .raised, .panel, .raised, accent.opacity(0.55), .raised, .panel, accent.opacity(0.2), .panel])
        }
    }
}

struct PictureViewer: View {
    private let first: Picture
    private let changing: () -> Void   // the changed picture appears under Images, so what is around this one can close
    @State private var other: Picture?  // after swiping
    @State private var way = 1.0
    private var picture: Picture { other ?? first }
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var marks: [Mark] = []
    @State private var selected: UUID?
    @State private var words = ""
    @State private var overall = ""
    @State private var saved = false
    @State private var problem = ""
    @State private var removing = false
    @FocusState private var typing: Bool
    @FocusState private var commenting: Bool

    init(picture: Picture, changing: @escaping () -> Void = {}) { first = picture; self.changing = changing }

    /// To the one before or after, unless there are comments on this one.
    private func go(_ step: Int) {
        let all = store.pictures.filter { $0.percent == nil }
        guard marks.isEmpty, let now = all.firstIndex(where: { $0.id == picture.id }), all.indices.contains(now + step) else { return }
        way = Double(step)
        withAnimation(.snappy(duration: 0.28)) { (other, image, saved, problem) = (all[now + step], nil, false, "") }
    }

    private var ready: [Mark] { marks.filter { !$0.text.isEmpty } }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Button { dismiss() } label: { icon("xmark") }.accessibilityLabel("Close")
                Spacer()
                if let image {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Picture", image: Image(uiImage: image))) { icon("square.and.arrow.up") }
                    Button { save(image) } label: { icon(saved ? "checkmark" : "arrow.down.to.line").contentTransition(.symbolEffect(.replace)) }
                        .accessibilityLabel(saved ? "Saved" : "Save to Photos")
                }
                Button { removing = true } label: { icon("trash") }.accessibilityLabel("Remove")
            }
            .buttonStyle(PressStyle())
            Spacer(minLength: 0)
            canvas
            Text(problem.isEmpty ? (marks.isEmpty ? "Tap the picture to comment on a spot" : "Tap again for another comment") : problem)
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            bottom
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: picture.id) { let loaded = await store.picture(picture.id); if !Task.isCancelled { withAnimation(.easeOut(duration: 0.15)) { image = loaded } } }
        .sensoryFeedback(.impact(weight: .light), trigger: marks.count)
        .sensoryFeedback(.success, trigger: saved) { _, now in now }
        .confirmationDialog("Remove this picture? The file stays on your PC in the 'removed' folder.", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { store.send(["op": "imageRemove", "id": picture.id]); dismiss() }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.medium)).foregroundStyle(.white).frame(width: 44, height: 44).background(Color.raised, in: .circle)
    }

    private var canvas: some View {
        GeometryReader { space in
            ZStack(alignment: .topLeading) {
                if let image { Image(uiImage: image).resizable().transition(.opacity) } else { Color.raised }
                ForEach(Array(marks.enumerated()), id: \.element.id) { index, mark in
                    Button { pick(mark) } label: {
                        Text("\(index + 1)").font(.footnote.bold()).foregroundStyle(.black).frame(width: 30, height: 30)
                            .background(theme.accent, in: .circle).overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1.5) }
                            .scaleEffect(selected == mark.id ? 1.25 : 1).shadow(radius: 6)
                    }
                    .buttonStyle(.plain)
                    .position(x: mark.x * space.size.width, y: mark.y * space.size.height)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
                    .accessibilityLabel("Comment \(index + 1)")
                }
            }
            .contentShape(.rect)
            .onTapGesture { spot in
                commit()
                let mark = Mark(x: spot.x / space.size.width, y: spot.y / space.size.height, text: "")
                withAnimation(.bouncy(duration: 0.35)) { marks.append(mark); selected = mark.id }
                words = ""
                commenting = true
            }
        }
        .aspectRatio(picture.width / max(1, picture.height), contentMode: .fit)
        .clipShape(.rect(cornerRadius: 18))
        .accessibilityIdentifier("canvas")
        .id(picture.id)
        .transition(.asymmetric(insertion: .offset(x: way * 420).combined(with: .opacity), removal: .offset(x: -way * 420).combined(with: .opacity)))
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { if abs($0.translation.width) > 60, abs($0.translation.width) > 2 * abs($0.translation.height) { go($0.translation.width < 0 ? 1 : -1) } })
    }

    @ViewBuilder private var bottom: some View {
        HStack(spacing: 8) {
            if let selected {
                TextField("What should change here?", text: $words).focused($commenting).onAppear { commenting = true }.submitLabel(.done).onSubmit(commit).field
                Button { withAnimation(.snappy) { marks.removeAll { $0.id == selected }; self.selected = nil }; commenting = false } label: { icon("minus") }
                    .accessibilityLabel("Delete comment")
                Button(action: commit) { round("checkmark") }.accessibilityLabel("Keep comment").disabled(words.isEmpty)
            } else {
                TextField(ready.isEmpty ? "Change the whole picture" : "Anything else? (optional)", text: $overall, axis: .vertical).lineLimit(1...4).focused($typing).field
                Button {
                    if store.imagine(overall, parent: picture.id, marks: ready) {
                        dismiss()
                        withAnimation(.snappy) { store.showImages = true; store.drawerOpen = false }
                        changing()
                    } else { problem = store.notice }
                } label: { round("arrow.up") }
                .disabled(ready.isEmpty && overall.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Make the changes")
            }
        }
        .buttonStyle(PressStyle())
        .animation(.snappy, value: selected)
    }

    private func round(_ name: String) -> some View {
        Image(systemName: name).fontWeight(.bold).foregroundStyle(.black).frame(width: 44, height: 44).background(theme.accent, in: .circle)
    }

    private func pick(_ mark: Mark) {
        commit()
        guard let now = marks.first(where: { $0.id == mark.id }) else { return }
        words = now.text
        withAnimation(.snappy) { selected = now.id }
        commenting = true
    }

    /// Keeps what was typed; a comment left empty disappears.
    private func commit() {
        guard let selected, let place = marks.firstIndex(where: { $0.id == selected }) else { return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(.snappy) {
            if text.isEmpty { marks.remove(at: place) } else { marks[place].text = text }
            self.selected = nil
        }
        commenting = false
    }

    private func save(_ image: UIImage) {
        Task {
            guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { problem = "Allow Photos in \(ThisDevice.name) Settings, Onyx."; return }
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: image) }
                withAnimation(.snappy) { saved = true }
            } catch { problem = "Could not save it." }
        }
    }
}

private extension View {
    var field: some View { padding(.horizontal, 16).padding(.vertical, 12).background(Color.raised, in: .rect(cornerRadius: 22)) }
}
