// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Greetings, ideas and working words. None are written in the app: Apple's model on this device makes them up, or else the PC does.
// Your chats and files are never used for it.
import Foundation
import FoundationModels
import Observation

@MainActor @Observable
final class Spark {
    struct Pool: Codable { var fresh: [String] = [], used: [String] = [] }
    struct Stock: Codable { var greetings = Pool(), ideas = Pool(), words = Pool() }

    private(set) var words: [String] = []
    /// Goes up when something new has arrived, for a screen that is still empty.
    private(set) var arrivals = 0
    @ObservationIgnored var askPC: ((String) -> Void)?
    @ObservationIgnored private var stock: [String: Stock]
    @ObservationIgnored private var making: Set<String> = []

    init() {
        stock = UserDefaults.standard.data(forKey: "spark").flatMap { try? JSONDecoder().decode([String: Stock].self, from: $0) } ?? [:]
        words = Array((stock["chat"]?.words).map { $0.fresh + $0.used } ?? []).shuffled()
    }

    func greeting(_ mode: String) -> String { take(1, \.greetings, mode).first ?? "" }
    func ideas(_ mode: String) -> [String] { take(3, \.ideas, mode) }

    /// Makes the next ones ahead of time, so that the screen never waits.
    func refill(_ mode: String) {
        let have = stock[mode] ?? Stock()
        guard have.greetings.fresh.count < 3 || have.ideas.fresh.count < 9 || words.count < 12, making.insert(mode).inserted else { return }
        Task {
            defer { making.remove(mode) }
            guard SystemLanguageModel.default.isAvailable, let made = try? await Self.make(mode, avoid: Array(have.ideas.used.suffix(12))) else { askPC?(mode); return }
            add(mode, greetings: made.greetings, ideas: made.ideas, words: made.words)
        }
    }

    func add(_ mode: String, greetings: [String], ideas: [String], words more: [String]) {
        func fill(_ pool: inout Pool, _ new: [String], most: Int, allow: (String) -> Bool = { _ in true }) {
            for text in new.map({ $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"."))) })
            where !text.isEmpty && text.split(separator: " ").count <= most && text.count < 80 && allow(text) && !pool.fresh.contains(text) && !pool.used.contains(text) { pool.fresh.append(text) }
        }
        var have = stock[mode] ?? Stock()
        fill(&have.greetings, greetings, most: 9)
        fill(&have.ideas, ideas, most: 14, allow: Self.harmless)
        fill(&have.words, more, most: 1) { $0.lowercased().hasSuffix("ing") }
        have.words.fresh = Array(have.words.fresh.suffix(60))
        stock[mode] = have
        save()
        words = Array(Set(stock.values.flatMap { $0.words.fresh })).shuffled()
        arrivals += 1
    }

    /// One tap runs an idea, so anything that could change something is left out, whoever wrote it.
    nonisolated static func harmless(_ idea: String) -> Bool {
        idea.range(of: #"\b(delet|remov|eras|wip|send|email|e-mail|messag|post|publish|upload|buy|order|pay|purchas|book|subscrib|install|uninstall|updat|upgrad|chang|disabl|enabl|turn|set|reset|restart|reboot|shut|kill|stop|clean|clear|free up|format|mov|renam|overwrit|encrypt|overclock|optimi[sz]|fix|password|register|sign)"#,
                   options: [.regularExpression, .caseInsensitive]) == nil
    }

    private func take(_ count: Int, _ kind: WritableKeyPath<Stock, Pool>, _ mode: String) -> [String] {
        var have = stock[mode] ?? Stock()
        var pool = have[keyPath: kind], out: [String] = []
        for _ in 0..<count {
            if !pool.fresh.isEmpty { out.append(pool.fresh.remove(at: .random(in: pool.fresh.indices))) }
            else if !pool.used.isEmpty, !out.contains(pool.used[0]) { out.append(pool.used.removeFirst()) }  // the one shown longest ago
        }
        pool.used = Array((pool.used + out).suffix(40))
        have[keyPath: kind] = pool
        stock[mode] = have
        save()
        return out
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(stock), forKey: "spark") }

    // MARK: Apple's model on this device

    @Generable
    struct Made {
        @Guide(description: "Short friendly greetings for the top of an empty screen, at most 7 words each, all very different from each other", .count(5))
        var greetings: [String]
        @Guide(description: "Things to ask the assistant, at most 9 words each, each on a completely different topic, written as the user would type them", .count(9))
        var ideas: [String]
        @Guide(description: "Playful, unusual single verbs ending in -ing for what a busy mind is doing", .count(12))
        var words: [String]
    }

    private static func make(_ mode: String, avoid: [String]) async throws -> Made {
        let what = switch mode {
        case "images": "The app draws pictures from a description. Each idea describes one striking picture: a subject, a place or mood, and a style."
        case "coding": "The app is a coding assistant that writes small programs, web pages and scripts, explains code and works with files on the user's Mac. Each idea is a small new thing to build or something to explain."
        default: "The app is a chat assistant that works on the user's own Mac. It explains things, writes, plans, searches the web, and can look at the Mac's health, storage and running programs. Each idea is a question or a small task from everyday life, knowledge, writing, the web or the Mac."
        }
        let session = LanguageModelSession(instructions: what + " Ideas only look, explain or create something new. They never delete, send, buy, install or change anything. No quotation marks. In about one of three greetings write {name} where the user's name goes.")
        let time = Date.now.formatted(.dateTime.weekday(.wide).hour())
        let prompt = "It is \(time). Make a fresh, surprising set." + (avoid.isEmpty ? "" : " Do not repeat these: " + avoid.joined(separator: "; "))
        return try await session.respond(to: prompt, generating: Made.self, options: GenerationOptions(sampling: .random(probabilityThreshold: 0.95), temperature: 1.3)).content
    }
}