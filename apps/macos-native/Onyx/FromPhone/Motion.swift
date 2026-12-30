// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Onyx's own movement: the loading ring, the thinking mark with its words, and text that types itself.
// Plain SwiftUI without anything from the app around it, so the iPhone and the Mac app share this file as it is.
import SwiftUI

// MARK: loading ring

/// The icon's octagon, with a light running around it. Takes the foreground color around it.
/// Small as it is, it runs with Reduce Motion on as well: it says that something is going on.
struct OnyxSpinner: View {
    var size: CGFloat = 22

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { time in
            Canvas { canvas, area in
                let now = time.date.timeIntervalSinceReferenceDate
                for n in 0..<8 {
                    var piece = Piece.facet(2 * .pi * Double(n) / 8, away: 1, light: Piece.trail(now / 1.1, n))
                    piece.hx *= 1.18; piece.hy *= 1.18; piece.wide = 0.3
                    piece.draw(canvas, area, scale: size / 2.4)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Loading")
    }
}

// MARK: thinking mark

/// Which figure is on now. Asked while drawing, so it is a plain object that no view watches.
private final class Dance {
    private var now = Figure.allCases.randomElement()!, last: Figure?
    private var began: Double?, lastBegan = 0.0, length = 4.0

    func pieces(at time: Double) -> [Piece] {
        let start = began ?? time
        began = start
        if time - start > length {
            last = now; lastBegan = start
            now = Figure.allCases.filter { $0 != now }.randomElement()!
            began = time; length = .random(in: 3...6)
        }
        let t = time - began!, new = now.pieces(t)
        guard let last, t < 0.6 else { return new }
        let share = t / 0.6, soft = share * share * (3 - 2 * share)
        return zip(last.pieces(time - lastBegan), new).map { $0.mixed(with: $1, soft) }
    }
}

/// Eight dots that melt from one dance into the next. Takes the foreground color around it.
/// It dances with Reduce Motion on as well: it is as small as a letter, and standing still it looked broken.
struct ThinkingMark: View {
    var size: CGFloat = 20
    var left: Date?  // since when the reply is over: the dots gather in the middle and go out
    #if DEBUG
    var only: Figure?
    #endif
    static let leaving = 0.45
    @State private var dance = Dance()

    var body: some View {
        TimelineView(.animation) { time in
            Canvas { canvas, area in
                let now = time.date.timeIntervalSinceReferenceDate
                let gone = left.map { max(0, min(1, time.date.timeIntervalSince($0) / Self.leaving)) } ?? 0
                for piece in pieces(now) { piece.draw(canvas, area, scale: size / 2, gone: gone) }
            }
        }
        .frame(width: size * 1.2, height: size * 1.2)  // some dances reach a little over the edge
        .padding(-size * 0.1)
        .accessibilityHidden(true)
    }

    private func pieces(_ now: Double) -> [Piece] {
        #if DEBUG
        if let only { return only.pieces(now.truncatingRemainder(dividingBy: 5)) }
        #endif
        return dance.pieces(at: now)
    }
}

/// The mark with a word beside it. `known` is what is really going on, if that is known; else one of the words shows.
struct WorkingLine: View {
    let words: [String]
    var known: String?
    var thought = ""
    var left: Date?
    @State private var word = ""

    var body: some View {
        HStack(spacing: 10) {
            ThinkingMark(left: left)
            if left == nil { Shimmer(text: line).layoutPriority(1) }
            if left == nil, !aside.isEmpty {  // the newest of its thoughts, in what room is left on the same line
                Text(aside).font(.footnote).foregroundStyle(Color.secondary).lineLimit(1).truncationMode(.head)
                    .padding(.leading, 4).frame(minWidth: 0, alignment: .leading).transition(.opacity).accessibilityIdentifier("thinking")
            }
        }
        .frame(minHeight: 26)
        .animation(.easeOut(duration: 0.25), value: aside.isEmpty)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(known ?? "Working")
        .task(id: words.isEmpty) {
            while !Task.isCancelled {
                word = (words.isEmpty ? Self.first : words).filter { $0 != word }.randomElement() ?? word
                try? await Task.sleep(for: .seconds(.random(in: 6...10)))
            }
        }
    }

    /// The headline that thoughts begin with, or their last line.
    private var aside: String {
        let all = thought.trimmingCharacters(in: .whitespacesAndNewlines), parts = all.components(separatedBy: "**")
        if all.hasPrefix("**"), parts.count > 2, let head = parts.dropLast().last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { return head }
        return String((all.split(whereSeparator: \.isNewline).last ?? "").suffix(140))
    }

    private var line: String {
        let ends = CharacterSet(charactersIn: ".\u{2026} "), real = known?.trimmingCharacters(in: ends) ?? ""
        return (real.isEmpty ? word.isEmpty ? "Thinking" : word.trimmingCharacters(in: ends) : real) + "\u{2026}"
    }

    /// Until this device has made up its own words.
    static let first = ["Pondering", "Simmering", "Tinkering", "Untangling", "Percolating", "Sketching", "Rummaging", "Polishing", "Brewing", "Weaving", "Musing", "Puzzling"]
}

/// Keeps the line on screen for a moment after the reply, while its dots gather.
struct WorkingRow: View {
    let on: Bool
    let words: [String]
    var known: String?
    var thought = ""     // what it is thinking: next to the words
    @State private var shown = false
    @State private var left: Date?

    var body: some View {
        Group { if on || shown { WorkingLine(words: words, known: known, thought: on ? thought : "", left: on ? nil : left) } }
            .onChange(of: on, initial: true) { _, now in
                if now { shown = true; left = nil } else if shown { left = .now }
            }
            .task(id: left) {
                guard left != nil else { return }
                try? await Task.sleep(for: .seconds(ThinkingMark.leaving))
                if !Task.isCancelled { shown = false; left = nil }
            }
    }
}

/// Words with a soft light passing over them, letter by letter. There is one clock for as long as it is on the screen, and new words
/// come in on that same clock: a clock that starts anew with each word sometimes stood still.
struct Shimmer: View {
    let text: String
    @State private var old = ""
    @State private var now = ""                // new words are taken over together with the time, so that none show before they fade in
    @State private var since = Date.distantPast
    private static let change = 0.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { time in
            let turn = time.date.timeIntervalSinceReferenceDate / 1.9, light = turn - turn.rounded(.down)
            let share = max(0, min(1, time.date.timeIntervalSince(since) / Self.change)), soft = share * share * (3 - 2 * share)
            ZStack(alignment: .leading) {  // the old words float up and out while the new ones come in from below
                if share < 1, !old.isEmpty { line(old, light).opacity(1 - min(1, soft * 1.6)).blur(radius: 3 * soft).offset(y: -7 * soft) }
                line(now.isEmpty ? text : now, light).opacity(soft).blur(radius: 3 * (1 - soft)).offset(y: 7 * (1 - soft))
            }
        }
        .onChange(of: text, initial: true) { _, new in old = now; now = new; since = .now }
    }

    private func line(_ words: String, _ light: Double) -> some View {
        Text(lit(words, light)).font(.subheadline).lineLimit(1).truncationMode(.middle)
    }

    private func lit(_ text: String, _ t: Double) -> AttributedString {
        let count = Double(text.count)
        var out = AttributedString()
        for (n, letter) in text.enumerated() {
            let away = (Double(n) - (t * 1.7 - 0.35) * count) / 3.5
            var one = AttributedString(String(letter))
            one.foregroundColor = Color.primary.opacity(0.5 + 0.5 * exp(-away * away))
            out += one
        }
        return out
    }
}

// MARK: the way to the end of a chat

/// Whether a chat follows its newest words. Only the person ends that, by scrolling up: when something tall arrives at once, the end is far away
/// for a moment too, and taking that for scrolling left the chat behind.
@MainActor @Observable final class ChatEnd {
    fileprivate struct Place: Equatable {
        var offset, content, room: Double
        var gap: Double { content - room - offset }
    }

