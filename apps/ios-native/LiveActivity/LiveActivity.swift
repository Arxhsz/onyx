// The Lock Screen card and the Dynamic Island.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct OnyxWidgets: WidgetBundle {
    var body: some Widget {
        ReplyLive()
        HomeWidgets().body
    }
}

struct ReplyLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReplyActivity.self) { context in
            whole(context)
            .padding(16)
            .foregroundStyle(.white)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .widgetURL(link(context.state.chat))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { whole(context, island: true).padding(.horizontal, 6).padding(.bottom, 2) }
            } compactLeading: {
                Room { SmallStart(context: context, narrow: $0) }
            } compactTrailing: {
                Room { SmallEnd(context: context, narrow: $0) }
            } minimal: { if context.state.voice != nil { VoiceWave(context: context, height: 18, bars: 5) } else { Symbol(context: context) } }
            .widgetURL(link(context.state.chat))
            .keylineTint(accent(context))
        }
    }

    @ViewBuilder private func whole(_ context: LiveContext, island: Bool = false) -> some View {
        if let voice = context.state.voice { VoiceCard(context: context, voice: voice, island: island) } else { Card(context: context, island: island) }
    }
}

/// The two halves of the small island. Beside another app's activity both share one bubble with room for only about 42 points; what is wider is cut off
/// or not drawn at all. There the dots are smaller, and the number of sub-agents takes the place of the time.
struct Room<Content: View>: View {  // tells what is in it whether the island is narrow; iOS says so from 27 on
    @ViewBuilder let content: (Bool) -> Content
    var body: some View { if #available(iOS 27.0, *) { Told(content: content) } else { content(false) } }

    @available(iOS 27.0, *)
    private struct Told: View {
        @Environment(\.isDynamicIslandLimitedInWidth) private var narrow
        let content: (Bool) -> Content
        var body: some View { content(narrow) }
    }
}

struct SmallStart: View {
    let context: ActivityViewContext<ReplyActivity>
    let narrow: Bool
    var body: some View {
        if context.state.voice != nil { VoiceWave(context: context, height: 20, bars: 7) }
        else if narrow { Symbol(context: context, size: 13).font(.system(size: 12.5)) }
        else { HStack(spacing: 5) { Symbol(context: context); Agents(state: context.state, small: true) } }
    }
}

struct SmallEnd: View {
    let context: ActivityViewContext<ReplyActivity>
    let narrow: Bool
    var body: some View { half.padding(.trailing, narrow && context.state.voice == nil ? 4 : 0) }  // a little nearer to the dots than to the edge

    @ViewBuilder private var half: some View {
        if context.state.voice != nil {
            Image(systemName: voiceIcon(context.state)).font(.caption).foregroundStyle(context.state.ask != nil ? Color.warn : accent(context)).contentTransition(.symbolEffect(.replace))
        } else if narrow, context.state.agents != nil, context.state.ask == nil { Agents(state: context.state, small: true) }
        else if narrow, context.state.since == nil, context.state.percent == nil {  // no time to show: without a word half of the bubble is empty
            Text(context.state.chat == nil ? "Ready" : "Busy").font(.system(size: 10, weight: .medium).width(.condensed)).lineLimit(1).fixedSize()
        } else { Trailing(context: context, small: true, narrow: narrow) }
    }
}

private func link(_ id: String?) -> URL? {
    guard let id else { return URL(string: "onyx://") }
    return id.hasPrefix("image:") ? URL(string: "onyx://images") : URL(string: "onyx://chat/" + id)
}

func accent(_ context: ActivityViewContext<ReplyActivity>) -> Color { (Theme(rawValue: context.attributes.theme) ?? .mono).accent }

struct Symbol: View {
    let context: ActivityViewContext<ReplyActivity>
    var size: CGFloat = 19
    var body: some View {
        if context.state.beat != nil, context.state.ask == nil { Dots(since: context.state.since ?? .now, size: size).foregroundStyle(accent(context)) }
        else { picture }
    }
    private var picture: some View {
        Image(systemName: context.state.symbol).foregroundStyle(context.state.ask == nil ? accent(context) : Color.warn)
            .contentTransition(.symbolEffect(.replace))
    }
}

/// The app's thinking dots. A Live Activity may not run animations of its own, and updates that come every second are slowed down by iOS. A clock is
/// something iOS keeps going by itself, even while the app is paused. This one counts hundredths of a second in a font that draws the clock as one
/// picture of a dance, and that goes on to another dance every five seconds (make_dances.py). Six fonts have six orders; a reply keeps one.
struct Dots: View {
    let since: Date, size: CGFloat

