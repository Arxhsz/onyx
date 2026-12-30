// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Hands-free: it listens, sends when you pause, reads the answer out and listens again. Your words are recognized on this device; the voice is
// made on your PC, or by this device when the PC is away. On the iPhone it goes on while the app is not on the screen, until you end it.
// The microphone stays open while it thinks and speaks, so you can talk over it. Reflex is the same without a voice: what you say is done at once.
import AVFoundation
import SwiftUI

@MainActor let sharedTalk = Talk()

@MainActor @Observable
final class Talk: NSObject {
    enum Step { case off, listening, thinking, speaking }
    struct Line: Identifiable { let id = UUID(); let text: String, good: Bool }
    typealias Act = (_ session: String, _ words: String, _ last: Bool) -> Void
    private enum Turn { case said(String), asked, broken }

    private(set) var step = Step.off
    private(set) var words = ""
    private(set) var answer = ""                         // written instead of spoken
    private(set) var lines: [Line] = []                  // what Reflex did, the newest first
    private(set) var target: String?                     // the computer that Reflex uses, when it is another one
    private(set) var micOff = false
    private(set) var known: Set<String> = []             // what stood in the chat before this turn
    var voiceOff = UserDefaults.standard.bool(forKey: "voiceOff") {
        didSet { UserDefaults.standard.set(voiceOff, forKey: "voiceOff"); if voiceOff { speaker.quiet() } }
    }
    @ObservationIgnored private weak var store: Store?
    @ObservationIgnored private var thread: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var heardAt = Date.now
    @ObservationIgnored private var skipped = false
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var sendNow = false
    @ObservationIgnored private var asked = false
    @ObservationIgnored private var spoken = ""          // what the microphone may hear of the voice
    @ObservationIgnored private var act: Act?
    @ObservationIgnored private var session: String?     // of the sentence that Reflex hears now
    @ObservationIgnored private lazy var speaker = Narrator()
    #if os(iOS)
    @ObservationIgnored private var since = Date.now
    #endif

    var shown: Bool { step != .off }
    private(set) var acts = false
    var sendable: Bool { step == .listening && !words.isEmpty }
    /// How loud it is now, 0 to 1: you while it listens, its voice while it speaks.
    var loud: Double {
        switch step {
        case .listening where !micOff: max(0, ((sharedVoice.levels.suffix(2).max() ?? 0) - 0.3) / 0.6)
        case .speaking: speaker.level()
        default: 0
        }
    }

    func speaks(for chat: String) -> Bool { shown && !acts && !voiceOff && chat == thread }

