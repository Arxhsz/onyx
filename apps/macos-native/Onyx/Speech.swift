// Speaking commands: the words are recognized on this Mac and go to Reflex here. Other computers have their own
// panel, shared with the iPhone (FromPhone/ReflexPanel.swift).
import Carbon.HIToolbox
import Observation
import SwiftUI

@MainActor let sharedSpeech = Speech()

@MainActor @Observable
final class Speech {
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    private(set) var on = false                  // for this Mac, not for another computer

    var listening: Bool { on && sharedTalk.acts }

    /// Control, Option and O, from any app. This kind of shortcut needs no permission.
    func shortcut() {
        guard hotKey == nil else { return }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { sharedSpeech.toggle() } }
            return noErr
        }, 1, &kind, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_O), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4F6E7978, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }

    /// Goes on listening from one command to the next until it is ended.
    func toggle() {
        if listening { stopped(); return }
        sharedTalk.stop()
        on = true
        sharedTalk.start(sharedStore) { session, words, last in sharedControl.hear(session, words, last: last, remote: false) }
    }

    func stopped() {
        if listening { on = false; sharedTalk.stop() }
        on = false
    }
}

/// In the menu bar's menu.
struct SpeechMenu: View {
    let show: (() -> Void) -> Void

    var body: some View {
        Button(sharedSpeech.listening ? "Stop listening" : "Speak a command (Control-Option-O)") { sharedSpeech.toggle() }
        if sharedStore.devices.contains(where: { $0.online && !$0.you && $0.control != "off" }) {
            Button("Speak to another computer\u{2026}") { show { sharedStore.panel = .reflex } }
        }
    }
}
