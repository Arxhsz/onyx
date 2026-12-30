// The camera: a tap on the button takes a picture, holding it records a video until you let go. Sliding to the lock keeps recording.
@preconcurrency import AVFoundation
import AVKit
import SwiftUI

struct CameraPage: View {
    let picture: (UIImage) -> Void
    let film: (URL) -> Void
    static var available: Bool {
        #if DEBUG && targetEnvironment(simulator)
        true
        #else
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #endif
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var camera = CameraModel()
    @State private var down = false              // a finger is on the button
    @State private var locked = false            // recording goes on without the finger
    @State private var slid = false              // this very touch locked it, so its end does not stop anything
    @State private var hold: Task<Void, Never>?
    @State private var zoomed: CGFloat?
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let problem = camera.problem {
                VStack(spacing: 16) {
                    Text(problem).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    if camera.refused { Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.fontWeight(.semibold) }
                }
                .padding(40)
            } else if let taken = camera.taken { review(taken) } else { live }
            VStack { top; Spacer() }
        }
        .foregroundStyle(.white).tint(.white).statusBarHidden()
        .task { await camera.start() }
        .onDisappear { hold?.cancel(); player?.pause(); camera.close() }
        .onChange(of: camera.taken) { _, now in
            (down, locked, slid) = (false, false, false)
            guard case .film(let url)? = now else { player = nil; return }
            player = AVPlayer(url: url)
            player?.play()
        }
        .sensoryFeedback(.impact, trigger: camera.recording)
    }

    private var top: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44).background(.black.opacity(0.45), in: .circle) }
                .accessibilityLabel("Close").opacity(camera.recording ? 0 : 1).disabled(camera.recording)
            Spacer()
        }
        .overlay {
            if let since = camera.since {
                HStack(spacing: 7) { Circle().fill(.red).frame(width: 8, height: 8); Text(since, style: .timer).monospacedDigit() }
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 34).background(.black.opacity(0.55), in: .capsule).fixedSize()
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private var live: some View {
        ZStack(alignment: .bottom) {
            CameraPicture(camera: camera).ignoresSafeArea()
                .gesture(MagnifyGesture().onChanged { value in
                    let from = zoomed ?? camera.zoom
                    zoomed = from
                    camera.zoom(to: from * value.magnification)
                }.onEnded { _ in zoomed = nil })
                .onTapGesture(count: 2) { if !camera.recording { camera.flip() } }
            VStack(spacing: 18) {
                Text(camera.recording ? locked ? "Tap to stop" : "Slide right to keep recording" : "Tap for a picture, hold for a video").font(.footnote.weight(.medium)).shadow(radius: 4)
                HStack {
                    Color.clear.frame(width: 52, height: 52)
                    Spacer()
                    shutter
                    Spacer()
                    if camera.recording {
                        Image(systemName: locked ? "lock.fill" : "lock.open").frame(width: 52, height: 52).background(.black.opacity(0.45), in: .circle).accessibilityHidden(true)
                    } else {
                        Button { camera.flip() } label: { Image(systemName: "arrow.triangle.2.circlepath.camera").font(.title3).frame(width: 52, height: 52).background(.black.opacity(0.45), in: .circle) }
                            .accessibilityLabel("Switch camera")
                    }
                }
                .frame(maxWidth: 340).padding(.horizontal, 28)
            }
            .padding(.bottom, 24)
        }
    }

    private var shutter: some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 4).frame(width: 80, height: 80).scaleEffect(camera.recording ? 1.12 : 1)
            RoundedRectangle(cornerRadius: locked ? 8 : 34, style: .continuous).fill(camera.recording ? .red : .white)
                .frame(width: locked ? 34 : 66, height: locked ? 34 : 66).scaleEffect(down && !locked ? 0.88 : 1)
        }
        .animation(.snappy(duration: 0.25), value: camera.recording).animation(.snappy(duration: 0.2), value: down).animation(.snappy(duration: 0.25), value: locked)
        .contentShape(.circle)
        .gesture(DragGesture(minimumDistance: 0).onChanged { finger in
            if !down {
                down = true
                guard !camera.recording else { return }
                hold = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled, down { camera.record() }
                }
            } else if camera.recording, !locked, finger.translation.width > 80 { (locked, slid) = (true, true) }
        }.onEnded { _ in
            let was = down
            (down, zoomed) = (false, nil)
            hold?.cancel()
            if slid { slid = false } else if camera.recording { camera.stop() } else if was { camera.shoot() }
        })
        .disabled(!camera.ready).opacity(camera.ready ? 1 : 0.4)
        .accessibilityElement().accessibilityLabel(camera.recording ? "Stop recording" : "Take a picture").accessibilityAddTraits(.isButton)
        .accessibilityAction { if camera.recording { camera.stop() } else { camera.shoot() } }
        .accessibilityAction(named: "Record a video") { locked = true; camera.record() }
    }

    private func review(_ taken: CameraModel.Taken) -> some View {
        ZStack(alignment: .bottom) {
            switch taken {
            case .picture(let image): Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .film: if let player { FilmPlayer(player: player) }
            }
            HStack {
                Button("Retake") { camera.again() }.frame(height: 48).padding(.horizontal, 24).background(.black.opacity(0.55), in: .capsule)
                Spacer()
                Button(taken.isFilm ? "Use video" : "Use picture") {
                    switch taken { case .picture(let image): picture(image); case .film(let url): camera.keeps = true; film(url) }
                    dismiss()
                }
                .frame(height: 48).padding(.horizontal, 24).background(.white, in: .capsule).foregroundStyle(.black)
            }
            .fontWeight(.semibold).buttonStyle(PressStyle()).padding(.horizontal, 20).padding(.bottom, 20)
        }
    }
}

