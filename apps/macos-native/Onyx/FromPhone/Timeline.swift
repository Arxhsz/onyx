// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Keeps long chats fast: only the newest part of a chat is handed to the screen, older parts come back while scrolling up. What is on the screen is
// drawn for real: a lazy list guesses the heights of its other rows, and with very tall answers it guessed the chat to an empty page.
// Plain values without any screen, shared with the Mac app.
import Foundation

struct Timeline {
    static let step = 12
    #if os(macOS)
    static let most = 220  // the Mac keeps more above the window
    #else
    static let most = 120
    #endif

    private(set) var items: [Item] = []            // what the screen draws
    private(set) var reserve: [Item] = []          // older ones that are already here
    private(set) var cursor: String?               // where the PC goes on with even older ones
    private(set) var came: [String: Date] = [:]    // when a message arrived while the chat was open, for its way in

    /// Where the last messages begin that together are about this tall.
    private static func end(of items: [Item], tall: Int = 2400, least: Int = 6, most: Int = 40) -> Int {
        var place = items.count, height = 0
        while place > 0, height < tall || items.count - place < least, items.count - place < most {
            place -= 1
            switch items[place].kind {
            case .agent(let text): height += 40 + text.utf8.count / 2
            case .user: height += 60
            default: height += 30
            }
        }
        return place
    }

    /// The chat as the PC sent it: all of it, or its newest part. What was already on the screen stays there.
    mutating func adopt(_ new: [Item], cursor next: String?, sameChat: Bool) {
        if sameChat, let start = new.first, let place = items.firstIndex(where: { $0.id == start.id }) {
            items = items[..<place] + new
        } else if sameChat, let start = items.first, let place = new.firstIndex(where: { $0.id == start.id }) {
            reserve = Array(new[..<place]); items = Array(new[place...]); cursor = next
        } else {
            let cut = Self.end(of: new)
            reserve = Array(new[..<cut]); items = Array(new[cut...]); cursor = next
        }
    }

    /// Brings back the next older ones that are here, few at a time so that scrolling stays smooth. False when they have to be asked for.
    mutating func showEarlier() -> Bool {
        guard !reserve.isEmpty else { return false }
        let cut = Self.end(of: reserve, tall: 1200, least: 1, most: Self.step)
        items.insert(contentsOf: reserve[cut...], at: 0)
        reserve.removeSubrange(cut...)
        return true
    }

    /// Older ones from the PC. An id that is used twice for different things gets a new one, since every row needs its own.
    mutating func addEarlier(_ older: [Item], cursor next: String?) {
        let known = Dictionary((reserve + items).map { ($0.id, $0) }) { a, _ in a }
        let fresh = older.compactMap { item -> Item? in
            guard let same = known[item.id] else { return item }
            guard same.kind != item.kind else { return nil }
            var copy = Item(id: item.id + "~" + (cursor ?? ""), kind: item.kind, media: item.media, cut: item.cut)
            copy.turn = item.turn; copy.later = item.later; copy.versions = item.versions; copy.found = item.found
            return copy
        }
        reserve = fresh + reserve
        cursor = next
    }

    /// Back at the newest message, the far older ones leave the screen again.
    mutating func trim() {
        if items.count > Self.most { shorten() }
    }

    /// Only the newest messages stay in the list. 
    mutating func shorten() {
        let cut = Self.end(of: items)
        reserve += items[..<cut]
        items.removeSubrange(..<cut)
    }

    /// The chat went back to before this turn. False when that turn is not here.
    mutating func cut(from turn: String) -> Bool {
        if let place = items.firstIndex(where: { $0.turn == turn }) { items.removeSubrange(place...) }
        else if let place = reserve.firstIndex(where: { $0.turn == turn }) { reserve.removeSubrange(place...); items = [] }
        else { return false }
        if items.isEmpty {  // everything that was on the screen came after it
            let start = Self.end(of: reserve)
            items = Array(reserve[start...])
            reserve.removeSubrange(start...)
        }
        return true
    }

    mutating func clear() { self = Timeline() }

    mutating func put(_ item: Item) {
        var item = item
        if case .user = item.kind, let turn = item.turn { item.later = items.contains { if case .user = $0.kind { $0.turn == turn && $0.id != item.id } else { false } } }
        if let place = items.lastIndex(where: { $0.id == item.id }) { items[place] = item } else { arrive(item) }
    }

    private mutating func arrive(_ item: Item) {
        if came.count > 40 { came = came.filter { $0.value.timeIntervalSinceNow > -2 } }
        came[item.id] = .now
        items.append(item)
    }

    mutating func write(_ text: String, to id: String) {
        if let place = items.lastIndex(where: { $0.id == id }) {
            if case let .agent(old) = items[place].kind { items[place].kind = .agent(old + text) }
        } else { arrive(Item(id: id, kind: .agent(text))) }
    }

    mutating func print(_ text: String, from id: String) {  // the command stays on top; of long output the end is kept
        guard let place = items.lastIndex(where: { $0.id == id }), case let .tool(icon, title, detail) = items[place].kind else { return }
        let all = detail + text
        items[place].kind = .tool(icon: icon, title: title, detail: all.count > 8000 ? title + "\n\n\u{2026}" + all.suffix(6000) : all)
    }
}