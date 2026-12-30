// Talking into the message box. The words are recognized on this Mac.
import AVFoundation
import SwiftUI

@MainActor let sharedVoice = Voice()

@MainActor @Observable
final class Voice {
    enum State { case off, preparing, listening, finishing }
    private(set) var state = State.off
    private(set) var levels = Voice.flat
    private(set) var started = Date.now
    private static let flat = [Double](repeating: 0.08, count: 24)
    /// Gets the words as they come, for whoever wants to act while you still talk.
    @ObservationIgnored var follow: ((_ words: String, _ settled: Bool) -> Void)?
    @ObservationIgnored private weak var store: Store?
    @ObservationIgnored private var listener: Listener?
    @ObservationIgnored private var before = ""        // what you typed yourself
    @ObservationIgnored private var written = ""       // what this put in the box last
    @ObservationIgnored private var meter: Task<Void, Never>?

    func start(_ store: Store) async {
        guard state == .off else { return }
        state = .preparing
        self.store = store
        store.notice = ""
        let mine = Listener()
        listener = mine
        mine.note = { [weak self] in if self?.listener === mine { store.notice = $0 } }
        mine.words = { [weak self] words, settled in if self?.listener === mine { self?.heard(words, settled) } }
        before = store.draft
        written = store.draft
        do {
            var file: URL?
            #if DEBUG
            file = ProcessInfo.processInfo.environment["ONYX_SPEECH_FILE"].map { URL(fileURLWithPath: $0) }
            #endif
            if file == nil {
                guard await AVAudioApplication.requestRecordPermission() else { throw Trouble("Allow the microphone in System Settings, Privacy & Security, Microphone.") }
            }
            try await mine.start(file: file)
            guard listener === mine else { mine.stop(); return }
            store.notice = ""
            started = .now
            if follow == nil { Cue.listen.play() }
            withAnimation(.snappy) { state = .listening }
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(110))
                    guard let self, !Task.isCancelled else { return }
                    if mine.failure != nil { await finish(); return }
                    levels = Array(levels.dropFirst()) + [max(0.08, mine.level())]
                }
            }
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
        if follow == nil { Cue.heard.play() }
        await mine.finish()
        guard listener === mine else { return }
        if let failure = mine.failure { store?.notice = "Speech: " + failure.localizedDescription }
        close()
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
        close()
    }

    private func close() {
        listener = nil
        meter?.cancel()
        levels = Self.flat
        withAnimation(.snappy) { state = .off }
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
}

struct Wave: View {
    let levels: [Double], color: Color, height: CGFloat
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in Capsule().fill(color).frame(width: 2.5, height: max(3, height * level)) }
        }
        .frame(height: height).animation(.linear(duration: 0.11), value: levels).accessibilityHidden(true)
    }
}