    private(set) var following = true
    private(set) var away = false              // far enough for the button
    private(set) var jumps = 0                 // part of the list's id: a far jump makes the list anew, at its end
    fileprivate(set) var slide = 0.0
    @ObservationIgnored fileprivate var touching = false
    @ObservationIgnored fileprivate var going = false
    private(set) var rolling = false           // after the fingers are off
    @ObservationIgnored var top = false        // near the first message that is here: older ones are fetched
    @ObservationIgnored private var gap = 0.0
    @ObservationIgnored private var chat = ""   // the list of the chat before still reports while it fades out
    @ObservationIgnored private var offset = 0.0
    @ObservationIgnored private var kept = 0.0
    @ObservationIgnored private var before: Place?
    @ObservationIgnored private var newest = Place(offset: 0, content: 0, room: 0)

    func follow() { if !following { following = true }; if away { away = false } }

    fileprivate func roll(_ on: Bool) { if rolling != on { rolling = on } }

    /// Another chat starts at its end, whatever was done in the one before.
    func begin(_ id: String, _ position: Binding<ScrollPosition>) {
        chat = id
        (gap, offset, kept, slide, going) = (0, 0, 0, 0, false)
        follow()
        position.wrappedValue = ScrollPosition(edge: .bottom)
    }

    /// Straight down, and down only. From far away the list is made anew at its end, like a chat that is opened, with only the newest messages in it.
    func go(_ position: Binding<ScrollPosition>, _ shorten: () -> Void) async {
        follow()
        going = true
        if gap < 1800 {
            withAnimation(.easeOut(duration: 0.3)) { position.wrappedValue.scrollTo(edge: .bottom) }
        } else {
            shorten()
            position.wrappedValue = ScrollPosition(edge: .bottom)
            jumps += 1
            slide = 70
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(.easeOut(duration: 0.3)) { slide = 0 }
        }
        try? await Task.sleep(for: .milliseconds(330))
        going = false
        for _ in 0..<12 where following && abs(gap) > 1 {
            position.wrappedValue.scrollTo(edge: .bottom)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// The app comes back to the screen. While it is away iOS lays the screen out in other sizes for its pictures in the app switcher, and what a lazy
    /// list then takes for its place can be far from any message: an empty screen.
    func renew(_ position: Binding<ScrollPosition>, _ shorten: () -> Void) {
        if following {
            gap = 0
            shorten()
            position.wrappedValue = ScrollPosition(edge: .bottom)
            jumps += 1
        } else { position.wrappedValue.scrollTo(y: kept) }
    }
    func leave() { kept = offset }

    /// The list tells its place while the window is being laid out. Scrolling it right there measures more rows, which moves it again, and a Mac app that
    /// lays its window out about a hundred times for one picture is ended by macOS. So the Mac answers once a picture, after the layout.
    fileprivate func settle(_ old: Place, _ new: Place, _ then: @escaping (Place, Place) -> Void) {
        newest = new
        guard before == nil else { return }
        before = old
        Task {
            try? await Task.sleep(for: .milliseconds(8))
            guard let first = before else { return }
            before = nil
            then(first, newest)
        }
    }

    fileprivate func moved(_ old: Place, _ new: Place, growingUp: Bool, _ position: Binding<ScrollPosition>, _ from: String, _ reached: () -> Void) {
        guard from == chat else { return }
        let was = gap
        gap = new.gap
        offset = new.offset
        if gap < 60 {
            if !following || was >= 60 { reached() }
            follow()
        } else if new.offset < old.offset - 0.5, touching || Hand.scrolls, !going {
            if following { following = false }
        } else if following, !going, !growingUp {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            withTransaction(still) { position.wrappedValue.scrollTo(edge: .bottom) }
        }
        let far = !following && gap > 120
        if far != away { away = far }
    }
}

/// Whether the person scrolls right now. Long texts also move by themselves while they are measured, so the movement alone says nothing.
/// The phases above tell it for fingers; a mouse wheel, the scroll bar and the keyboard have none.
@MainActor enum Hand {
    static var last = Date.distantPast
    #if os(macOS)
    private static let watch = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDragged, .keyDown]) { event in
        if event.type != .keyDown || [115, 116, 126].contains(event.keyCode) { last = .now }  // Home, Page Up, Up
        return event
    }
    #endif
    static func start() {
        #if os(macOS)
        _ = watch
        #endif
    }
    static var scrolls: Bool { last.timeIntervalSinceNow > -0.35 }
}

extension View {
    /// `growingUp`: older messages are being added above, and what is read stays in place.
    func follows(_ end: ChatEnd, _ position: Binding<ScrollPosition>, chat: String, growingUp: Bool, reached: @escaping () -> Void) -> some View {
        defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(end.following ? .bottom : nil, for: .sizeChanges)
            .scrollPosition(position)
            .offset(y: end.slide)
            .onAppear { Hand.start() }
            .onScrollPhaseChange { _, phase in end.touching = phase != .idle; end.roll(phase == .decelerating) }  // .animating: a tap on the clock, which scrolls to the top
            .onScrollGeometryChange(for: ChatEnd.Place.self) {
                ChatEnd.Place(offset: $0.contentOffset.y, content: $0.contentSize.height + $0.contentInsets.bottom, room: $0.containerSize.height)
            } action: { old, new in
                #if os(macOS)
                end.settle(old, new) { end.moved($0, $1, growingUp: growingUp, position, chat, reached) }
                #else
                end.moved(old, new, growingUp: growingUp, position, chat, reached)
                #endif
            }
    }
}

/// Keeps what is read in its place while older messages are added above it. SwiftUI holds a place only as long as nobody scrolls: under a finger, or
/// while the list still rolls, it stayed at the top instead, which fetched the next older ones, and so on through the whole chat.
/// It lies behind the messages and moves the list by just as much as they grew, in the same picture. The list keeps rolling.
struct PlaceKeeper {
    /// How often older ones were added, and whether the end is followed. Asked at the moment the list grows: the screen would tell it a picture too late.
    let times: () -> (Int, following: Bool)

