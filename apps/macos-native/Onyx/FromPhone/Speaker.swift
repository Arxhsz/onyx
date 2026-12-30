// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Reads sentences aloud, one after the other. The voice is made on your PC; when it is not there, this device uses its own.
// Both go through the same player, so that the orb moves with what is really heard.
import AVFoundation

@MainActor
final class Narrator {
    /// A sentence as a WAV file from the PC, or nothing when the PC cannot do it.
    var fetch: ((String) async -> Data?)?
    private struct Part { let words: String, from: Int64, to: Int64, loud: [Float] }
    private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private static let slice = 480                       // a fiftieth of a second
    private var parts: [Part] = []                       // what is still to be heard, and what is heard now
    private var line: [(words: String, sound: Task<AVAudioPCMBuffer?, Never>?)] = []
    private var work: Task<Void, Never>?
    private var pcAway = false                           // for the rest of this answer
    private var synthesizer: AVSpeechSynthesizer?

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    /// A man's voice, for this device's own one. The PC knows by itself.
    static var male = false

    /// For a new answer: the PC is asked again.
    func begin() { quiet(); pcAway = false }

    func say(_ words: String) {
        line.append((words, nil))
        ahead()
        if work == nil { work = Task { await run() } }
    }

    /// The PC makes one sentence after the other, so only the next few are asked for.
    private func ahead() {
        guard !pcAway, let fetch else { return }
        let format = format
        for n in line.indices.prefix(3) where line[n].sound == nil {
            let words = line[n].words
            line[n].sound = Task { await fetch(words).flatMap { Self.read($0, format) } }
        }
    }

    func quiet() {
        work?.cancel(); work = nil
        line.forEach { $0.sound?.cancel() }
        line = []; parts = []
        synthesizer?.stopSpeaking(at: .immediate)
        player.stop()
    }

    func close() { quiet(); engine.stop() }

    /// Something is heard now, or will be in a moment.
    var busy: Bool { !line.isEmpty || heard || (engine.isRunning && parts.contains { $0.to > now }) }
    /// Something is heard right now.
    var heard: Bool { current != nil }
    var words: String? { current?.words }

    /// How loud it is at this moment, 0 to 1.
    func level() -> Double {
        guard let part = current else { return 0 }
        let place = Int(now - part.from) / Self.slice
        return part.loud.indices.contains(place) ? Double(part.loud[place]) : 0
    }

    private var current: Part? { let now = now; return engine.isRunning ? parts.first { $0.from <= now && now < $0.to } : nil }
    private var now: Int64 { player.lastRenderTime.flatMap(player.playerTime(forNodeTime:))?.sampleTime ?? 0 }

    private func run() async {
        while !Task.isCancelled, let next = line.first {
            var sound = await next.sound?.value
            guard !Task.isCancelled else { return }
            if sound == nil { pcAway = true; sound = await own(next.words) }
            guard !Task.isCancelled else { return }
            if let sound { play(sound, next.words) }
            line.removeFirst()
            ahead()
        }
        if !Task.isCancelled { work = nil }
    }

    private func play(_ sound: AVAudioPCMBuffer, _ words: String) {
        do { if !engine.isRunning { parts = []; player.stop(); try engine.start() } } catch { return }
        if !player.isPlaying { player.play() }
        let now = now, from = max(now, parts.last?.to ?? 0)
        parts.removeAll { $0.to <= now }
        parts.append(Part(words: words, from: from, to: from + Int64(sound.frameLength), loud: Self.loudness(sound)))
        player.scheduleBuffer(sound, completionHandler: nil)
    }

    nonisolated private static func loudness(_ sound: AVAudioPCMBuffer) -> [Float] {
        guard let samples = sound.floatChannelData?[0] else { return [] }
        let count = Int(sound.frameLength)
        return stride(from: 0, to: count, by: slice).map { start in
            var sum: Float = 0
            let end = min(count, start + slice)
            for n in start..<end { sum += samples[n] * samples[n] }
            return min(1, (sum / Float(end - start)).squareRoot() * 5)
        }
    }

