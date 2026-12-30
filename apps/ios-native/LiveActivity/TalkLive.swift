// The card while the microphone is in use: a wide wave that changes with what is going on, and the words under it.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

typealias LiveContext = ActivityViewContext<ReplyActivity>

func voiceIcon(_ state: ReplyActivity.ContentState) -> String {
    if state.ask != nil { return "hand.raised.fill" }
    return switch state.voice?.step { case .speaking: "speaker.wave.2.fill"; case .thinking: "ellipsis"; case .done: "checkmark"; default: "mic.fill" }
}

struct VoiceCard: View {
    let context: LiveContext, voice: ReplyActivity.Spoken
    var island = false
    private var state: ReplyActivity.ContentState { context.state }
    private var gone: Bool { context.isStale && state.ask == nil && voice.step != .done }  // no news from the app: it was closed, so nobody listens
    private var since: Date { state.since ?? .now }

    var body: some View {
        VStack(alignment: .leading, spacing: island ? 6 : 9) {
            HStack(spacing: 8) {
                Text(state.title ?? "Onyx").font(.subheadline.weight(.semibold)).lineLimit(1)
                Agents(state: state)
                Others(state: state)
                Spacer(minLength: 8)
                if voice.step != .done, !gone {
                    Trailing(context: context).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                if gone { Image(systemName: "mic.slash.fill").font(.title3.weight(.bold)).foregroundStyle(.secondary).frame(height: 38) }
                else if voice.step == .done { Image(systemName: "checkmark").font(.title3.weight(.bold)).foregroundStyle(accent(context)).frame(height: 38) }
                else { VoiceWave(context: context, height: 38, bars: 25) }
                Text(said).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.opacity).frame(maxWidth: .infinity, alignment: .leading)
                if gone { EmptyView() } else if voice.typing, voice.step != .done {
                    Button(intent: TalkButton(.cancel)) { round("xmark") }.buttonStyle(.plain).accessibilityLabel("Cancel voice typing")
                    Button(intent: TalkButton(.keep)) { round("checkmark", accent(context)).foregroundStyle(.black) }.buttonStyle(.plain).accessibilityLabel("Finish voice typing")
                } else if !voice.typing {
                    if voice.step == .speaking {
                        Button(intent: TalkButton(.skip)) { round("mic.fill") }.buttonStyle(.plain).accessibilityLabel("Interrupt and talk")
                    }
                    Button(intent: TalkButton(.end)) { round("xmark") }.buttonStyle(.plain).accessibilityLabel("End talking")
                }
            }
            if let ask = state.ask, let chat = state.chat { Answers(key: ask, chat: chat, color: accent(context)) {} }
            else {
                Text(gone ? "Open Onyx to talk again" : voice.words.isEmpty ? voice.step == .listening ? "Say something" : " " : voice.words).font(.footnote).foregroundStyle(.white.opacity(voice.step == .speaking || voice.typing ? 0.85 : 0.6))
                    .lineLimit(2, reservesSpace: true).truncationMode(voice.step == .speaking ? .tail : .head).contentTransition(.opacity)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var said: String {
        if state.ask != nil { return "Needs your answer" }
        if gone { return "Voice ended" }
        return switch voice.step { case .listening: "Listening"; case .thinking: "Thinking"; case .speaking: "Speaking"; case .done: "In the message box" }
    }

    private func round(_ symbol: String, _ fill: Color = .white.opacity(0.16)) -> some View {
        Image(systemName: symbol).font(.subheadline.weight(.bold)).frame(width: 34, height: 34).background(fill, in: .circle)
    }
}

/// 25 bars that move all the time, drawn by a running clock in a font (make_voice.py), like the dots of the other cards. Fewer bars: the middle ones.
struct VoiceWave: View {
    let context: LiveContext
    let height: CGFloat, bars: Int

    var body: some View {
        // each bar has 0.16 of the height for itself
        let whole = height * 4, seen = height * 0.16 * CGFloat(bars)
        Color.clear.frame(width: seen, height: height)  // on an empty box, so that iOS never makes the island as wide as the clock (see Dots)
            .overlay(alignment: .leading) {
                Drawn(since: context.state.since ?? .now, font: font, size: height)
                    .foregroundStyle(accent(context))
                    .frame(width: whole * 1.5, height: height, alignment: .leading)
                    .offset(x: -(whole - seen) / 2)
            }
            .clipped()
            .contentTransition(.identity)
            .accessibilityHidden(true)
    }

    private var font: String { context.state.voice?.step == .thinking ? "OnyxVoiceThink" : context.state.voice?.step == .speaking ? "OnyxVoiceSpeak" : "OnyxVoiceListen" }
}

/// The sub-agents that work for this chat now; nothing when there are none.
struct Agents: View {
    let state: ReplyActivity.ContentState
    var small = false
    var body: some View {
        if let count = state.agents, state.ask == nil || !small {
            HStack(spacing: small ? 2 : 4) {
                Image(systemName: "person.2.fill").font(.system(size: small ? 9 : 10))
                Text(small ? "\(count)" : count == 1 ? "1 sub-agent" : "\(count) sub-agents").font(small ? .system(size: 12, weight: .semibold) : .caption2.weight(.medium)).contentTransition(.numericText())
            }
            .lineLimit(1).fixedSize().foregroundStyle(.white.opacity(small ? 0.9 : 0.75))
            .padding(.horizontal, small ? 0 : 7).padding(.vertical, small ? 0 : 2).background(.white.opacity(small ? 0 : 0.12), in: .capsule)
            .accessibilityElement().accessibilityLabel(count == 1 ? "1 sub-agent works" : "\(count) sub-agents work")
        }
    }
}

/// Other work that is going on while the card is about something else.
struct Others: View {
    let state: ReplyActivity.ContentState
    var body: some View {
        if let more = state.more {
            Text(state.waits == true ? "Approval waiting" : "+\(more) more").font(.caption2.weight(.medium)).lineLimit(1).fixedSize().contentTransition(.opacity)
                .foregroundStyle(state.waits == true ? Color.warn : .white.opacity(0.65)).padding(.horizontal, 7).padding(.vertical, 2).background(.white.opacity(0.12), in: .capsule)
        }
    }
}