    var body: some View {
        let em = size * 1.12
        // The clock lies on top of an empty box: iOS measured the clock itself for the small bubble beside another app's activity, and made it too wide.
        Color.clear.frame(width: em, height: em)
            .overlay(alignment: .leading) {
                Drawn(since: since, font: "OnyxDance\(Int(since.timeIntervalSince1970) % 6)", size: em)
                    .frame(width: em * 2.4, alignment: .leading)  // room for a clock; with less, iOS draws nothing
            }
            .clipped()
            .contentTransition(.identity)
            .accessibilityLabel("Working")
    }
}

/// The running clock itself, in one of the fonts that draw pictures with it.
struct Drawn: View {
    let since: Date, font: String, size: CGFloat
    var body: some View {
        Text(TimeDataSource<Date>.currentDate, format: .stopwatch(startingAt: since, showsHours: true, maxFieldCount: 4, maxPrecision: .milliseconds(10)))
            .font(.custom(font, fixedSize: size)).lineLimit(1)
    }
}

/// The working words: another one every five seconds, the old one sliding out before the new one comes in, and a light that passes over them.
/// All of it is a clock in a font (make_words.py), so it goes on smoothly while the app is paused.
struct LiveWords: View {
    let since: Date
    private let size: CGFloat = 15.5
    private var font: String { "OnyxWords\(Int(since.timeIntervalSince1970) % 3)" }

    var body: some View {
        Lit(since: since, size: size) { Drawn(since: since, font: font, size: size).frame(width: size * 8, alignment: .leading) }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .frame(height: size * 1.4)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2), .init(color: .black, location: 0.8), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .accessibilityElement().accessibilityLabel("Working")
    }
}

/// Text with the light passing over it. The light crosses eight times `size`, which must be more than the text is wide.
struct Lit<Words: View>: View {
    let since: Date, size: CGFloat
    @ViewBuilder let words: Words
    var body: some View {
        words.foregroundStyle(.white.opacity(0.55))
            .overlay(alignment: .leading) { words.foregroundStyle(.white).mask(alignment: .leading) { Drawn(since: since, font: "OnyxLight", size: size).frame(width: size * 8, alignment: .leading) } }
    }
}

/// The same on the Lock Screen and in the open island: the chat's name, what it does, and what it thinks.
struct Card: View {
    let context: ActivityViewContext<ReplyActivity>
    var island = false
    private var state: ReplyActivity.ContentState { context.state }
    private var quiet: Bool { context.isStale && state.hour == nil && state.chat != nil && state.ask == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: island ? 4 : 6) {
            HStack(spacing: 8) {
                Text(state.title ?? "Onyx").font(.subheadline.weight(.semibold)).lineLimit(1)
                Agents(state: state)
                Others(state: state)
                Spacer(minLength: 8)
                if state.ask == nil, state.chat != nil { Trailing(context: context).foregroundStyle(.secondary) }  // up here nothing else needs the room
            }
            HStack(spacing: 10) {
                Symbol(context: context, size: 22).font(.body).frame(width: 26, height: 32)
                Doing(context: context).frame(maxWidth: .infinity, alignment: .leading)
                if state.ask == nil, let chat = state.chat { StopButton(id: chat, size: 32) }
            }
            if let key = state.ask, let chat = state.chat { Answers(key: key, chat: chat, color: accent(context)) { StopButton(id: chat) } }
            else if let percent = state.percent { ProgressView(value: Double(percent), total: 100).tint(accent(context)) }
            else if quiet { Text("No news from your PC for a while. Tap to look.").font(.caption).foregroundStyle(.secondary) }
            else if state.chat == nil { Text("Follows your chats on every device").font(.caption).foregroundStyle(.secondary) }
            else if let pages = state.pages { Thought(pages: pages, typed: state.typed ?? .distantPast) }
        }
    }
}

