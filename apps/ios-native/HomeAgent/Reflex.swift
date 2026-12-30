// Onyx Reflex: simple commands happen on a computer while you are still speaking. The words are made on this device;
// only they are sent, to the computer you picked. The phone itself is never controlled.
import SwiftUI

/// One of your computers.
struct Device: Identifiable, Equatable {
    let id: String, name: String, system: String, control: String
    let online: Bool, home: Bool, steer: Bool, you: Bool
    var icon: String { system == "mac" ? "macbook" : "desktopcomputer" }
}

struct ReflexNews: Equatable {
    let device: String, session: String, state: String, words: String
    var careful = false, did: [String] = []
}

/// Speaking to a computer: the voice mode listens and sends the words there, until you end it.
@MainActor @Observable
final class Reflex {
    private(set) var question: ReflexNews?
    @ObservationIgnored private weak var store: Store?

    static func ready(_ store: Store) -> [Device] { store.devices.filter { $0.online && $0.control != "off" && !$0.you } }

    /// Begins with the computer used last. Without one the page says what is missing.
    func begin(_ store: Store) {
        let ready = Self.ready(store), last = UserDefaults.standard.string(forKey: "reflexDevice")
        if let device = ready.first(where: { $0.id == last }) ?? ready.first { start(device, store) } else { store.panel = .reflex }
    }

    func start(_ device: Device, _ store: Store) {
        self.store = store
        question = nil
        sharedTalk.stop()
        sharedTalk.start(store, on: device.name) { [weak store] session, words, last in
            store?.send(["op": "reflex", "device": device.id, "session": session, "text": words, "final": last])
        }
    }

    func heard(_ news: ReflexNews) {
        switch news.state {
        case "done", "failed": sharedTalk.note(news.words, news.state == "done")
        case "ask":
            withAnimation(.snappy) { question = news }
            Task {
                try? await Task.sleep(for: .seconds(60))  // a later Yes no longer counts
                if question == news { withAnimation(.snappy) { question = nil } }
            }
        case "stopped":  // Stop, Esc twice or the end of the connection there
            withAnimation(.snappy) { question = nil }
            if sharedTalk.paused(news.words) { return }
            if sharedTalk.acts { sharedTalk.stop(); store?.notice = news.words.isEmpty ? "Reflex was stopped there." : news.words }
        case "model": sharedTalk.pass(news.words, did: news.did, careful: news.careful)
        default: break
        }
    }

    func answer(_ ok: Bool) {
        guard let asked = question else { return }
        store?.send(["op": "reflexAnswer", "session": asked.session, "ok": ok])
        withAnimation(.snappy) { question = nil }
    }
}

@MainActor let sharedReflex = Reflex()

/// A step that only a Yes starts.
struct ReflexQuestion: View {
    @Environment(\.theme) private var theme

    var body: some View {
        if let (words, answer) = asked {
            VStack(spacing: 12) {
                Text(words).font(.headline).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button { answer(false) } label: { Text("No").frame(maxWidth: .infinity).frame(height: 44).background(.white.opacity(0.12), in: .capsule) }
                    Button { answer(true) } label: { Text("Yes").fontWeight(.semibold).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 44).background(theme.accent, in: .capsule) }
                }
                .buttonStyle(PressStyle())
            }
            .transition(.opacity)
        }
    }

    private var asked: (String, (Bool) -> Void)? {
        #if os(macOS)
        if let own = sharedControl.question { return (own.words, { sharedControl.confirm(own.session, $0) }) }
        #endif
        return sharedReflex.question.map { ($0.words, { sharedReflex.answer($0) }) }
    }
}

struct ReflexPanel: View {
    @Environment(Store.self) private var store
    @AppStorage("reflexDevice") private var chosen = ""

    var body: some View {
        let ready = Reflex.ready(store)
        if ready.isEmpty {
            ContentUnavailableView("No computer to control", systemImage: "desktopcomputer",
                                   description: Text("Open Onyx on your PC or Mac and switch on control in its settings. It can only be switched on there."))
        } else {
            VStack(spacing: 10) {
                Text("Which computer?").font(.headline).padding(.bottom, 6)
                ForEach(ready) { device in
                    Button { chosen = device.id; sharedReflex.start(device, store) } label: {
                        HStack { Text(device.name).fontWeight(.medium); Spacer(); if device.id == chosen { Image(systemName: "checkmark") } }
                            .padding(.horizontal, 18).frame(height: 54).background(.white.opacity(0.08), in: .rect(cornerRadius: 16)).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                }
                Text("Say one thing after the other. It is done while you speak, until you end it.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 8)
                Spacer()
            }
            .padding(20)
        }
    }
}
