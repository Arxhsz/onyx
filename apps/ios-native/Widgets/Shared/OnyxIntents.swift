// What widgets, Control Center, the Action button, Siri and Shortcuts can do.
import AppIntents
import WidgetKit

/// Where the app should go. The app fills in `open` when it starts; it is empty inside the widget.
@MainActor enum OnyxRoute {
    static var open: ((URL) -> Void)?
    static let new = URL(string: "onyx://new")!, speak = URL(string: "onyx://speak")!, images = URL(string: "onyx://images")!
    static let app = URL(string: "onyx://home")!
    nonisolated static func chat(_ id: String) -> URL { URL(string: id.hasPrefix("image:") ? "onyx://images" : "onyx://chat/" + id) ?? URL(string: "onyx://home")! }
}

struct NewChatIntent: AppIntent {
    static let title: LocalizedStringResource = "New chat"
    static let description = IntentDescription("Opens Onyx with an empty chat.")
    static let supportedModes: IntentModes = .foreground
    @MainActor func perform() async throws -> some IntentResult {
        OnyxRoute.open?(OnyxRoute.new)
        return .result()
    }
}

struct DrawIntent: AppIntent {
    static let title: LocalizedStringResource = "Make a picture"
    static let description = IntentDescription("Opens Images in Onyx.")
    static let supportedModes: IntentModes = .foreground
    @MainActor func perform() async throws -> some IntentResult {
        OnyxRoute.open?(OnyxRoute.images)
        return .result()
    }
}

struct StopAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Onyx"
    static let description = IntentDescription("Stops every reply and picture that is running on your PC.")
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let line = try OnyxLine()
        let count = try await line.stop()
        await line.settle()
        WidgetCenter.shared.reloadAllTimelines()
        return .result(dialog: count == 0 ? "Nothing was running." : count == 1 ? "Stopped." : "Stopped \(count) at once.")
    }
}

/// The small stop button beside one running chat.
struct StopOneIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop this chat"
    static let isDiscoverable = false
    @Parameter(title: "Chat") var chat: String
    init() {}
    init(chat: String) { self.chat = chat }
    func perform() async throws -> some IntentResult {
        let line = try OnyxLine()
        _ = try await line.stop(chat)
        await line.settle()
        WidgetCenter.shared.reloadAllTimelines()  // the other widgets show this chat too
        return .result()
    }
}

struct AskOnyxIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Onyx"
    static let description = IntentDescription("Asks the model on your PC in a new chat. Short answers come back at once; longer work goes on in the app.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication  // it can read things on your PC
    @Parameter(title: "Question", inputOptions: String.IntentInputOptions(multiline: true), requestValueDialog: "What do you want to ask?") var question: String
    static var parameterSummary: some ParameterSummary { Summary("Ask Onyx \(\.$question)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reply = try await OnyxLine(patience: 24).ask(question, seconds: 22)  // iOS allows about 30
        WidgetCenter.shared.reloadAllTimelines()
        switch reply {
        case .words(let text) where !text.isEmpty:
            let plain = text.replacing(/[#*`>_]/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return .result(value: text, dialog: "\(plain.count > 600 ? plain.prefix(600) + "… The rest is in Onyx." : plain)")
        case .words: return .result(value: "", dialog: "Done. Open Onyx to see it.")
        case .working: return .result(value: "", dialog: "Onyx is still working on it. The answer will be in the app.")
        case .approval: return .result(value: "", dialog: "Onyx needs your approval to go on. Open the app to see what for.")
        case .failed(let problem): return .result(value: "", dialog: "That did not work: \(problem)")
        }
    }
}
