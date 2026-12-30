// How the widgets look. iOS can draw them in one tint or in clear glass; everything important then stays white.
import AppIntents
import SwiftUI
import WidgetKit

func short(_ tokens: Double) -> String { tokens < 1000 ? "\(Int(tokens))" : "\(Int((tokens / 1000).rounded()))K" }

struct Ring<Content: View>: View {
    let fraction: Double
    let color: Color
    var width: CGFloat = 9
    @ViewBuilder let content: Content
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: width)
            Circle().trim(from: 0, to: max(0.015, fraction)).stroke(color, style: .init(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90)).widgetAccentable()
            content
        }
        .padding(width / 2)
    }
}

/// The octagon from the app icon.
struct Facets: View {
    var color: Color = .white
    var body: some View {
        Canvas { canvas, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2), outer = min(size.width, size.height) / 2, inner = outer * 0.56
            func corner(_ n: Int, _ r: CGFloat) -> CGPoint {
                let a = (Double(n) + 0.5) * .pi / 4
                return CGPoint(x: middle.x + r * cos(a), y: middle.y + r * sin(a))
            }
            for n in 0..<8 {
                var path = Path()
                path.addLines([corner(n, outer), corner(n + 1, outer), corner(n + 1, inner), corner(n, inner)])
                path.closeSubpath()
                canvas.fill(path, with: .color(color.opacity([0.5, 0.36, 0.55, 0.8, 1, 0.92, 0.78, 0.62][n])))
            }
        }
        .accessibilityHidden(true)
    }
}

struct Elapsed: View {
    let since: Double?
    let now: Date
    var body: some View {
        if let since {
            let start = Date(timeIntervalSince1970: since)
            Text(timerInterval: min(start, now)...start.addingTimeInterval(24 * 3600), countsDown: false)
                .monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 48, alignment: .trailing)
        }
    }
}

struct Warning: View {
    let text: String
    var body: some View { Label(text, systemImage: "exclamationmark.circle").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
}

struct Tile: View {
    let title: String, symbol: String, url: URL
    var strong = false
    let color: Color
    var tall = true
    var body: some View {
        Link(destination: url) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                if tall { Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .foregroundStyle(strong ? color : .white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(strong ? 0.16 : 0.09), in: .rect(cornerRadius: 14))
        }
        .accessibilityLabel(title)
    }
}

struct StartRow: View {
    let color: Color
    var tall = true
    var body: some View {
        HStack(spacing: 8) {
            Tile(title: "New chat", symbol: "square.and.pencil", url: URL(string: "onyx://new")!, strong: true, color: color, tall: tall)
            Tile(title: "Talk", symbol: "waveform", url: URL(string: "onyx://speak")!, color: color, tall: tall)
            Tile(title: "Images", symbol: "photo", url: URL(string: "onyx://images")!, color: color, tall: tall)
        }
    }
}

struct RunningRow: View {
    let run: PCSummary.Running
    let entry: Entry
    var body: some View {
        HStack(spacing: 8) {
            Link(destination: OnyxRoute.chat(run.threadId)) {
                HStack(spacing: 8) {
                    Image(systemName: run.threadId.hasPrefix("image:") ? "photo" : "ellipsis").font(.caption.weight(.bold)).foregroundStyle(entry.theme.accent).widgetAccentable().frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(run.title).font(.footnote.weight(.semibold)).lineLimit(1)
                        Text(run.doing ?? "Working").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .privacySensitive()
                    Spacer(minLength: 4)
                    if let percent = run.percent {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("\(Int(percent))%").font(.caption.weight(.semibold)).monospacedDigit()
                            if let left = run.minutesLeft { Text(left < 1 ? "under 1 min" : "\(Int(left.rounded())) min left").font(.system(size: 10)).foregroundStyle(.secondary) }
                        }
                    } else if entry.trustworthy { Elapsed(since: run.startedAt, now: entry.date).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Button(intent: StopOneIntent(chat: run.threadId)) {
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).frame(width: 26, height: 26).background(.white.opacity(0.14), in: .circle)
            }
            .buttonStyle(.plain).accessibilityLabel("Stop " + run.title)
        }
    }
}

struct WaitingRow: View {
    let ask: PCSummary.Waiting
    var body: some View {
        Link(destination: OnyxRoute.chat(ask.threadId)) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(Color.warn).widgetAccentable().frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ask.title).font(.footnote.weight(.semibold)).lineLimit(1)
                    Text(ask.headline ?? "Needs your approval").font(.caption2).foregroundStyle(Color.warn).lineLimit(1)
                }
                .privacySensitive()
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            }
        }
    }
}

