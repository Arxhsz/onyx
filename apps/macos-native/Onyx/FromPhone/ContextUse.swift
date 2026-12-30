// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// What fills the model's context, part by part.
import SwiftUI

struct ContextUse: Decodable, Equatable {
    struct Part: Decodable, Equatable, Identifiable { let id: String, name: String, tokens: Int }
    let window: Int, used: Int
    let compactsAt: Int?
    let parts: [Part]

    var free: Int { max(0, window - used) }
    func share(_ tokens: Int) -> Double { window > 0 ? min(1, max(0, Double(tokens) / Double(window))) : 0 }
}

struct ContextCard: View {
    let use: ContextUse

    private static let colors: [String: UInt32] = ["system": 0x98989F, "tools": 0x3B9DFF, "files": 0x35D07F, "user": 0xF4F4F4,
                                                   "replies": 0xA78BFA, "results": 0xF5B83D, "images": 0xF783C6, "summary": 0x4FD1C5]
    private static let spare: [UInt32] = [0xFF8A5C, 0xB6D94C, 0x7C8CFF, 0xC08457]
    private static let empty = Color(hex: 0x5C5C60)

    /// A part this version has not heard of still gets a color of its own.
    private func color(_ part: ContextUse.Part) -> Color {
        if let known = Self.colors[part.id] { return Color(hex: known) }
        let strangers = use.parts.filter { Self.colors[$0.id] == nil }.map(\.id)
        return Color(hex: Self.spare[(strangers.firstIndex(of: part.id) ?? 0) % Self.spare.count])
    }

    private var shown: [ContextUse.Part] { use.parts.filter { $0.tokens > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Context").font(.headline)
                Spacer()
                Text(use.used.formatted() + " / " + use.window.formatted(.number.notation(.compactName)) + " · " + percent(use.used))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).contentTransition(.numericText())
            }
            bar
            VStack(spacing: 9) {
                ForEach(shown) { row($0.name, $0.tokens, color($0)) }
                row("Free space", use.free, Self.empty)
            }
            Text(left).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 16))
        .animation(.smooth, value: use)
    }

    private var bar: some View {
        GeometryReader { space in
            let gaps = CGFloat(shown.count) * 2
            HStack(spacing: 2) {
                ForEach(shown) { part in color(part).frame(width: max(2, (space.size.width - gaps) * use.share(part.tokens))) }
                Self.empty
            }
        }
        .frame(height: 12)
        .clipShape(.capsule)
        .overlay(alignment: .leading) {
            if let limit = use.compactsAt, limit > use.used, limit < use.window {
                GeometryReader { space in Rectangle().fill(.white.opacity(0.8)).frame(width: 1.5).offset(x: space.size.width * use.share(limit)) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Context \(percent(use.used)) full")
    }

    private func row(_ name: String, _ tokens: Int, _ color: Color) -> some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 11, height: 11)
            Text(name)
            Spacer()
            Text(tokens.formatted()).foregroundStyle(.secondary).contentTransition(.numericText())
            Text(percent(tokens)).frame(width: 52, alignment: .trailing).contentTransition(.numericText())
        }
        .font(.subheadline).monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func percent(_ tokens: Int) -> String {
        let share = use.share(tokens)
        return tokens > 0 && share < 0.001 ? "<0.1%" : share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)))
    }

    private var left: String {
        guard let limit = use.compactsAt else { return "\(use.free.formatted()) tokens left until it is full." }
        let rest = limit - use.used
        return rest > 0 ? "\(rest.formatted()) tokens left until older messages are summarized." : "Older messages are summarized with the next message."
    }
}