@MainActor @Observable
final class CameraModel: NSObject {
    enum Taken: Equatable {
        case picture(UIImage), film(URL)
        var isFilm: Bool { if case .film = self { true } else { false } }
    }
    static let longest = 10 * 60.0  // seconds

    private(set) var ready = false
    private(set) var refused = false
    private(set) var problem: String?
    private(set) var taken: Taken?
    private(set) var since: Date?
    private(set) var recording = false
    private(set) var zoom: CGFloat = 1
    @ObservationIgnored var keeps = false                 // the video goes on into a message, so it stays on the disk
    @ObservationIgnored fileprivate let session = AVCaptureSession()
    @ObservationIgnored fileprivate weak var preview: AVCaptureVideoPreviewLayer? { didSet { turn() } }
    @ObservationIgnored private let line = DispatchQueue(label: "onyx.camera")
    @ObservationIgnored private let photos = AVCapturePhotoOutput()
    @ObservationIgnored private let films = AVCaptureMovieFileOutput()
    @ObservationIgnored private var lens: AVCaptureDeviceInput?
    @ObservationIgnored private var turning: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var watch: NSKeyValueObservation?
    @ObservationIgnored private var stopping = false      // let go before the recording had really begun

    func start() async {
        #if targetEnvironment(simulator)
        ready = true  // there is no camera; only the page can be looked at
        return
        #else
        guard await AVCaptureDevice.requestAccess(for: .video) else { return refuse("Onyx may not use the camera. Allow it in Settings.") }
        let sound = await AVCaptureDevice.requestAccess(for: .audio)
        session.beginConfiguration()
        session.sessionPreset = .high
        guard use(.back) || use(.front), session.canAddOutput(photos), session.canAddOutput(films) else {
            session.commitConfiguration()
            problem = "The camera could not be started."
            return
        }
        session.addOutput(photos)
        session.addOutput(films)
        films.maxRecordedDuration = CMTime(seconds: Self.longest, preferredTimescale: 600)
        if sound, let microphone = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(input) { session.addInput(input) }
        session.commitConfiguration()
        steady()
        run(true)
        ready = true
        #endif
    }

    private func refuse(_ words: String) { (problem, refused) = (words, true) }