    @MainActor final class Keeper: PlaceView {
        var times: () -> (Int, following: Bool) = { (0, true) }
        private var done = 0
        private weak var list: ListView?
        private var watch: Any?  // it ends with the list
        private var tall = 0.0

        func find() {
            var view = superview
            while let up = view, !(up is ListView) { view = up.superview }
            guard let found = view as? ListView, found !== list else { return }
            list = found
            #if os(macOS)
            watch.map(NotificationCenter.default.removeObserver)
            tall = Double(found.documentView?.frame.height ?? 0)
            found.documentView?.postsFrameChangedNotifications = true
            watch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: found.documentView, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.grew() } }
            #else
            tall = found.contentSize.height
            watch = found.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.grew() } }
            #endif
        }

        private func grew() {
            guard let list else { return }
            #if os(macOS)
            let now = Double(list.documentView?.frame.height ?? 0)
            #else
            let now = list.contentSize.height
            #endif
            let more = now - tall
            tall = now
            // once for each time older ones were added: what grows after that are new lines at the end, and they move nothing
            let (time, following) = times()
            guard more > 0, time != done else { return }
            done = time
            guard !following else { return }
            #if os(macOS)
            let clip = list.contentView
            clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + more))
            list.reflectScrolledClipView(clip)
            #else
            list.contentOffset.y += more
            #endif
        }
    }
}