struct RecentRow: View {
    let chat: PCSummary.Recent
    var body: some View {
        Link(destination: OnyxRoute.chat(chat.threadId)) {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left").font(.caption2).foregroundStyle(.secondary).frame(width: 18)
                Text(chat.title).font(.footnote).lineLimit(1).privacySensitive()
                Spacer(minLength: 4)
                if let at = chat.at { Text(Entry.time(Date(timeIntervalSince1970: at))).font(.caption2).foregroundStyle(.secondary).fixedSize() }
            }
        }
    }
}

struct ContextLine: View {
    let context: PCSummary.Context
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Context \(Int((context.fraction * 100).rounded()))%").font(.caption2.weight(.semibold))
                Spacer()
                if let left = context.left { Text(short(left) + (context.compactsAt == nil ? " left" : " until it compacts")).font(.caption2).foregroundStyle(.secondary) }
            }
            GeometryReader { space in
                Capsule().fill(.white.opacity(0.16))
                Capsule().fill(color).frame(width: max(4, space.size.width * context.fraction)).widgetAccentable()
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .combine)
    }
}

struct HomeView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    private var color: Color { entry.theme.accent }

    var body: some View {
        Group {
            switch family {
            case .systemSmall: small
            case .systemMedium: medium
            default: large
            }
        }
        .foregroundStyle(.white, .white.opacity(mode == .fullColor ? 0.6 : 0.85))  // small text stays readable on clear glass
        .environment(\.colorScheme, .dark)  // black in light mode too
        .containerBackground(for: .widget) { Color.black }
    }

    // MARK: small

    @ViewBuilder private var small: some View {
        switch entry.shows {
        case .context: smallContext
        case .start: smallStart
        case .automatic, .chats:
            if let ask = entry.waiting.first { smallChat("hand.raised.fill", Color.warn, ask.title, ask.headline ?? "Needs your approval", nil, ask.threadId) }
            else if let run = entry.running.first { smallChat(run.threadId.hasPrefix("image:") ? "photo" : "ellipsis", color, run.title, run.doing ?? "Working", run, run.threadId) }
            else if entry.shows == .chats, let last = entry.recent.first { smallChat("bubble.left", color, last.title, last.at.map { Entry.time(Date(timeIntervalSince1970: $0)) } ?? "", nil, last.threadId) }
            else { smallStart }
        }
    }

    private var smallStart: some View {
        VStack(alignment: .leading) {
            Facets(color: color).frame(width: 40, height: 40).widgetAccentable()
            Spacer()
            Text("New chat").font(.headline)
            Text(entry.warning ?? entry.summary.model ?? "Onyx").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(URL(string: "onyx://new"))
    }

    private var smallContext: some View {
        VStack(spacing: 8) {
            Ring(fraction: entry.summary.context?.fraction ?? 0, color: color) {
                VStack(spacing: 0) {
                    Text(entry.summary.context?.used == nil ? "–" : "\(Int(((entry.summary.context?.fraction ?? 0) * 100).rounded()))%").font(.title2.weight(.semibold)).monospacedDigit()
                    Text("context").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let warning = entry.warning { Warning(text: warning) }
            else if let left = entry.summary.context?.left { Text(short(left) + (entry.summary.context?.compactsAt == nil ? " left" : " until it compacts")).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
        }
        .frame(maxWidth: .infinity)
        .widgetURL(entry.summary.context?.threadId.map(OnyxRoute.chat) ?? URL(string: "onyx://home"))
    }

    private func smallChat(_ symbol: String, _ tone: Color, _ title: String, _ status: String, _ run: PCSummary.Running?, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(tone).widgetAccentable()
                Spacer()
                if let percent = run?.percent { Text("\(Int(percent))%").font(.headline).monospacedDigit() }
                else if let run, entry.trustworthy { Elapsed(since: run.startedAt, now: entry.date).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(2).privacySensitive()
            Text(entry.warning ?? status).font(.caption).foregroundStyle(.secondary).lineLimit(2).privacySensitive()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(OnyxRoute.chat(id))
    }

    // MARK: medium

    private var medium: some View {
        VStack(alignment: .leading, spacing: 9) {
            StartRow(color: color, tall: entry.shows == .start).frame(maxHeight: entry.shows == .start ? .infinity : 38)
            if entry.shows == .context, let context = entry.summary.context {
                Spacer(minLength: 0)
                ContextLine(context: context, color: color)
                if let run = entry.running.first { RunningRow(run: run, entry: entry) } else if let chat = entry.recent.first { RecentRow(chat: chat) }
            } else if entry.shows != .start { rows(entry.warning == nil ? 3 : 2) }
            if let warning = entry.warning { Warning(text: warning) }
            if entry.shows != .start { Spacer(minLength: 0) }
        }
    }

    // MARK: large

    private var large: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Facets(color: color).frame(width: 20, height: 20).widgetAccentable()
                Text("Onyx").font(.subheadline.weight(.semibold))
                Spacer()
                if let warning = entry.warning { Warning(text: warning) } else if let model = entry.summary.model { Text(model).font(.caption).foregroundStyle(.secondary) }
            }
            StartRow(color: color).frame(height: 54)
            rows(entry.shows == .start ? 3 : 6)
            Spacer(minLength: 0)
            if let context = entry.summary.context, context.used != nil { ContextLine(context: context, color: color) }
        }
    }

    /// Approvals first, then work in progress, then recent chats. Rows with two lines count for more.
    @ViewBuilder private func rows(_ room: Int) -> some View {
        let small = family == .systemMedium
        let asks = Array(entry.waiting.prefix(small ? 1 : 2))
        let runs = Array(entry.running.prefix(max(0, (small ? (entry.warning == nil ? 2 : 1) : 4) - asks.count)))
        let used = asks.count + runs.count
        let rest = Array(entry.recent.prefix(max(0, small ? (used == 0 ? room : used == 1 ? max(0, room - 2) : 0) : room - used)))
        if used + rest.count == 0 {
            Text(entry.state == .signedOut ? "Sign in to see your chats" : "Your chats show up here").font(.footnote).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: small ? 7 : 10) {
            ForEach(asks) { WaitingRow(ask: $0) }
            ForEach(runs) { RunningRow(run: $0, entry: entry) }
            ForEach(rest) { RecentRow(chat: $0) }
        }
    }
}

// MARK: Lock Screen

struct LockContext: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    private var part: Double { entry.summary.context?.fraction ?? 0 }
    var body: some View {
        Group {
            if family == .accessoryInline {
                Label(entry.state == .signedOut ? "Open Onyx to sign in" : entry.summary.context?.used == nil ? "No context yet" : "Context \(Int((part * 100).rounded()))%" + (entry.trustworthy ? "" : " (old)"), systemImage: "circle.dashed")
            } else {
                Gauge(value: part) { Text("ctx") } currentValueLabel: { Text(entry.summary.context?.used == nil ? "–" : "\(Int((part * 100).rounded()))") }
                    .gaugeStyle(.accessoryCircular).opacity(entry.trustworthy ? 1 : 0.55)
                    .accessibilityLabel("Context").accessibilityValue("\(Int((part * 100).rounded())) percent")
            }
        }
        .containerBackground(.clear, for: .widget)
        .widgetURL(entry.summary.context?.threadId.map(OnyxRoute.chat) ?? URL(string: "onyx://home"))
    }
}

