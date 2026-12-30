// Talking into the message box: the microphone button, the Live Activity, and what happens to the words.
import AVFoundation
import SwiftUI

/// One microphone, shared by the message box and by the buttons on the Live Activity.
@MainActor let sharedVoice = Voice()

@MainActor @Observable
final class Voice {
    enum State { case off, preparing, listening, finishing }

    private(set) var state = State.off
    private(set) var levels = Voice.flat
    private(set) var started = Date.now
    /// Gets the words as they come, for whoever wants to act while you still talk.
    @ObservationIgnored var follow: ((_ words: String, _ settled: Bool) -> Void)?
    /// The voice mode keeps the microphone, the sound and what the Live Activity shows itself.
    @ObservationIgnored var hosted = false
    /// Tells the part that keeps the app connected that the sound is free again.
    @ObservationIgnored var released: (() -> Void)?
    private static let flat = [Double](repeating: 0.08, count: 14)
    @ObservationIgnored private weak var store: Store?
    @ObservationIgnored private var listener: Listener?
    @ObservationIgnored private var before = ""        // what you typed yourself
    @ObservationIgnored private var written = ""       // what this put in the box last
    @ObservationIgnored private var meter: Task<Void, Never>?

    init() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.ended.rawValue
            MainActor.assumeIsolated { if ended { self?.goOn() } }
        }
    }

    /// After a phone call it listens again, if iOS lets it. What you said before stays either way.
    private func goOn() {
        guard state == .listening, !hosted, OpenMic.shared.on else { return }
        do { try OpenMic.shared.open(typing: true) } catch { Task { await finish() } }
    }

    // MARK: start and stop

    func start(_ store: Store) async {
        guard state == .off else { return }
        state = .preparing
        self.store = store
        store.notice = ""
        let mine = Listener()
        listener = mine
        mine.patient = { UIApplication.shared.applicationState != .active }
        mine.note = { [weak self] in if self?.listener === mine { store.notice = $0 } }
        mine.words = { [weak self] words, settled in if self?.listener === mine { self?.heard(words, settled) } }
        before = store.draft
        written = store.draft
        do {
            #if DEBUG
            let file = ProcessInfo.processInfo.environment["ONYX_SPEECH_FILE"].map { URL(fileURLWithPath: $0) }
            #else
            let file: URL? = nil
            #endif
            if file == nil, ProcessInfo.processInfo.environment["ONYX_SPEECH_SCRIPT"] == nil {
                guard await AVAudioApplication.requestRecordPermission() else { throw Trouble("Allow the microphone in \(ThisDevice.name) Settings, Onyx.") }
            }
            let hosted = hosted
            try await mine.start(file: file, held: true) { if !hosted { try OpenMic.shared.open(typing: true) } }
            guard listener === mine else { mine.stop(); return }
            store.notice = ""
            started = .now
            if !hosted { Cue.listen.play() }
            withAnimation(.snappy) { state = .listening }
            measure(mine)
        } catch {
            guard listener === mine else { return }
            stop()
            store.notice = error.localizedDescription
        }
    }

    /// Ends listening and waits for the last words.
    func finish() async {
        guard state == .listening, let mine = listener else { stop(); return }
        withAnimation(.snappy) { state = .finishing }
        mine.closeMicrophone()
        let time = UIApplication.shared.beginBackgroundTask()  // for the last words, now that the microphone no longer keeps the app awake
        defer { UIApplication.shared.endBackgroundTask(time) }
        release()
        if !hosted { Cue.heard.play() }
        await mine.finish()
        guard listener === mine else { return }
        if let failure = mine.failure { store?.notice = "Speech: " + failure.localizedDescription }
        listener = nil
        settle(done: true)
        withAnimation(.snappy) { state = .off }
    }

    /// Ends and takes the spoken words out of the box again.
    func discard() {
        guard state != .off else { return }
        let typed = store?.draft == written ? before : nil
        stop()
        if let typed { store?.draft = typed }
    }

    /// Ends at once and keeps what is already in the box.
    func stop() {
        guard state != .off else { return }
        listener?.stop()
        listener = nil
        settle(done: false)
        release()
        withAnimation(.snappy) { state = .off }
    }

    private func release() {
        guard !hosted else { return }
        OpenMic.shared.close()
        released?()
    }

    private func heard(_ words: String, _ settled: Bool) {
        guard let store else { return }
        if store.draft != written {  // you typed in between, so go on from there
            before = store.draft
            written = store.draft
            listener?.startOver()
            return
        }
        written = before.isEmpty || words.isEmpty || before.last?.isWhitespace == true ? before + words : before + " " + words
        store.draft = written
        follow?(words, settled)
    }

    // MARK: what is seen of it

    private func measure(_ mine: Listener) {
        tell(.listening)
        meter = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(110))
                guard let self, !Task.isCancelled else { return }
                if mine.failure != nil { await finish(); return }
                levels = Array(levels.dropFirst()) + [max(0.08, mine.level())]
                count += 1
                if count % 5 == 0 { tell(.listening) }
            }
        }
    }

    /// What the Live Activity shows. The voice mode says that itself.
    private func tell(_ step: ReplyActivity.Spoken.Step) {
        guard !hosted, let store else { return }
        store.background.voice = .init(status: "", symbol: "waveform", title: "Voice typing", since: started, beat: Int(Date.now.timeIntervalSince1970 / 30),
                                       voice: .init(step: step, words: Pref.on(Pref.details) ? String(written.suffix(140)) : "", typing: true))
    }

    private func settle(done: Bool) {
        meter?.cancel()
        meter = nil
        levels = Self.flat
        guard !hosted, let store else { return }
        guard done, UIApplication.shared.applicationState != .active else { store.background.voice = nil; return }
        tell(.done)  // outside the app you see for a moment that the words are in the box
        let time = UIApplication.shared.beginBackgroundTask()
        Task {
            try? await Task.sleep(for: .seconds(4))
            if store.background.voice?.voice?.step == .done { store.background.voice = nil }
            try? await Task.sleep(for: .seconds(1))
            UIApplication.shared.endBackgroundTask(time)
        }
    }
}