    private func run(_ on: Bool) {
        let session = session
        line.async { if on { session.startRunning() } else { session.stopRunning() } }  // takes a moment, so not on the main thread
    }

    private func use(_ side: AVCaptureDevice.Position) -> Bool {
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        guard let device = AVCaptureDevice.DiscoverySession(deviceTypes: kinds, mediaType: .video, position: side).devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let old = lens
        if let old { session.removeInput(old) }
        guard session.canAddInput(input) else { if let old { session.addInput(old) }; return false }
        session.addInput(input)
        lens = input
        zoom(to: 1)
        turn()
        return true
    }

    func flip() {
        guard let lens, !recording else { return }
        session.beginConfiguration()
        _ = use(lens.device.position == .back ? .front : .back)
        session.commitConfiguration()
        steady()
    }

    private func steady() {
        if let connection = films.connection(with: .video), connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .auto }
    }

    /// 1 is the ordinary camera; the wide one lies below it.
    func zoom(to wish: CGFloat) {
        guard let device = lens?.device, (try? device.lockForConfiguration()) != nil else { return }
        let one = device.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1
        let base = device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera } ? one : 1
        let factor = min(max(wish * base, device.minAvailableVideoZoomFactor), min(device.maxAvailableVideoZoomFactor, 10 * base))
        device.videoZoomFactor = factor
        zoom = factor / base
        device.unlockForConfiguration()
    }

    /// Pictures and videos stand upright however the device is held.
    private func turn() {
        guard let device = lens?.device, let preview else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        turning = coordinator
        watch = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            Task { @MainActor in if let connection = self?.preview?.connection, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle } }
        }
    }

    private func level(_ connection: AVCaptureConnection?) {
        guard let connection, let angle = turning?.videoRotationAngleForHorizonLevelCapture, connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    func shoot() {
        guard ready, taken == nil, photos.connection(with: .video) != nil else { return }
        level(photos.connection(with: .video))
        photos.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    func record() {
        guard ready, !recording, taken == nil, films.connection(with: .video) != nil else { return }
        level(films.connection(with: .video))
        (recording, stopping) = (true, false)
        films.startRecording(to: .temporaryDirectory.appending(path: "Video \(UUID().uuidString.prefix(8)).mov"), recordingDelegate: self)
    }

    func stop() {
        guard recording else { return }
        if films.isRecording { films.stopRecording() } else { stopping = true }
    }

    func again() {
        drop()
        taken = nil
        run(true)
    }

    func close() {
        if films.isRecording { films.stopRecording() }
        if !keeps { drop() }
        run(false)
    }

    private func drop() { if case .film(let url)? = taken { try? FileManager.default.removeItem(at: url) } }

    fileprivate func began() {
        since = .now
        if stopping { films.stopRecording() }
    }

    fileprivate func finished(_ url: URL, _ good: Bool, _ seconds: Double) {
        (recording, since, stopping) = (false, nil, false)
        if good, seconds > 0.3 { taken = .film(url); run(false) } else { try? FileManager.default.removeItem(at: url) }
    }

    fileprivate func got(_ data: Data?) {
        guard let image = data.flatMap(UIImage.init) else { return }
        taken = .picture(image)
        run(false)
    }
}

extension CameraModel: AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        Task { @MainActor in got(data) }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        Task { @MainActor in began() }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        // a full disk or the longest time also come as an error, with a video that is fine
        let good = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        let seconds = output.recordedDuration.seconds
        Task { @MainActor in finished(url, good, seconds) }
    }
}

private struct CameraPicture: UIViewRepresentable {
    let camera: CameraModel
    final class Screen: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> Screen {
        let view = Screen()
        view.preview.session = camera.session
        view.preview.videoGravity = .resizeAspectFill
        camera.preview = view.preview
        return view
    }
    func updateUIView(_ view: Screen, context: Context) {}
}

private struct FilmPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let page = AVPlayerViewController()
        page.player = player
        page.showsPlaybackControls = true
        return page
    }
    func updateUIViewController(_ page: AVPlayerViewController, context: Context) { page.player = player }
}
