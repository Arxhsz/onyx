// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// A long text in one of your messages: a small card that shows it and hides it again.
import SwiftUI

struct Pasted: View {
    let text: String, color: Color
    @State private var open = false
    @State private var tall: CGFloat = 340
    private static let most: CGFloat = 340  // more than this scrolls inside the card, so that Hide stays where it is

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.28)) { open.toggle() } } label: {
                HStack(spacing: 11) {
                    Image(systemName: "doc.text").font(.system(size: 16)).frame(width: 36, height: 36).background(.white.opacity(0.09), in: .rect(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pasted text").font(.subheadline.weight(.medium))
                        Text("\(text.count.formatted()) characters").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .fixedSize()
                    if open { Spacer(minLength: 12) }
                    HStack(spacing: 5) {
                        Text(open ? "Hide" : "Show").contentTransition(.opacity)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 14)
                }
                .padding(.leading, 10).padding(.trailing, 16).padding(.vertical, 10).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel(open ? "Hide pasted text" : "Show pasted text")
            if open {
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                ScrollView {
                    Text(text).font(.subheadline).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                }
                .frame(height: min(tall, Self.most)).scrollBounceBehavior(.basedOnSize)
                .transition(.opacity)
            }
        }
        .background(color, in: .rect(cornerRadius: 20)).clipShape(.rect(cornerRadius: 20))
    }
}

/// Long texts that were pasted. In the message box a short sign stands for each, inside a sent message two invisible marks go around it.
/// That way exactly what was pasted becomes a card, however long the rest is. The marks are the same on every device.
struct Pastes {
    enum Part: Equatable { case typed(String), pasted(String) }
    static let from = "\u{2062}", to = "\u{2063}"
    private static let old = 8000  // nobody types this much: messages from before the marks existed keep their card
    private var all: [(sign: String, text: String)] = []
    private var count = 0
    var known = ""  // the draft as the app itself wrote it, which is not a paste

    static func isLong(_ text: String) -> Bool {
        text.count > 300 || text.trimmingCharacters(in: .whitespacesAndNewlines).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count > 5
    }
    /// Without the marks: for titles, copies and picture descriptions.
    static func plain(_ text: String) -> String { text.replacing(from, with: "").replacing(to, with: "") }

    static func parts(_ text: String) -> [Part] {
        var out: [Part] = [], rest = Substring(text)
        func typed(_ piece: Substring) {
            let words = plain(String(piece)).trimmingCharacters(in: CharacterSet(charactersIn: " \n"))
            if !words.isEmpty { out.append(words.count > old ? .pasted(words) : .typed(words)) }
        }
        while let start = rest.range(of: from) {
            let more = rest[start.upperBound...], end = more.range(of: to)
            typed(rest[..<start.lowerBound])
            let inside = String(more[..<(end?.lowerBound ?? more.endIndex)])
            if !inside.allSatisfy(\.isWhitespace) { out.append(.pasted(inside)) }
            rest = more[(end?.upperBound ?? more.endIndex)...]
        }
        typed(rest)
        return out
    }

    /// Keeps the text and tells what to put into the message box.
    mutating func add(_ text: String) -> String {
        count = all.isEmpty ? 1 : count + 1
        let sign = "[Pasted text #\(count) \u{b7} \(text.count.formatted()) characters]"
        all.append((sign, Self.plain(text)))
        return sign
    }
    mutating func clear() { all = []; known = "" }

    /// The message as it is sent.
    func unfold(_ draft: String) -> String {
        all.reduce(draft) { text, paste in
            guard let place = text.range(of: paste.sign) else { return text }
            return text.replacingCharacters(in: place, with: Self.from + paste.text + Self.to)
        }
    }
    /// A sent message, back in the box.
    mutating func fold(_ text: String) -> String {
        var out = "", rest = Substring(text)
        while let start = rest.range(of: Self.from) {
            let more = rest[start.upperBound...], end = more.range(of: Self.to)
            out += rest[..<start.lowerBound] + add(String(more[..<(end?.lowerBound ?? more.endIndex)]))
            rest = more[(end?.upperBound ?? more.endIndex)...]
        }
        known = out + rest
        return known
    }

    /// What the box should hold after a change by hand: a long paste becomes its sign, and a sign that was only partly deleted goes as a whole.
    mutating func settle(_ before: String, _ after: String) -> String? {
        guard after != known, before != after else { return nil }
        let old = Array(before), new = Array(after)
        var head = 0, tail = 0
        while head < min(old.count, new.count), old[head] == new[head] { head += 1 }
        while tail < min(old.count, new.count) - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        var put = String(new[head..<(new.count - tail)]), from = head, to = old.count - tail, hurt = false
        for paste in all where !after.contains(paste.sign) {
            guard let place = before.range(of: paste.sign) else { continue }
            let start = before.distance(from: before.startIndex, to: place.lowerBound), end = start + paste.sign.count
            if from < end, to > start { hurt = hurt || from > start || to < end; from = min(from, start); to = max(to, end) }
        }
        let long = Self.isLong(put)
        guard hurt || long else { return nil }
        if long { put = add(put) }
        known = String(old[..<from]) + put + String(old[to...])
        return known
    }
}