#if os(macOS)
typealias PlaceView = NSView
typealias ListView = NSScrollView
extension PlaceKeeper: NSViewRepresentable {
    func makeNSView(context: Context) -> Keeper { Keeper() }
    func updateNSView(_ view: Keeper, context: Context) { update(view) }
}
extension PlaceKeeper.Keeper { override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); find() } }
#else
typealias PlaceView = UIView
typealias ListView = UIScrollView
extension PlaceKeeper: UIViewRepresentable {
    func makeUIView(context: Context) -> Keeper { let view = Keeper(); view.isUserInteractionEnabled = false; return view }
    func updateUIView(_ view: Keeper, context: Context) { update(view) }
}
extension PlaceKeeper.Keeper { override func didMoveToWindow() { super.didMoveToWindow(); find() } }
#endif

private extension PlaceKeeper {
    @MainActor func update(_ view: Keeper) { view.find(); view.times = times }
}

// MARK: typing

/// Types itself letter by letter. The whole text takes its place at once, so nothing around it moves.
struct TypedText: View {
    let text: String
    var done: () -> Void = {}
    @State private var count = 0
    @State private var cursor = true

    var body: some View {
        Text(shown)
            .accessibilityLabel(text)
            .task(id: text) {
                count = 0
                cursor = true
                while count < text.count {
                    try? await Task.sleep(for: .milliseconds(.random(in: 22...50)))
                    guard !Task.isCancelled else { return }
                    count += 1
                }
                done()
                for _ in 0..<4 where cursor {
                    try? await Task.sleep(for: .milliseconds(420))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.3)) { cursor.toggle() }
                }
                withAnimation(.easeInOut(duration: 0.3)) { cursor = false }
            }
    }

    private var shown: AttributedString {
        var typed = AttributedString(String(text.prefix(count))), mark = AttributedString("\u{2060}|\u{2060}"), rest = AttributedString(String(text.dropFirst(count)))
        typed.foregroundColor = .primary
        mark.foregroundColor = cursor ? .secondary : .clear
        rest.foregroundColor = .clear
        return typed + mark + rest
    }
}

/// A new message fades in and slides up a little, as on the PC. One that was here already just stands there.
struct Arrival: ViewModifier {
    @State private var here: Bool

    init(at: Date?) { _here = State(initialValue: at.map { $0.timeIntervalSinceNow < -0.3 } ?? true) }

    func body(content: Content) -> some View {
        content.opacity(here ? 1 : 0).offset(y: here ? 0 : 10)
            .onAppear { if !here { withAnimation(.easeOut(duration: 0.28)) { here = true } } }
    }
}

/// A chat that is being deleted: grey and pulsing, and nothing on it can be pressed.
struct Leaving: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content.disabled(on).grayscale(on ? 1 : 0).phaseAnimator(on ? [0.5, 0.2] : [1]) { row, strength in row.opacity(strength) } animation: { _ in .easeInOut(duration: 0.7) }
    }
}
