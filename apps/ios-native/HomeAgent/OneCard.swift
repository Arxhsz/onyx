// The one Live Activity of the app. Whoever has something to show says what it should be now; this brings it to the screen.
import ActivityKit
import UIKit

@MainActor
final class OneCard {
    typealias State = ReplyActivity.ContentState
    private(set) var here = false                 // there is a card, though perhaps with old news
    private var card: Activity<ReplyActivity>?
    private var wanted: State?
    private var swiped = false                    // you put it away: it comes back with the next work, not before
    private var since = Date.distantPast
    private var tries = 0
    private var sending: Task<Void, Never>?
    private var ring = Date.distantPast, bell: Task<Void, Never>?  // the next full hour of the clock
    var lost: () -> Void = {}                     // swiped away, or ended by iOS

    /// Takes over the card of a run that iOS ended, and tells what it showed.
    func recover() -> State? {
        let left = Activity<ReplyActivity>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        guard let first = left.first else { return nil }
        left.dropFirst().forEach(end)
        hold(first)
        return first.content.state
    }

    /// New work began, so a card that was put away may come back.
    func welcome() { swiped = false }

    /// iOS lets an app put up a card only while it is on the screen (`may`); one that is there can be changed at any time.
    func show(_ state: State?, may: Bool) {
        wanted = state
        guard let state else {
            tries = 0
            if let card { drop(); end(card) }
            return
        }
        if may, let card, since.timeIntervalSinceNow < -6 * 3600 { drop(); end(card) }  // iOS ends a card after eight hours: a new one in good time
        if card == nil {
            guard may, !swiped, Pref.on(Pref.live), ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let about = ReplyActivity(theme: UserDefaults.standard.string(forKey: "theme") ?? "mono")
            guard let new = try? Activity.request(attributes: about, content: content(state)) else {
                guard tries < 4 else { return }  // right after the start iOS may still say no
                tries += 1
                Task { try? await Task.sleep(for: .seconds(2)); if card == nil, wanted != nil, UIApplication.shared.applicationState == .active { show(wanted, may: true) } }
                return
            }
            tries = 0
            hold(new)
        }
        send()
    }

    /// One update at a time and with time to draw it, always ending on the newest. A card that is told something new too often stands still.
    private func send() {
        guard sending == nil else { return }
        sending = Task {
            var sent: State?
            while !Task.isCancelled, let card, let next = wanted, sent != next {
                await card.update(content(next))
                sent = next
                try? await Task.sleep(for: .seconds(next.voice == nil ? 2 : 1))
            }
            if !Task.isCancelled { sending = nil }
        }
    }

    /// The dots, the words and the clock go on by themselves while iOS pauses the app, and Waker brings news every minute or few. Only a card that has
    /// heard nothing for much longer says so, instead of pretending to work.
    private func content(_ state: State) -> ActivityContent<State> {
        let stale: Date? = state.voice != nil ? .now + 90 : state.chat == nil ? nil : .now + (state.ask == nil ? 900 : 3600)
        guard state.voice == nil, let quiet = stale, let since = state.since else { return .init(state: state, staleDate: stale, relevanceScore: 100) }
        let hour = Int(-since.timeIntervalSinceNow / 3600) + 1, full = since.addingTimeInterval(Double(hour) * 3600)
        guard full < quiet else { return .init(state: state, staleDate: quiet, relevanceScore: 100) }
        var next = state
        next.hour = hour  // the small island shows it from then on
        if full != ring { ring = full; bell?.cancel(); bell = Task { [weak self] in  // iOS may take its time with a card that is out of date
            try? await Task.sleep(for: .seconds(full.timeIntervalSinceNow + 0.5))
            guard !Task.isCancelled, let self, let card = self.card, let now = self.wanted, now.since == since else { return }
            await card.update(self.content(now))
        } }
        return .init(state: next, staleDate: full, relevanceScore: 100)
    }

    private func hold(_ new: Activity<ReplyActivity>) {
        (card, here, since) = (new, true, .now)
        Task { [weak self] in
            for await now in new.activityStateUpdates where now == .dismissed || now == .ended {
                guard let self, self.card?.id == new.id else { return }
                self.drop()
                self.swiped = now == .dismissed
                self.lost()
            }
        }
    }

    /// The app is being closed while a voice card is up: the microphone is off then, so the card must go too.
    static func closing() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for one in Activity<ReplyActivity>.activities where one.content.state.voice != nil { await one.end(nil, dismissalPolicy: .immediate) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    private func drop() {
        (card, here) = (nil, false)
        sending?.cancel()
        sending = nil
    }

    /// Ends a card for certain: iOS may pause the app the moment nothing is left to do, and the card would stay.
    private func end(_ card: Activity<ReplyActivity>) {
        var time = UIBackgroundTaskIdentifier.invalid
        time = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(time) }
        Task {
            await card.end(nil, dismissalPolicy: .immediate)
            if card.activityState == .active || card.activityState == .stale {
                try? await Task.sleep(for: .seconds(1))  // an update was still on its way
                await card.end(nil, dismissalPolicy: .immediate)
            }
            UIApplication.shared.endBackgroundTask(time)
        }
    }
}
