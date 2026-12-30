// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Speech to text on this device. No server is involved and there is none to fall back to: without a model on the device it says so.
// Knows nothing about the app, so other parts, and other Apple devices, can listen with it too.
import AVFoundation
import Speech

struct Trouble: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

@MainActor
final class Listener {
    /// Everything heard so far, again with every change while you still talk, and whether those words are settled.
    var words: (_ all: String, _ settled: Bool) -> Void = { _, _ in }
    var note: (String) -> Void = { _ in }
    /// While this says yes, broken recognition is no failure: the sound is kept and turned into words as soon as that works again.
    var patient: () -> Bool = { false }
    private(set) var failure: Error?
    private var ear: Ear?
    private var analyzer: SpeechAnalyzer?
    private var reading: Task<Void, Never>?
    private var settled = ""
    private var ended = false, closing = false, broken = false, again = false  // again: recognition was begun anew and has settled nothing yet
    private var repair: Task<Void, Never>?

    /// `ready` runs right before the microphone opens. A file is used instead of the microphone in tests.
    func start(file: URL? = nil, held: Bool = false, ready: () throws -> Void = {}) async throws {
        #if DEBUG
        if let script = ProcessInfo.processInfo.environment["ONYX_SPEECH_SCRIPT"] {  // the simulator has no speech model
            reading = Task { [weak self] in
                var said = ""
                for word in script.split(separator: " ") {
                    try? await Task.sleep(for: .milliseconds(450))
                    said += (said.isEmpty ? "" : " ") + word
                    self?.heard(said, false)
                }
            }
            if held { try ready() }
            return
        }
        #endif
        let (module, language) = try await pick()
        try await install(module, language)
        guard !ended else { return }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw Trouble("The speech model isn't ready on this device. Try again in a moment.") }
        let ear = Ear(format: format)
        self.ear = ear
        try await connect(module, ear)
        guard !ended else { stop(); return }
        if let file { ear.play(file) } else {
            try ready()
            #if os(iOS)
            if held { OpenMic.shared.hand(to: { ear.take($0) }); return }  // it stays open while the app is not on the screen
            #endif
            try ear.open()
        }
    }

    /// Starts recognition with everything that has no settled words yet.
    private func connect(_ module: any SpeechModule, _ ear: Ear) async throws {
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .lingering))
        broken = false
        self.analyzer = analyzer
        reading = Task { [weak self] in
            var trouble: Error?
            do {
                if let module = module as? SpeechTranscriber {
                    for try await part in module.results { self?.heard(String(part.text.characters), part.isFinal, part.range.end.seconds) }
                } else if let module = module as? DictationTranscriber {
                    for try await part in module.results { self?.heard(String(part.text.characters), part.isFinal, part.range.end.seconds) }
                }
            } catch { trouble = error }
            self?.over(trouble)
        }
        ear.pour(into: feed)
        try await analyzer.start(inputSequence: input)
    }

    /// Recognition ended by itself: iOS may take the speech model away from an app that is not on the screen.
    private func over(_ trouble: Error?) {
        guard !ended, trouble != nil || !closing else { return }
        broken = true
        if closing { return }  // `finish` sees to it
        guard repair == nil else { return }
        repair = Task { _ = await mend(); repair = nil }
    }

    private func mend() async -> Bool {
        var tries = 0
        while !ended, broken, let ear {
            tries += 1
            if tries > 1 { try? await Task.sleep(for: .seconds(patient() ? 3 : 1)) }
            guard !ended else { return false }
            do {
                let (module, _) = try await pick()
                again = true
                try await connect(module, ear)
                try? await Task.sleep(for: .seconds(1))  // does it hold?
                if !broken { return true }
            } catch {
                broken = true
                if tries >= 4, !patient() { failure = error; return false }
            }
            if tries >= 12, !patient() { failure = Trouble("Speech recognition stopped."); return false }
        }
        return !broken
    }

    #if DEBUG
    /// Recognition dies, as if the system had taken it away.
    func breakDown() { if let analyzer { Task { await analyzer.cancelAndFinishNow() } } }
    #endif

    /// Forgets what was heard so far; what comes next starts empty.
    func startOver() { settled = "" }

    func level() -> Double {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ONYX_SPEECH_SCRIPT"] != nil { return .random(in: 0.1...1) }
        #endif
        return ear?.level() ?? 0
    }

    func closeMicrophone() {
        #if os(iOS)
        if OpenMic.shared.on { OpenMic.shared.hand(to: nil) }
        #endif
        ear?.close()
    }

    /// Waits for the last words.
    func finish() async {
        closing = true
        closeMicrophone()
        await repair?.value
        for _ in 0..<3 where !ended && failure == nil {
            do { try await analyzer?.finalizeAndFinishThroughEndOfInput() } catch { await analyzer?.cancelAndFinishNow(); broken = analyzer != nil }
            await reading?.value
            guard broken, await mend() else { break }
        }
        ended = true
        (analyzer, ear) = (nil, nil)
    }

    func stop() {
        ended = true
        closeMicrophone()
        reading?.cancel()
        repair?.cancel()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        (analyzer, ear) = (nil, nil)
    }

    private func heard(_ text: String, _ final: Bool, _ until: Double = 0) {
        guard !ended else { return }
        let joint = again && !settled.isEmpty && settled.last?.isWhitespace == false && text.first?.isWhitespace == false ? " " : ""
        let all = settled + joint + text
        if final { settled = all; again = false; ear?.settled(until) }
        words(all.trimmingCharacters(in: .whitespacesAndNewlines), final)
    }

    // MARK: the model on this device

    private func pick() async throws -> (any SpeechModule, Locale) {
        let wanted = [Locale.current] + Locale.preferredLanguages.map(Locale.init(identifier:))
        if SpeechTranscriber.isAvailable {
            for locale in wanted {
                if let found = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                    return (SpeechTranscriber(locale: found, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: []), found)
                }
            }
        }
        for locale in wanted {  // older devices and more languages; also runs on the device
            if let found = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                return (DictationTranscriber(locale: found, preset: .progressiveLongDictation), found)
            }
        }
        throw Trouble("This device can't turn \(name(Locale.current)) speech into text by itself.")
    }

    private func name(_ locale: Locale) -> String { Locale.current.localizedString(forIdentifier: locale.identifier) ?? "your language" }

    /// The system keeps speech models apart from apps and downloads one the first time a language is used.
    private func install(_ module: any SpeechModule, _ language: Locale) async throws {
        let status = await AssetInventory.status(forModules: [module])
        if status == .installed { return }
        guard status != .unsupported else { throw Trouble("This device can't turn speech into text by itself.") }
        do {
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
            let progress = request.progress
            let telling = Task { @MainActor [weak self] in
                while !Task.isCancelled, let self, !ended {
                    note("Getting \(name(language)) speech for this device, only once… \(Int(progress.fractionCompleted * 100))%")
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            defer { telling.cancel() }
            try await request.downloadAndInstall()
        } catch { throw Trouble("The speech model could not be downloaded. Check your internet and try again.") }
    }
}
/// Takes sound from the microphone and hands it on in the form the speech model wants. Works off the main thread.
private final class Ear: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let format: AVAudioFormat
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var kept: [AVAudioPCMBuffer] = [], keptFrom = 0.0  // sound without settled words yet, and where it begins in what the model has heard
    private var closed = false
    private var converter: AVAudioConverter?
    private var running = false
    private var changes: NSObjectProtocol?
    private let lock = NSLock()
    private var loudest: Float = 0

    init(format: AVAudioFormat) { self.format = format }

    /// A model that begins now gets everything first that is still without words.
    func pour(into new: AsyncStream<AnalyzerInput>.Continuation) {
        lock.withLock {
            feed?.finish()
            feed = new
            keptFrom = 0
            kept.forEach { new.yield(AnalyzerInput(buffer: $0)) }
            if closed { new.finish() }
        }
    }

    /// The words up to this second will not change any more.
    func settled(_ until: Double) {
        lock.withLock {
            var gone = 0  // the end of a sentence is told a little late: the next word may have begun
            while gone < kept.count, keptFrom + length(kept[gone]) <= until - 0.35 { keptFrom += length(kept[gone]); gone += 1 }
            kept.removeFirst(gone)
        }
    }

    private func length(_ buffer: AVAudioPCMBuffer) -> Double { Double(buffer.frameLength) / format.sampleRate }

    func open() throws {
        let node = engine.inputNode
        let natural = node.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "The microphone is busy."]) }
        node.installTap(onBus: 0, bufferSize: 4096, format: natural) { [self] buffer, _ in pass(buffer) }
        engine.prepare()
        do { try engine.start() } catch { node.removeTap(onBus: 0); throw error }
        running = true
        if changes == nil {  // headphones went in or out: go on with the new microphone
            changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self, running else { return }
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
                running = false
                try? open()
            }
        }
    }

    /// The loudest moment since the last time this was asked, 0 to 1.
    func level() -> Double {
        let peak = lock.withLock { defer { loudest = 0 }; return loudest }
        return min(1, max(0.08, Double(1 + 20 * log10(max(peak, 0.0001)) / 50)))
    }

    func close() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            running = false
        }
        lock.withLock { closed = true; feed?.finish() }
    }

    /// Sound from a microphone that somebody else keeps open.
    func take(_ buffer: AVAudioPCMBuffer) { pass(buffer) }

    private func pass(_ buffer: AVAudioPCMBuffer) {
        if let samples = buffer.floatChannelData?[0] {
            var peak: Float = 0
            for i in stride(from: 0, to: Int(buffer.frameLength), by: 4) { peak = max(peak, abs(samples[i])) }
            lock.withLock { loudest = max(loudest, peak) }
        }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none  // no silence added between buffers
        }
        let room = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 16
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        guard out.frameLength > 0 else { return }
        lock.withLock {
            guard !closed else { return }
            kept.append(out)
            if kept.count > 20_000 { keptFrom += length(kept.removeFirst()) }  // half an hour without a word is enough
            feed?.yield(AnalyzerInput(buffer: out))
        }
    }

    /// For tests: a recording at the speed it was spoken, in place of the microphone.
    func play(_ url: URL) {
        Task.detached { [self] in
            guard let file = try? AVAudioFile(forReading: url) else { return }
            let size = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
            while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: size), (try? file.read(into: buffer)) != nil {
                pass(buffer)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
