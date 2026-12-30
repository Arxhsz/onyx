// What the Live Activity shows, and the buttons on it. There is only one card for the whole app: chats, pictures, voice mode and voice typing
// take turns on it (see OneCard). The buttons run inside the app, not in the widget.
import ActivityKit
import AppIntents

struct ReplyActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        var symbol: String
        var ask: String?      // set while something waits for Approve or Deny
        var percent: Int?     // pictures only
        var chat: String?     // chat id, or "image:" and the picture id; nothing while the card waits for a chat
        var title: String?
        var since: Date?
        var word: String?     // set while nothing more exact is known: then the made-up words run
        var beat: Int?        // goes up now and then, so that the card does not count as out of date
        var pages: [String]?  // what the AI is thinking: up to three pages of three lines. The first line of a page is the last one of the page before
        var typed: Date?      // when the first page began to be written; each has two seconds
        var voice: Spoken?    // set while the microphone is in use; it comes before everything else
        var more: Int?        // so much other work is going on
        var waits: Bool?      // some of that waits for Approve or Deny
        var agents: Int?      // so many sub-agents work for this chat
        var hour: Int?        // so many hours are full when this card goes out of date; nothing if it does so for want of news
    }
    struct Spoken: Codable, Hashable {
        enum Step: String, Codable { case listening, thinking, speaking, done }
        var step: Step
        var words: String     // yours while it listens, its own while it speaks
        var typing = false    // into the message box, not a conversation
    }
    let theme: String
}

enum LiveAction { case stop(String), answer(chat: String, key: String, ok: Bool) }
enum TalkAction: String { case end, skip, cancel, keep }

@MainActor enum LiveControl {
    static var handle: ((LiveAction) async -> Void)?
    static var talk: ((TalkAction) async -> Void)?
    /// Begins something from Control Center, the Lock Screen, the Action button or Siri, without opening the app. Returns what went wrong.
    static var begin: ((Outside) async -> String?)?
}
enum Outside { case talk, type, card }
struct OutsideTrouble: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

// iOS lets an app start listening, or put up a Live Activity, while it is not on the screen only when you press one of its own buttons for it.
// These two protocols say that the buttons below do that; they run inside the app, in the background.

struct TalkIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to Onyx"
    static let description = IntentDescription("Starts a spoken conversation without opening Onyx. Press again to end it.")
    static let supportedModes: IntentModes = .background
    func perform() async throws -> some IntentResult {
        if let trouble = await LiveControl.begin?(.talk) { throw OutsideTrouble(text: trouble) }
        return .result()
    }
}

struct DictateIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictate to Onyx"
    static let description = IntentDescription("Writes down what you say into the message box, without opening Onyx. Press again to finish.")
    static let supportedModes: IntentModes = .background
    func perform() async throws -> some IntentResult {
        if let trouble = await LiveControl.begin?(.type) { throw OutsideTrouble(text: trouble) }
        return .result()
    }
}

struct ShowCardIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Show Onyx on the Lock Screen"
    static let description = IntentDescription("Puts up the Live Activity without opening Onyx, so that it can follow your chats.")
    static let supportedModes: IntentModes = .background
    func perform() async throws -> some IntentResult {
        if let trouble = await LiveControl.begin?(.card) { throw OutsideTrouble(text: trouble) }
        return .result()
    }
}

/// The buttons of voice mode (end, skip) and of voice typing (cancel, keep).
struct TalkButton: LiveActivityIntent {
    static let title: LocalizedStringResource = "Voice"
    static let isDiscoverable = false
    @Parameter(title: "Action") var action: String
    init() {}
    init(_ action: TalkAction) { self.action = action.rawValue }
    func perform() async throws -> some IntentResult {
        if let action = TalkAction(rawValue: action) { await LiveControl.talk?(action) }
        return .result()
    }
}

struct StopReply: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop"
    static let isDiscoverable = false
    @Parameter(title: "Chat") var chat: String
    init() {}
    init(chat: String) { self.chat = chat }
    func perform() async throws -> some IntentResult {
        await LiveControl.handle?(.stop(chat))
        return .result()
    }
}

struct AnswerAsk: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication  // the phone must be unlocked to approve
    @Parameter(title: "Chat") var chat: String
    @Parameter(title: "Request") var key: String
    @Parameter(title: "Allow") var ok: Bool
    init() {}
    init(chat: String, key: String, ok: Bool) { self.chat = chat; self.key = key; self.ok = ok }
    func perform() async throws -> some IntentResult {
        await LiveControl.handle?(.answer(chat: chat, key: key, ok: ok))
        return .result()
    }
}
