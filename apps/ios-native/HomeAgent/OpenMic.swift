// The microphone of the voice mode and of voice typing. iOS lets no app start listening while it is not on the screen, but one that already listens may go on.
// So the microphone opens once, when you start, and stays open until you end it; between your turns nothing is done with the sound.
import AVFoundation

@MainActor
final class OpenMic {
    static let shared = OpenMic()
    private(set) var on = false
    private let engine = AVAudioEngine()
    private let door = Door()
    private var changes: NSObjectProtocol?

    /// Where the sound goes now.
    func hand(to ear: ((AVAudioPCMBuffer) -> Void)?) { door.ear = ear }

    /// `typing`: nothing will be spoken, so music only gets quieter instead of stopping.
    func open(typing: Bool = false) throws {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP, .bluetoothHighQualityRecording]
        if typing { options.insert(.duckOthers) }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)  // or the sound that says it listens is cut off
        try session.setActive(true)
        try begin()
        on = true
        if changes == nil {  // headphones went in or out: go on with the new microphone
            changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { guard let self, self.on else { return }; try? self.begin() }
            }
        }
    }

    private func begin() throws {
        let node = engine.inputNode, door = door
        node.removeTap(onBus: 0)
        engine.stop()
        let natural = node.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { throw Trouble("The microphone is busy.") }
        node.installTap(onBus: 0, bufferSize: 4096, format: natural) { buffer, _ in door.ear?(buffer) }
        engine.prepare()
        try engine.start()
    }

    func close() {
        guard on else { return }
        on = false
        door.ear = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private final class Door: @unchecked Sendable {
        private let lock = NSLock()
        private var now: ((AVAudioPCMBuffer) -> Void)?
        var ear: ((AVAudioPCMBuffer) -> Void)? { get { lock.withLock { now } } set { lock.withLock { now = newValue } } }
    }
}