struct LockCurrent: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family

    /// Title, status and target. Without "Show what it says" nothing from the chat is written.
    private var now: (symbol: String, title: String, status: String, run: PCSummary.Running?, id: String?) {
        if entry.state == .signedOut { return ("person.crop.circle", "Onyx", "Open the app to sign in", nil, nil) }
        let show = entry.details
        if let ask = entry.waiting.first { return ("hand.raised.fill", show ? ask.title : "Onyx", show ? ask.headline ?? "Needs your approval" : "Needs your approval", nil, ask.threadId) }
        if let run = entry.running.first {
            let more = entry.running.count > 1 ? " +\(entry.running.count - 1)" : ""
            return (run.threadId.hasPrefix("image:") ? "photo" : "ellipsis", (show ? run.title : "Onyx") + more, show ? run.doing ?? "Working" : "Working", run, run.threadId)
        }
        if let last = entry.recent.first { return ("checkmark", show ? last.title : "Onyx", "Nothing is running", nil, last.threadId) }
        return ("bubble.left", "Onyx", "Nothing is running", nil, nil)
    }

    var body: some View {
        let now = now
        Group {
            if family == .accessoryInline {
                Label(now.run?.percent.map { "\(now.title) \(Int($0))%" } ?? (entry.active ? now.status : "Onyx is idle"), systemImage: now.symbol)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Image(systemName: now.symbol).font(.caption.weight(.bold))
                        Text(now.title).font(.headline).lineLimit(1)
                    }
                    .widgetAccentable()
                    Text(now.status).font(.subheadline).lineLimit(1)
                    if let warning = entry.warning { Text(warning).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
                    else if let percent = now.run?.percent { ProgressView(value: percent, total: 100) }
                    else if let since = now.run?.startedAt {
                        let start = Date(timeIntervalSince1970: since)
                        Text(timerInterval: min(start, entry.date)...start.addingTimeInterval(24 * 3600), countsDown: false).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.clear, for: .widget)
        .widgetURL(now.id.map(OnyxRoute.chat) ?? URL(string: "onyx://home"))
    }
}

struct LockStart: View {
    var speak = false
    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: speak ? "waveform" : "square.and.pencil").font(.system(size: 22, weight: .semibold)).widgetAccentable()
        }
        .containerBackground(.clear, for: .widget)
        .widgetURL(URL(string: speak ? "onyx://speak" : "onyx://new"))
        .accessibilityLabel(speak ? "Talk to Onyx" : "New chat")
    }
}