    nonisolated private static func read(_ data: Data, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        // 44 bytes of WAV header, then 16-bit samples, 24000 a second: what the PC sends
        guard data.count > 44 + 480 else { return nil }
        let count = (data.count - 44) / 2
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let to = out.floatChannelData?[0] else { return nil }
        data.withUnsafeBytes { raw in for n in 0..<count { to[n] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: 44 + n * 2, as: Int16.self))) / 32768 } }
        out.frameLength = AVAudioFrameCount(count)
        return out
    }

    // MARK: this device's own voice

    private func own(_ words: String) async -> AVAudioPCMBuffer? {
        let speaker = AVSpeechSynthesizer(), utterance = AVSpeechUtterance(string: words), collected = Collected(format)
        utterance.voice = Self.voice()
        synthesizer = speaker
        defer { synthesizer = nil }
        return await withTaskGroup(of: AVAudioPCMBuffer?.self) { group in
            group.addTask {
                await withCheckedContinuation { done in
                    let once = Once(done)
                    collected.finished = { once.end($0) }
                    speaker.delegate = collected
                    speaker.write(utterance) { collected.add($0) }
                    // a voice that never answers must not end the conversation
                    DispatchQueue.global().asyncAfter(deadline: .now() + 12) { once.end(collected.all()) }
                }
            }
            return await group.next() ?? nil
        }
    }

    /// The best voice this device has for its language.
    private static func voice() -> AVSpeechSynthesisVoice? {
        let mine = AVSpeechSynthesisVoice.currentLanguageCode()
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == mine && !$0.voiceTraits.contains(.isNoveltyVoice) }.sorted { $0.quality.rawValue > $1.quality.rawValue }
        return all.first { $0.gender == (male ? .male : .female) } ?? all.first { $0.quality != .default } ?? AVSpeechSynthesisVoice(language: mine)
    }
}

private final class Once: @unchecked Sendable {
    private var waiting: CheckedContinuation<AVAudioPCMBuffer?, Never>?
    private let lock = NSLock()
    init(_ waiting: CheckedContinuation<AVAudioPCMBuffer?, Never>) { self.waiting = waiting }
    func end(_ sound: AVAudioPCMBuffer?) { lock.withLock { let one = waiting; waiting = nil; return one }?.resume(returning: sound) }
}

/// Puts the pieces of the device's voice together, in the form the player wants.
private final class Collected: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var finished: (AVAudioPCMBuffer?) -> Void = { _ in }
    private let format: AVAudioFormat, lock = NSLock()
    private var samples: [Float] = [], converter: AVAudioConverter?
    init(_ format: AVAudioFormat) { self.format = format }

    /// The iPhone ends with an empty piece, the Mac only says it here.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finished(all()) }

    func add(_ piece: AVAudioBuffer) {
        guard let piece = piece as? AVAudioPCMBuffer, piece.frameLength > 0 else { finished(all()); return }  // an empty piece is the end
        if converter?.inputFormat != piece.format { converter = AVAudioConverter(from: piece.format, to: format); converter?.primeMethod = .none }
        let room = AVAudioFrameCount(Double(piece.frameLength) * format.sampleRate / piece.format.sampleRate) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : piece
        }
        if let from = out.floatChannelData?[0] { lock.withLock { samples += UnsafeBufferPointer(start: from, count: Int(out.frameLength)) } }
    }

    func all() -> AVAudioPCMBuffer? {
        let samples = lock.withLock { self.samples }
        guard !samples.isEmpty, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let to = out.floatChannelData?[0] else { return nil }
        for (n, one) in samples.enumerated() { to[n] = one }
        out.frameLength = AVAudioFrameCount(samples.count)
        return out
    }
}
