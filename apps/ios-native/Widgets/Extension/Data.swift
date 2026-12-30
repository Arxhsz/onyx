// Where the widgets get their numbers, and the made-up ones for the gallery.
import AppIntents
import SwiftUI
import WidgetKit

enum Shows: String, AppEnum {
    case automatic, start, context, chats
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Content"
    static let caseDisplayRepresentations: [Shows: DisplayRepresentation] = [
        .automatic: DisplayRepresentation(title: "Automatic", subtitle: "Work in progress first, else a new chat"),
        .start: DisplayRepresentation(title: "Start something", subtitle: "New chat, talk and images"),
        .context: DisplayRepresentation(title: "Context", subtitle: "How full the chat is"),
        .chats: DisplayRepresentation(title: "Chats", subtitle: "Running and recent chats"),
    ]
}

struct HomeChoice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Onyx"
    static let description = IntentDescription("Choose what this widget shows.")
    @Parameter(title: "Show", default: .automatic) var shows: Shows
}

struct Entry: TimelineEntry {
    enum State { case ok, unreachable, signedOut, needsUpdate }
    var date: Date
    var shows = Shows.automatic
    var state = State.ok
    var summary = PCSummary()
    var at: Date?                 // when the PC last answered
    var theme = Theme.mono
    var details = true

    var running: [PCSummary.Running] { summary.running ?? [] }
    var waiting: [PCSummary.Waiting] { summary.waiting ?? [] }
    var recent: [PCSummary.Recent] { (summary.recent ?? []).filter { r in !running.contains { $0.threadId == r.threadId } && !waiting.contains { $0.threadId == r.threadId } } }
    var active: Bool { !running.isEmpty || !waiting.isEmpty }

    /// Shown when the numbers may no longer be true.
    var warning: String? {
        switch state {
        case .signedOut: return "Open Onyx to sign in"
        case .needsUpdate: return "Update the server on your PC"
        case .unreachable: return at.map { "PC not reachable, from " + Self.time($0) } ?? "PC not reachable"
        case .ok: return at.map { date.timeIntervalSince($0) > 1500 ? "From " + Self.time($0) : nil } ?? nil
        }
    }
    var trustworthy: Bool { warning == nil }

    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.month().day())
    }

    static let sample: Entry = {
        let now = Date.now
        let ago = { (minutes: Double) in now.timeIntervalSince1970 - minutes * 60 }
        var e = Entry(date: now)
        e.at = now
        e.summary = PCSummary(
            model: "Coding", online: true,
            running: [.init(threadId: "a", title: "Weather site", doing: "Running npm test", startedAt: ago(4)),
                      .init(threadId: "image:b", title: "Fox poster", doing: "Drawing", startedAt: ago(1), percent: 62, minutesLeft: 1)],
            waiting: [.init(threadId: "c", title: "Clean up photos", headline: "Wants to run a command")],
            recent: [.init(threadId: "d", title: "Trip ideas for spring", at: ago(50)), .init(threadId: "e", title: "Fix the login page", at: ago(190)),
                     .init(threadId: "f", title: "Tax questions", at: ago(1500))],
            context: .init(threadId: "a", used: 74_000, window: 196_608, compactsAt: 176_000), idea: "Plan a weekend trip")
        return e
    }()
}

enum Loader {
    /// The newest numbers, or the last known ones with a note that they are old.
    static func entry(_ shows: Shows = .automatic) async -> Entry {
        var entry = Entry(date: .now, shows: shows)
        guard let login = OnyxShare.login else { entry.state = .signedOut; return entry }
        entry.theme = Theme(rawValue: login.theme) ?? .mono
        entry.details = login.details
        var known = OnyxShare.snapshot
        if known.map({ $0.at.timeIntervalSinceNow < -15 }) ?? true {  // the app may just have asked
            do { known = try await OnyxLine().summary() }
            catch OnyxTrouble.signedOut { entry.state = .signedOut; return entry }
            catch OnyxTrouble.old { entry.state = .needsUpdate }
            catch { entry.state = .unreachable }
        }
        entry.summary = known?.summary ?? PCSummary()
        entry.at = known?.at
        return entry
    }

    static func timeline(_ entry: Entry) -> Timeline<Entry> {
        let next = Date.now + (entry.active ? 6 * 60 : 20 * 60)
        guard entry.state == .ok else { return Timeline(entries: [entry], policy: .after(.now + 15 * 60)) }
        var later = entry  // if iOS does not refresh in time, the widget says so by itself
        later.date = (entry.at ?? .now) + 1560
        return Timeline(entries: [entry, later], policy: .after(next))
    }
}

struct HomeProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { .sample }
    func snapshot(for choice: HomeChoice, in context: Context) async -> Entry {
        if context.isPreview { var e = Entry.sample; e.shows = choice.shows; return e }
        return await Loader.entry(choice.shows)
    }
    func timeline(for choice: HomeChoice, in context: Context) async -> Timeline<Entry> { Loader.timeline(await Loader.entry(choice.shows)) }
}

struct LockProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { .sample }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        if context.isPreview { completion(.sample) } else { Task { completion(await Loader.entry()) } }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) { Task { completion(Loader.timeline(await Loader.entry())) } }
}

/// Never changes, so it costs no refreshes.
struct FixedProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) { completion(Timeline(entries: [Entry(date: .now)], policy: .never)) }
}