    override init() {
        super.init()
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { self?.disturbed(began) }
        }
        #endif
    }

    /// With `act` it is Reflex: the words go there while you still speak.
    func start(_ store: Store, on target: String? = nil, act: Act? = nil) {
        guard step == .off else { return }
        guard act != nil || store.threadID != nil && !store.showImages else { store.notice = "Open a chat first."; return }
        sharedVoice.stop()
        self.store = store
        thread = store.threadID
        (self.act, self.target, acts) = (act, target, act != nil)
        (words, answer, spoken, lines, known) = ("", "", "", [], [])
        (micOff, asked, session) = (false, false, nil)
        store.panel = nil; store.drawerOpen = false
        speaker.fetch = { [weak store] in await store?.voice($0) }
        withAnimation(.snappy) { step = .listening }
        Cue.listen.play()
        if act == nil, !voiceOff { Task { [weak store] in _ = await store?.voice("") } }  // gets the voice on the PC ready while you talk
        loop = Task {
            guard await open(store) else { if !Task.isCancelled { stop() }; return }
            await run(store)
        }
    }

    func stop() {
        guard step != .off else { return }
        loop?.cancel()
        loop = nil
        endSentence()
        sharedVoice.follow = nil
        sharedVoice.discard()
        speaker.close()
        Cue.heard.play()
        withAnimation(.snappy) { step = .off }
        words = ""
        (act, acts) = (nil, false)
        #if os(iOS)
        if micOff { try? AVAudioApplication.shared.setInputMuted(false) }
        sharedVoice.hosted = false
        OpenMic.shared.close()
        store?.background.voice = nil
        store?.background.keepAwake()
        #endif
        micOff = false
    }

    /// A tap on the orb: send now, or enough said, it is your turn.
    func interrupt() {
        if step == .listening { sendNow = !words.isEmpty; return }
        skipped = true
        speaker.quiet()
    }

    func mute(_ off: Bool) {
        guard shown, micOff != off else { return }
        micOff = off
        if step == .listening { words = "" }
        endSentence()
        #if os(iOS)
        try? AVAudioApplication.shared.setInputMuted(off)  // for the whole app: not even the sound arrives
        #endif
        sharedVoice.discard()
        tell()
    }

    /// Reflex heard something that needs the AI, or did something.
    func pass(_ words: String, did: [String], careful: Bool) {
        guard let store else { return }
        if !ask(store, words, ["did": did, "careful": careful]) { note("No chat is open for: " + words, false) }
    }
    /// "Stop" and a hand on the mouse only end what Reflex was doing; it goes on listening. False when all of it is to end.
    func paused(_ why: String) -> Bool {
        guard acts, why == "Stopped that" || why.hasSuffix("moved the mouse") else { return false }
        note(why, false)
        if why != "Stopped that", step == .listening {  // that sentence is over; "stop, open Notes" goes on
            (session, words) = (nil, "")
            sharedVoice.discard()
        }
        return true
    }
    func note(_ text: String, _ good: Bool) {
        withAnimation(.snappy) { lines.insert(Line(text: text, good: good), at: 0); lines = Array(lines.prefix(3)) }
    }

    /// The microphone opens once and stays open, because iOS would not let it open again while the app is not on the screen.
    private func open(_ store: Store) async -> Bool {
        #if os(iOS)
        guard await AVAudioApplication.requestRecordPermission() else { store.notice = "Allow the microphone in \(ThisDevice.name) Settings, Onyx."; return false }
        guard !Task.isCancelled else { return false }
        do { try OpenMic.shared.open() } catch { store.notice = "Microphone: " + error.localizedDescription; return false }
        sharedVoice.hosted = true
        since = .now
        tell()
        #endif
        return true
    }

    private func run(_ store: Store) async {
        let typed = store.draft
        store.draft = ""
        defer { if store.threadID == thread { store.draft = typed } }
        sharedVoice.follow = { [weak self] words, _ in self?.heard(words) }
        while !Task.isCancelled {
            switch await listen(store) {
            case .broken: if !Task.isCancelled { stop() }; return
            case .asked: break
            case .said(let said):
                if act != nil, Self.saysEnd(said) { stop(); return }
                if Self.onlyStop(said) {
                    endSentence()
                    if store.working { store.stop() }
                    words = ""
                    continue
                }
                if let act {  // done at once; the next command can follow
                    act(session ?? UUID().uuidString, said, true)
                    session = nil
                    continue
                }
                guard store.threadID == thread, ask(store, said, nil) else { store.notice = "Not connected to your PC yet."; stop(); return }
            }
            asked = false
            await answer(store)
        }
    }

    /// To the AI. While it still works on the last message it takes this one in as well.
    private func ask(_ store: Store, _ words: String, _ reflex: JSON?) -> Bool {
        let before = Set(store.items.map(\.id))
        guard store.say(words, reflex: reflex) else { return false }
        (known, answer, spoken, self.words, asked) = (before, "", "", words, true)
        withAnimation(.snappy) { step = .thinking }
        tell()
        return true
    }

    /// Reflex gets no more of a sentence that was given up.
    private func endSentence() {
        if let session { act?(session, "", true) }
        session = nil
    }

    private func heard(_ all: String) {
        let mine = Self.own(all, spoken)
        guard !Self.noise(mine), !micOff else { return }
        if step == .listening {
            guard mine != words else { return }
            (words, heardAt) = (mine, .now)
            if let act { let id = session ?? UUID().uuidString; session = id; act(id, mine, false) }
            tell()
        } else {  // you talk while it thinks or speaks
            (interrupted, words, heardAt) = (true, mine, .now)
            speaker.quiet()
        }
    }

    /// The words up to a real pause: a breath in the middle of a sentence is no end.
    private func listen(_ store: Store) async -> Turn {
        sendNow = false
        withAnimation(.snappy) { step = .listening }
        tell()
        while !Task.isCancelled {
            if asked { return .asked }
            if micOff { try? await Task.sleep(for: .milliseconds(150)); continue }
            if sharedVoice.state == .off {
                store.draft = ""; spoken = ""
                await sharedVoice.start(store)
                if micOff { sharedVoice.discard(); continue }
                guard sharedVoice.state == .listening else { return .broken }  // it has said why
            }
            while !Task.isCancelled, !micOff, !asked, sharedVoice.state == .listening {
                try? await Task.sleep(for: .milliseconds(120))
                if !words.isEmpty, sendNow || heardAt.timeIntervalSinceNow < -Self.patience(words) { break }
                tell()
            }
            guard !Task.isCancelled else { return .broken }
            if micOff || asked { continue }
            sendNow = false
            await sharedVoice.finish()
            guard !Task.isCancelled else { return .broken }
            let said = Self.own(store.draft.trimmingCharacters(in: .whitespacesAndNewlines), spoken)
            store.draft = ""
            if !Self.noise(said) { words = said; return .said(said) }
            words = ""
        }
        return .broken
    }

    /// Speaks sentence by sentence while the answer is still being written, and listens meanwhile.
    private func answer(_ store: Store) async {
        (skipped, interrupted) = (false, false)
        speaker.begin()
        var told: [String: Int] = [:], began = false, tries = 0
        let since = Date.now
        while !Task.isCancelled {
            if !micOff, sharedVoice.state == .off, tries < 3 {
                tries += 1
                store.draft = ""
                await sharedVoice.start(store)
                if sharedVoice.state == .listening { tries = 0 }
            }
            // it is over when the chat has stopped working, once it had begun
            if store.working { began = true }
            let over = !store.working && (began || since.timeIntervalSinceNow < -8), silent = acts || voiceOff
            for item in store.items where !known.contains(item.id) {
                guard case let .agent(text) = item.kind, !skipped, !interrupted else { continue }
                let plain = Self.plain(text), ready = Self.sentences(plain, all: over || item.id != store.items.last?.id)
                if silent { if answer != plain { answer = plain } } else {
                    for sentence in ready.dropFirst(told[item.id] ?? 0) where sentence.contains(where: { $0.isLetter || $0.isNumber }) { speaker.say(sentence) }
                }
                told[item.id] = max(told[item.id] ?? 0, ready.count)
            }
            if interrupted { break }
            let next: Step = speaker.heard ? .speaking : speaker.busy && step == .speaking ? .speaking : .thinking
            if step != next { withAnimation(.snappy) { step = next } }
            if let now = speaker.words, words != now { words = now; spoken = String((spoken + " " + now).suffix(900)) }
            tell()
            if skipped || over && !speaker.busy { break }
            try? await Task.sleep(for: .milliseconds(120))
        }
        guard !interrupted, !Task.isCancelled else { return }  // what you began to say goes on
        sharedVoice.discard()
        store.draft = ""
        words = ""
    }

    /// Commands and tools of this turn, the newest last.
    func doing(_ store: Store) -> [(id: String, icon: String, title: String, running: Bool)] {
        store.items.filter { !known.contains($0.id) }.compactMap { item in
            guard case let .tool(icon, title, _) = item.kind else { return nil }
            return (item.id, icon, title.split(whereSeparator: \.isNewline).first.map(String.init) ?? "", item.running)
        }.suffix(3)
    }

    // MARK: who is talking, and whether that was all

    nonisolated private static func bare(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
    nonisolated private static func said(_ words: String) -> [String] { words.split(whereSeparator: \.isWhitespace).map(bare) }

    /// What you said, without what the microphone heard of the voice itself. Empty when that was all.
    nonisolated static func own(_ heard: String, _ spoken: String) -> String {
        guard !spoken.isEmpty else { return heard }
        let words = heard.split(whereSeparator: \.isWhitespace), voice = Set(said(spoken)), glued = said(spoken).joined()
        let mine = words.map { word in let w = bare(word); return !voice.contains(w) && !(w.count > 3 && glued.contains(w)) }  // "light house" is "lighthouse" too
        let halt: Set = ["stop", "wait", "no", "hold", "pause", "actually", "onyx", "hey"]
        // one strange word can be a mistake of the recognizer; two of three are somebody talking
        let from = words.indices.first { n in mine[n] && (halt.contains(bare(words[n])) || mine[(n + 1)...].prefix(2).contains(true)) }
        return from.map { words[$0...].joined(separator: " ") } ?? ""
    }

    /// "Stop" and the like, and nothing else.
    nonisolated static func onlyStop(_ words: String) -> Bool {
        let rest = said(words).filter { !["please", "ok", "okay", "onyx", "it", "now"].contains($0) }.joined(separator: " ")
        return ["stop", "stop stop", "wait", "hold on", "cancel", "never mind", "nevermind", "be quiet", "shut up", "pause", "wait stop", "stop talking"].contains(rest)
    }

    /// Ends Reflex.
    nonisolated static func saysEnd(_ words: String) -> Bool {
        ["stop listening", "stop reflex", "end reflex", "exit reflex", "quit reflex", "close reflex", "turn off reflex"].contains(said(words).joined(separator: " "))
    }

    /// What the recognizer makes out of silence and noise.
    nonisolated static func noise(_ words: String) -> Bool {
        ["", "you", "thank you", "thanks for watching", "thank you for watching", "bye", "uh", "um", "hmm", "so"].contains(said(words).joined(separator: " "))
    }

    /// How long a pause has to be until a sentence counts as over: longer when it plainly goes on.
    nonisolated static func patience(_ words: String) -> Double {
        let goesOn: Set = ["and", "or", "but", "so", "because", "um", "uh", "like", "then", "the", "a", "an", "to", "of", "for", "with", "in", "on", "my", "that", "if", "is", "can", "you", "i", "want"]
        return words.last.map { ",-…".contains($0) } == true || said(words).last.map(goesOn.contains) == true ? 3.8 : 2.4
    }

    #if DEBUG
    /// Without a PC: the whole way round with a made-up answer. Prints what happens, also while the app is not on the screen.
    func demo(_ store: Store) async {
        self.store = store
        thread = store.threadID
        step = .listening
        guard await open(store) else { print("TALK no microphone:", store.notice); return }
        for turn in 1...6 {
            sharedVoice.follow = { [weak self] words, _ in self?.heard(words) }
            let said = await listen(store)
            print("TALK \(turn) heard:", said, store.notice)
            withAnimation(.snappy) { step = .thinking }; tell()
            try? await Task.sleep(for: .seconds(5))
            speaker.begin()
            speaker.say("Lighthouses guided ships long before there were maps you could trust."); speaker.say("Each one blinks in its own rhythm, so a sailor knows exactly which light it is.")
            var top = 0.0, count = 0, words: Set<String> = []
            while speaker.busy, count < 400 {
                if speaker.heard, step != .speaking { withAnimation(.snappy) { step = .speaking } }
                if let now = speaker.words { self.words = now; words.insert(now) }
                top = max(top, loud); count += 1; tell()
                try? await Task.sleep(for: .milliseconds(100))
            }
            #if os(iOS)
            print("TALK \(turn) spoken: \(words.count) sentences in \(count / 10) s, loudest \(top), away: \(UIApplication.shared.applicationState != .active)")
            #else
            print("TALK \(turn) spoken: \(words.count) sentences in \(count / 10) s, loudest \(top)")
            #endif
        }
        stop(); print("TALK end")
    }
    #endif

    #if os(iOS)
    // MARK: outside the app

    /// A phone call or another app took the sound. Afterwards it goes on, if iOS lets it.
    private func disturbed(_ began: Bool) {
        guard shown, OpenMic.shared.on else { return }
        if began { speaker.quiet(); return }
        do { try OpenMic.shared.open() } catch {
            store?.notice = "Voice mode ended because something else took the microphone."
            stop()
        }
    }

    /// The newest words, two lines of them, beginning with a whole one.
    nonisolated static func tail(_ words: String) -> String {
        guard words.count > 85 else { return words }
        return "…" + words.suffix(85).drop { !$0.isWhitespace }.drop { $0.isWhitespace }
    }

    /// What the Live Activity shows now.
    private func tell() {
        guard shown, let store else { return }
        let now = step == .thinking ? doing(store).last { $0.running }?.title ?? (store.thinking.isEmpty ? words : store.thinking) : micOff && step == .listening ? "Microphone off" : words
        let seen = Pref.on(Pref.details) || micOff ? now : ""
        let step: ReplyActivity.Spoken.Step = step == .speaking ? .speaking : step == .thinking ? .thinking : .listening
        // the beat keeps the card fresh. Without it, a card whose app is gone says so by itself
        store.background.voice = .init(status: "", symbol: "waveform", ask: store.asks.first { !$0.isQuestion }?.id, chat: thread, title: acts ? "Reflex" : store.title.isEmpty ? "New chat" : store.title, since: since,
                                       beat: Int(Date.now.timeIntervalSince1970 / 30), voice: .init(step: step, words: step == .speaking ? String(seen.prefix(140)) : Self.tail(seen)))
    }
    #else
    private func tell() {}
    #endif

    /// Whole sentences only; the rest comes when it is finished. The list only ever grows at its end.
    nonisolated static func sentences(_ text: String, all: Bool) -> [String] {
        var out: [String] = [], now = ""
        let letters = Array(text)
        for (n, letter) in letters.enumerated() {
            now.append(letter)
            let next = n + 1 < letters.count ? letters[n + 1] : nil
            if letter == "\n" || ".!?…".contains(letter) && (next == " " || next == "\n") {
                let sentence = now.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty { out.append(sentence) }
                now = ""
            }
        }
        let rest = now.trimmingCharacters(in: .whitespacesAndNewlines)
        if all, !rest.isEmpty { out.append(rest) }
        return out
    }

    nonisolated static func plain(_ text: String) -> String {
        var code = false, out: [String] = []
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { if !code { out.append("The code is in the chat.") }; code.toggle(); continue }
            if code || line.trimmingCharacters(in: .whitespaces).hasPrefix("|") { continue }
            out.append(String(line))
        }
        return out.joined(separator: "\n").replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.1) }.replacing(/https?:\/\/\S+/, with: "").replacing(/[*_`#>~]/, with: "")
    }
}

struct TalkView: View {
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme
    private let talk = sharedTalk

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let target = talk.target {
                    Button(target) { talk.stop(); store.panel = .reflex }.buttonStyle(.plain)
                } else { Text(talk.acts ? "Reflex" : store.title.isEmpty ? "New chat" : store.title) }
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 18).padding(.horizontal, 40)
            Spacer(minLength: 8)
            Button { talk.interrupt() } label: {
                Orb(size: 300, color: theme.accent, shape: shape) { talk.loud }.contentShape(.circle)
            }
            .buttonStyle(.plain).accessibilityLabel(talk.step == .listening ? "Send now" : "Stop and listen")
            Text(state).font(.title3.weight(.semibold)).contentTransition(.opacity).id(state).transition(.blurReplace)
            VStack(spacing: 10) {
                Text(talk.words).foregroundStyle(talk.step == .listening ? .primary : .secondary).lineLimit(talk.step == .thinking ? 2 : 4).truncationMode(talk.step == .speaking ? .tail : .head)
                    .contentTransition(.identity).transaction { $0.animation = nil }  // a fade would show two lines over each other
                if talk.step == .thinking { working }
                if !talk.answer.isEmpty, talk.step == .thinking || talk.words.isEmpty { Text(talk.answer).lineLimit(6).truncationMode(.head) }
                if talk.acts, talk.step == .listening { did }
            }
            .font(.body).multilineTextAlignment(.center)
            .frame(maxWidth: 520, minHeight: 150, alignment: .top).padding(.horizontal, 32).padding(.top, 10)
            if let ask = store.asks.first { AskCard(ask: ask, change: store.items.last { $0.id == ask.itemID }, more: store.asks.count - 1).frame(maxWidth: 520).padding(.horizontal, 14) }
            else if talk.acts { ReflexQuestion().frame(maxWidth: 420).padding(.horizontal, 24) }
            Spacer(minLength: 8)
            HStack(spacing: 18) {
                round(talk.micOff ? "mic.slash.fill" : "mic.fill", on: talk.micOff, talk.micOff ? "Switch the microphone on" : "Mute the microphone") { talk.mute(!talk.micOff) }
                if !talk.acts {
                    round(talk.voiceOff ? "speaker.slash.fill" : "speaker.wave.2.fill", on: talk.voiceOff, talk.voiceOff ? "Read the answers out" : "Mute its voice") { talk.voiceOff.toggle() }
                    if let person = store.voicePerson {
                        Button { store.setVoice(person == "male" ? "female" : "male") } label: {
                            Text(person == "male" ? "Male" : "Female").font(.footnote.weight(.semibold)).contentTransition(.opacity).frame(width: 78, height: 54).background(Color.raised, in: .capsule)
                        }
                        .buttonStyle(PressStyle()).accessibilityLabel("Its voice: \(person). Changes to the other one")
                    }
                }
                round("xmark", on: false, "End talking") { talk.stop() }
            }
            Text(hint).font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center).padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.ignoresSafeArea())
        .animation(.easeOut(duration: 0.3), value: talk.step)
        .sensoryFeedback(.selection, trigger: talk.micOff)
        .onChange(of: store.threadID) { if !talk.acts { talk.stop() } }
    }

    private func round(_ symbol: String, on: Bool, _ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(on ? .black : .white).contentTransition(.symbolEffect(.replace))
                .frame(width: 54, height: 54).background(on ? Color.white : Color.raised, in: .circle)
        }
        .buttonStyle(PressStyle()).help(name).accessibilityLabel(name)
    }

    /// What it thinks and what it is doing.
    @ViewBuilder private var working: some View {
        if !store.thinking.isEmpty { Text(store.thinking).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head).contentTransition(.opacity) }
        ForEach(talk.doing(store), id: \.id) { one in
            HStack(spacing: 8) {
                if one.running { OnyxSpinner(size: 14) } else { Image(systemName: one.icon.isEmpty ? "checkmark" : one.icon).font(.caption).foregroundStyle(.tertiary) }
                Text(one.title).font(.footnote.monospaced()).lineLimit(1).truncationMode(.tail).foregroundStyle(one.running ? .primary : .tertiary)
            }
            .transition(.opacity)
        }
    }

    private var did: some View {
        ForEach(talk.lines) { line in
            Label(line.text, systemImage: line.good ? "checkmark" : "exclamationmark.triangle").font(.subheadline).lineLimit(1).foregroundStyle(line.good ? Color.secondary : Color.warn).transition(.opacity)
        }
    }

    private var shape: OrbShape { talk.step == .thinking ? .think : talk.step == .speaking ? .speak : .listen }

    private var hint: String {
        #if os(iOS)
        let tap = "Tap"
        #else
        let tap = "Click"
        #endif
        if talk.micOff { return "Nothing is heard until you switch the microphone on again" }
        return switch talk.step {
        case .speaking: "Just talk to interrupt, or \(tap.lowercased()) the orb"
        case .thinking: "Keep talking to add or change something, or say stop"
        default: talk.sendable ? "Take your time. \(tap) the orb to send now" : talk.acts ? "Say one thing after the other. It goes on until you end it" : "Speak, then pause to send"
        }
    }

    private var state: String {
        if !store.asks.isEmpty { return "Needs your answer" }
        return switch talk.step {
        case .off, .listening: talk.micOff ? "Microphone off" : talk.acts ? "Reflex is listening" : "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        }
    }
}