struct Doing: View {
    let context: ActivityViewContext<ReplyActivity>
    private func said(_ text: String) -> some View { Text(text).font(.subheadline).lineLimit(2).minimumScaleFactor(0.85).contentTransition(.opacity) }
    var body: some View {
        if let since = context.state.since, context.state.ask == nil, context.state.beat != nil {
            if context.state.word != nil { LiveWords(since: since) } else { Lit(since: since, size: 44) { said(context.state.status) } }
        } else { said(context.state.status) }
    }
}

/// Pages of three lines of thinking that write themselves one after the other, again with a clock in a font (OnyxPage and OnyxLast in make_words.py), here as a mask.
/// The first line of a page was the last one before, so that the text seems to move up.
struct Thought: View {
    let pages: [String], typed: Date
    private let line: CGFloat = 16

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(pages.prefix(3).enumerated()), id: \.offset) { number, text in
                page(text, font: number == min(pages.count, 3) - 1 ? "OnyxLast\(number)" : "OnyxPage\(number)")
            }
        }
        .foregroundStyle(.white.opacity(0.7))
        .accessibilityElement().accessibilityLabel(pages.last ?? "")
    }

    private func page(_ text: String, font: String) -> some View {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), first = all.first?.isEmpty != false, lines = first ? Array(all.dropFirst()) : all
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, words in
                Text(words).font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.identity).frame(height: line)
            }
        }
        .frame(maxWidth: .infinity, minHeight: line * 3, alignment: .topLeading)
        .mask(alignment: .topLeading) {
            // without a line from before, the page begins one line higher in the mask, so that its first line writes itself as well
            Drawn(since: typed, font: font, size: line * 2.5).frame(width: line * 32.5, height: line * 3, alignment: .leading).offset(y: first ? -line : 0)
        }
    }
}

/// A running clock takes all the room it is offered, and iOS draws nothing, not even the rest of the card, if it is asked for its own size. So it gets
/// a frame as wide as its digits: always room for "12:34", as nothing may draw the card again at ten minutes, and wider after an hour. The digits never shrink. In the small island a clock of an hour
/// would not fit, so from there on it is "1h", "2h" and so on. The card is drawn again at every full hour (OneCard).
struct Trailing: View {
    let context: ActivityViewContext<ReplyActivity>
    var small = false, narrow = false

    private var age: TimeInterval { -(context.state.since?.timeIntervalSinceNow ?? 0) }
    private var hours: Int { max(Int(age / 3600), context.isStale ? context.state.hour ?? 0 : 0) }
    private var size: CGFloat { narrow ? hours > 0 ? 11 : 9.5 : small ? 12.5 : 15 }
    private var width: CGFloat {
        let (digits, colons): (CGFloat, CGFloat) = hours < 1 && age < 3590 ? (4, 1) : hours < 10 ? (5, 2) : (6, 2)
        return narrow ? 23 : size * (digits * 0.66 + colons * 0.32) + 2
    }

    var body: some View {
        Group {
            if let percent = context.state.percent { Text("\(percent)%").contentTransition(.numericText()).fixedSize() }
            else if small, hours > 0 { Text("\(hours)h").fixedSize() }
            else if let since = context.state.since {
                Text(timerInterval: since...since.addingTimeInterval(small ? 3599 : 24 * 3600), countsDown: false).multilineTextAlignment(.trailing).frame(width: width, alignment: .trailing)
            }
        }
        .font(.system(size: size).width(narrow ? .condensed : .standard)).monospacedDigit().lineLimit(1)
    }
}

struct StopButton: View {
    let id: String
    var size: CGFloat = 36
    var body: some View {
        Button(intent: StopReply(chat: id)) {
            Image(systemName: "stop.fill").font(.subheadline.weight(.bold)).frame(width: size, height: size).background(.white.opacity(0.16), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
    }
}

struct Answers<Last: View>: View {
    let key: String, chat: String, color: Color
    @ViewBuilder let last: Last
    var body: some View {
        HStack(spacing: 8) {
            Button(intent: AnswerAsk(chat: chat, key: key, ok: false)) {
                Text("Deny").frame(maxWidth: .infinity).frame(height: 38).background(.white.opacity(0.16), in: .capsule)
            }
            Button(intent: AnswerAsk(chat: chat, key: key, ok: true)) {
                Text("Approve").fontWeight(.semibold).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 38).background(color, in: .capsule)
            }
            last
        }
        .font(.subheadline)
        .buttonStyle(.plain)
    }
}
