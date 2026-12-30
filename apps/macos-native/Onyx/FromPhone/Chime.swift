// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The four sounds of Onyx, on alerts and, quietly, inside the app.
import AudioToolbox
import UserNotifications

/// The microphone opens and closes with sounds of their own. Not alerts, so they have their own switch.
@MainActor enum Cue: String {
    case listen, heard
    static let key = "voiceSounds"
    private static var loaded: [Cue: SystemSoundID] = [:]

    func play() {
        guard Pref.on(Self.key) else { return }
        if Self.loaded[self] == nil, let url = Bundle.main.url(forResource: "onyx-" + rawValue, withExtension: "wav") {
            var id: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError { Self.loaded[self] = id }
        }
        if let id = Self.loaded[self] { AudioServicesPlaySystemSound(id) }
    }
}

/// The most important one first: of several within two seconds, only that one is heard.
enum Chime: String, CaseIterable {
    case approval, question, error, complete

    static let on = "sounds", inApp = "soundsInApp"
    var key: String { "sound-" + rawValue }
    var file: String { "onyx-" + rawValue + ".wav" }
    var weight: Int { Self.allCases.count - Self.allCases.firstIndex(of: self)! }
    var wanted: Bool { Pref.on(Self.on) && Pref.on(key) }

    /// The system plays alert sounds by itself, from a file. The one inside the app moves with every update, and then the system can lose
    /// it and play its own tone until the device restarts. So alerts use a copy in Library/Sounds, which stays where it is.
    /// The number goes up when the sounds change, because the system also remembers old ones by name.
    private var copy: String { "onyx-1-" + rawValue + ".wav" }
    private static let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appending(path: "Sounds")
    var alertSound: UNNotificationSound {
        let there = FileManager.default.fileExists(atPath: Self.folder.appending(path: copy).path)
        return UNNotificationSound(named: UNNotificationSoundName(there ? copy : file))
    }

    static func prepare() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for chime in allCases {
            guard let url = Bundle.main.url(forResource: "onyx-" + chime.rawValue, withExtension: "wav"), let sound = try? Data(contentsOf: url) else { continue }
            let place = folder.appending(path: chime.copy)
            if (try? Data(contentsOf: place)) != sound { try? sound.write(to: place, options: .atomic) }
            #if os(iOS)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.none], ofItemAtPath: place.path)  // also while the phone is locked
            #endif
        }
    }
    var label: String {
        switch self {
        case .approval: "Needs approval"
        case .question: "Question"
        case .error: "Error"
        case .complete: "Finished"
        }
    }

    /// A system sound: it follows silent mode and leaves music, the microphone and the app's own silence alone.
    @MainActor func play() {
        if Self.loaded[self] == nil, let url = Bundle.main.url(forResource: "onyx-" + rawValue, withExtension: "wav") {
            var id: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError { Self.loaded[self] = id }
        }
        if let id = Self.loaded[self] { AudioServicesPlaySystemSound(id) }
    }

    @MainActor private static var loaded: [Chime: SystemSoundID] = [:]
}