// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Replies as native text: paragraphs, headings, lists, code, tables and quotes.
import SwiftUI
import AppKit

enum Block: Equatable {
    case paragraph(String), heading(String), quote(String), rule
    case list([(mark: String, text: String)])
    case code(language: String, text: String)
    case table([[String]])

    static func == (a: Block, b: Block) -> Bool {
        switch (a, b) {
        case let (.paragraph(x), .paragraph(y)), let (.heading(x), .heading(y)), let (.quote(x), .quote(y)): x == y
        case (.rule, .rule): true
        case let (.list(x), .list(y)): x.count == y.count && zip(x, y).allSatisfy { $0 == $1 }
        case let (.code(l, x), .code(m, y)): l == m && x == y
        case let (.table(x), .table(y)): x == y
        default: false
        }
    }

    static func parse(_ text: String) -> [Block] {
        var out: [Block] = [], paragraph: [String] = [], list: [(mark: String, text: String)] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !list.isEmpty { out.append(.list(list)) }
            paragraph = []; list = []
        }
        let lines = Tidy.tidy(text).components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i], bare = line.trimmingCharacters(in: .whitespaces)
            if let open = Tidy.fence(line) {
                flush()
                // code inside a list is moved in; that is no part of it
                let deep = line.prefix { $0 == " " }.count
                var code: [String] = []
                i += 1
                while i < lines.count, !Tidy.closes(open, lines[i]) { code.append(String(lines[i].dropFirst(min(deep, lines[i].prefix { $0 == " " }.count)))); i += 1 }
                out.append(.code(language: String(open.words.prefix { !" {,".contains($0) }), text: code.joined(separator: "\n")))
            } else if let match = bare.wholeMatch(of: /#{1,6}\s+(.*?)\s*#*/) {
                flush(); out.append(.heading(String(match.1)))
            } else if !paragraph.isEmpty, bare.wholeMatch(of: /={3,}/) != nil {
                let words = paragraph.joined(separator: " ")
                paragraph = []; flush(); out.append(.heading(words))
            } else if bare.wholeMatch(of: /([-*_])(\s*\1){2,}/) != nil {
                flush(); out.append(.rule)
            } else if let match = line.wholeMatch(of: /(\s*)(?:[-*+•]|(\d{1,4})[.)])\s+(.*)/) {
                if !paragraph.isEmpty { flush() }
                let indent = String(repeating: "    ", count: min(3, match.1.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2))
                var mark = match.2.map { "\($0)." } ?? "•", words = String(match.3)
                if let task = words.prefixMatch(of: /\[([ xX])\](?:\s+|$)/) { mark = task.1 == " " ? "☐" : "☑"; words = String(words[task.range.upperBound...]) }
                list.append((indent + mark, words))
            } else if bare.contains("|"), i + 1 < lines.count, ruled(lines[i + 1]) {
                flush()
                var rows = [cells(line)]
                i += 2
                while i < lines.count, lines[i].contains("|") {
                    let row = cells(lines[i])
                    rows.append(row + Array(repeating: "", count: max(0, rows[0].count - row.count))); i += 1
                }
                out.append(.table(rows))
                continue
            } else if bare.hasPrefix(">") {
                flush()
                var quote: [String] = []
                while i < lines.count, case let now = lines[i].trimmingCharacters(in: .whitespaces), now.hasPrefix(">") {
                    let words = String(now.drop { $0 == ">" || $0 == " " })
                    if let note = words.wholeMatch(of: /\[!(\w+)\]\s*/) { quote.append("**" + note.1.prefix(1).uppercased() + note.1.dropFirst().lowercased() + "**") }
                    else { quote.append(words.replacing(/^[-*+]\s+/, with: "• ").replacing(/^#+\s+/, with: "")) }
                    i += 1
                }
                out.append(.quote(quote.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                continue
            } else if bare.isEmpty { flush() } else {
                if !list.isEmpty, line.hasPrefix("  ") { list[list.count - 1].text += "\n" + bare; i += 1; continue }  // a point goes on in the next line
                if !list.isEmpty { flush() }
                paragraph.append(line)
            }
            i += 1
        }
        flush()
        return out
    }

    /// The cells of a table's row; a line inside code or after a backslash does not divide them.
    private static func cells(_ line: String) -> [String] {
        var bare = Substring(line.trimmingCharacters(in: .whitespaces)), out: [String] = [], cell = "", code = false, last: Character = " "
        if bare.hasPrefix("|") { bare.removeFirst() }
        for c in bare {
            if c == "|", last == "\\" { cell.removeLast(); cell.append("|") }
            else if c == "|", !code { out.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { if c == "`" { code.toggle() }; cell.append(c) }
            last = c
        }
        if !cell.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cell.trimmingCharacters(in: .whitespaces)) }
        return out
    }

    /// The line of dashes under a table's first row.
    private static func ruled(_ line: String) -> Bool { line.contains("|") && line.contains("-") && line.allSatisfy { "|-: \t".contains($0) } }
}

/// What was worked out once is kept. While a reply grows, only what follows its last finished paragraph is read again.
enum Prepared {
    private final class Box<T> { let value: T; init(_ value: T) { self.value = value } }
    nonisolated(unsafe) private static let blocks: NSCache<NSString, Box<[Block]>> = { let c = NSCache<NSString, Box<[Block]>>(); c.countLimit = 400; return c }()
    nonisolated(unsafe) private static let lines: NSCache<NSString, Box<AttributedString>> = { let c = NSCache<NSString, Box<AttributedString>>(); c.countLimit = 3000; return c }()

    static func read(_ text: String) -> [Block] {
        guard let cut = settled(text) else { return Block.parse(text) }
        let head = String(text[..<cut]), first: [Block]
        if let known = blocks.object(forKey: head as NSString) { first = known.value } else {
            first = Block.parse(head)
            blocks.setObject(Box(first), forKey: head as NSString)
        }
        return first + Block.parse(String(text[cut...]))
    }

    /// The end of the last finished paragraph, outside of code, formulas and hidden parts.
    private static func settled(_ text: String) -> String.Index? {
        var open: Tidy.Fence?, formula = false, last: String.Index?, start = text.startIndex
        while let end = text[start...].firstIndex(of: "\n") {
            let line = text[start..<end]
            if let now = open { if Tidy.closes(now, String(line)) { open = nil } }
            else if line.contains("```") || line.contains("~~~"), let found = Tidy.fence(String(line)) { open = found }
            else {
                if line.contains("$$") { formula = (line.components(separatedBy: "$$").count.isMultiple(of: 2)) != formula }
                if line.contains("\\[") { formula = true }
                if line.contains("\\]") { formula = false }
                if !formula, line.allSatisfy(\.isWhitespace) { last = text.index(after: end) }
            }
            start = text.index(after: end)
        }
        return last
    }

    static func line(_ text: String, _ make: () -> AttributedString) -> AttributedString {
        if let known = lines.object(forKey: text as NSString) { return known.value }
        let made = make()
        lines.setObject(Box(made), forKey: text as NSString)
        return made
    }
}

struct MarkdownView: View, Equatable {
    let text: String

    nonisolated static func == (a: Self, b: Self) -> Bool { a.text == b.text }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(Prepared.read(text).enumerated()), id: \.offset) { _, block in BlockView(block: block).equatable() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

struct BlockView: View, Equatable {
    let block: Block
    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block }

    var body: some View { view(block) }

    private func inline(_ text: String) -> Text { Text(Prepared.line(text) { style(text) }) }

    private func style(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in styled.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                styled[run.range].font = .system(size: 15, design: .monospaced)
                styled[run.range].backgroundColor = Color.raised
            }
            guard let link = run.link else { continue }
            if ["https", "http", "mailto"].contains(link.scheme?.lowercased()) { styled[run.range].underlineStyle = .single } else { styled[run.range].link = nil }
        }
        return styled
    }

    @ViewBuilder private func view(_ block: Block) -> some View {
        switch block {
        case .paragraph(let text): inline(text).lineSpacing(3).textSelection(.enabled)
        case .heading(let text): inline(text).font(.headline).padding(.top, 4)
        case .rule: Divider()
        case .quote(let text):
            inline(text).foregroundStyle(.secondary).padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Color.line).frame(width: 3) }
        case .list(let rows):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(row.mark).foregroundStyle(.secondary).monospacedDigit()
                        inline(row.text).lineSpacing(3).textSelection(.enabled)
                    }
                }
            }
        case let .code(language, text): CodeBlock(language: language, text: text)
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                inline(cell).fontWeight(index == 0 ? .semibold : .regular)
                            }
                        }
                        if index == 0 { Divider() }
                    }
                }
                .font(.subheadline)
                .padding(12)
            }
            .background(Color.panel, in: .rect(cornerRadius: 14))
        }
    }
}

struct CodeBlock: View {
    let language: String, text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                Spacer()
                if More.canShow(language, text) { Button("Preview") { sharedStore.more.preview(code: text, language) }.buttonStyle(.plain).foregroundStyle(.white) }
                CopyButton(text: text)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding(14)
            }
        }
        .background(Color.panel, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.line) }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            withAnimation(.snappy) { copied = true }
            Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation(.snappy) { copied = false } }
        } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square").contentTransition(.symbolEffect(.replace)).padding(4)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        .help("Copy").accessibilityLabel("Copy")
    }
}
