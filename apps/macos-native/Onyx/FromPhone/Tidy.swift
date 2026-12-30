// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// What models write besides plain Markdown (formulas, HTML, footnotes, source marks) becomes plain Markdown before it is read.
// tidy.rs and tidy.js do the same; change all three together.
import Foundation

enum Tidy {
    private static func pairs(_ text: String) -> [Character: Character] {
        let all = Array(text)
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: all.count - 1, by: 2).map { (all[$0], all[$0 + 1]) })
    }
    private static let signs: [String: String] = {
        let all = "alpha α beta β gamma γ delta δ epsilon ε varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ lambda λ mu μ nu ν xi ξ pi π rho ρ sigma σ tau τ upsilon υ phi φ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Phi Φ Psi Ψ Omega Ω times × cdot · div ÷ pm ± mp ∓ leq ≤ le ≤ geq ≥ ge ≥ neq ≠ ne ≠ approx ≈ equiv ≡ sim ∼ cong ≅ propto ∝ infty ∞ partial ∂ nabla ∇ sum ∑ prod ∏ int ∫ iint ∬ oint ∮ to → rightarrow → longrightarrow → leftarrow ← Rightarrow ⇒ Leftarrow ⇐ leftrightarrow ↔ Leftrightarrow ⇔ implies ⇒ iff ⇔ mapsto ↦ uparrow ↑ downarrow ↓ in ∈ notin ∉ ni ∋ subset ⊂ subseteq ⊆ supset ⊃ supseteq ⊇ cup ∪ cap ∩ setminus ∖ emptyset ∅ varnothing ∅ forall ∀ exists ∃ neg ¬ land ∧ wedge ∧ lor ∨ vee ∨ oplus ⊕ otimes ⊗ angle ∠ degree ° circ ∘ bullet • star ⋆ ast ∗ ldots … dots … cdots ⋯ vdots ⋮ prime ′ ell ℓ hbar ℏ Re ℜ Im ℑ langle ⟨ rangle ⟩ lfloor ⌊ rfloor ⌋ lceil ⌈ rceil ⌉ mid | perp ⊥ parallel ∥ therefore ∴ because ∵ checkmark ✓ ll ≪ gg ≫".split(separator: " ").map(String.init)
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: all.count - 1, by: 2).map { (all[$0], all[$0 + 1]) })
    }()
    private static let high = pairs("0⁰1¹2²3³4⁴5⁵6⁶7⁷8⁸9⁹+⁺-⁻=⁼(⁽)⁾aᵃbᵇcᶜdᵈeᵉiⁱkᵏmᵐnⁿoᵒpᵖrʳsˢtᵗuᵘvᵛwʷxˣyʸzᶻTᵀ′′∘°")
    private static let low = pairs("0₀1₁2₂3₃4₄5₅6₆7₇8₈9₉+₊-₋=₌(₍)₎aₐeₑiᵢjⱼkₖlₗmₘnₙoₒpₚrᵣsₛtₜuᵤvᵥxₓ")
    private static let bare = Set("left right big Big bigg Bigg bigl bigr Bigl Bigr displaystyle textstyle limits nolimits text mathrm mathbf mathit mathsf mathtt mathcal mathfrak boldsymbol bm operatorname textbf textit textrm boxed mbox overline bar hat vec tilde underline notag nonumber".split(separator: " ").map(String.init))
    private static let sets = ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ"]
    private static let entities = ["nbsp": " ", "ensp": " ", "emsp": " ", "lt": "\\<", "gt": "\\>", "amp": "&", "quot": "\"", "apos": "'", "mdash": "—", "ndash": "–", "hellip": "…", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "bull": "•", "middot": "·", "times": "×", "divide": "÷", "plusmn": "±", "le": "≤", "ge": "≥", "ne": "≠", "rarr": "→", "larr": "←", "euro": "€", "pound": "£", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”"]

    private static func guarded(_ words: String) -> String { words.reduce(into: "") { if "*_~`[]<".contains($1) { $0.append("\\") }; $0.append($1) } }

    private static func raise(_ words: String, _ up: Bool) -> String {
        let forms = up ? high : low, moved = words.compactMap { forms[$0] }
        if moved.count == words.count { return String(moved) }
        return (up ? "^" : "_") + (words.count < 2 ? words : "(" + words + ")")
    }

    // MARK: formulas

    private struct Formula {
        let s: [Character]
        var i = 0
        var at: Character? { i < s.count ? s[i] : nil }

        mutating func group() -> String {
            while at == " " { i += 1 }
            guard let c = at else { return "" }
            if c == "{" { i += 1; let r = run("}"); i += 1; return r }
            if c == "\\" { return command() }
            i += 1
            return String(c)
        }

        mutating func command() -> String {
            var name = ""
            i += 1
            while let c = at, c.isASCII, c.isLetter { name.append(c); i += 1 }
            if name.isEmpty {
                guard let c = at else { return "" }
                i += 1
                return c == "\\" ? "\n" : ",;: ".contains(c) ? " " : c == "!" ? "" : String(c)
            }
            func whole(_ t: String) -> String { t.count > 1 && !t.allSatisfy { $0.isLetter || $0.isNumber } ? "(" + t + ")" : t }
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac": let above = group(), below = group(); return whole(above) + "/" + whole(below)
            case "binom": let above = group(), below = group(); return "C(" + above + ", " + below + ")"
            case "sqrt":
                var root = ""
                if at == "[" { i += 1; root = Tidy.raise(run("]"), true); i += 1 }
                return root + "√" + whole(group())
            case "mathbb": let set = group(); return Tidy.sets[set] ?? set
            case "begin", "end": _ = group(); return ""
            case "quad", "qquad": return "  "
            default: return Tidy.bare.contains(name) ? "" : Tidy.signs[name] ?? name
            }
        }

        mutating func run(_ end: Character?) -> String {
            var out = ""
            while let c = at, c != end {
                switch c {
                case "\\": out += command()
                case "^", "_": i += 1; out += Tidy.raise(group(), c == "^")
                case "{": i += 1; out += run("}"); i += 1
                case "}", "&": i += 1
                default: out.append(c); i += 1
                }
            }
            return out
        }
    }

    static func formula(_ source: some StringProtocol) -> String {
        var work = Formula(s: Array(source))
        return work.run(nil).split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Whether what stands between two dollar signs is a formula and not two prices.
    private static func isFormula(_ s: String) -> Bool {
        guard let first = s.first, let last = s.last, first != " ", last != " ", !s.contains("\n") else { return false }
        if s.contains(where: { "\\^_={".contains($0) }) { return true }
        if s.count == 1 { return first.isLetter }
        return s.contains { "+-*/<>()".contains($0) } && s.allSatisfy { $0.isLetter || ($0.isASCII && $0.isNumber) || " +-*/<>().,".contains($0) }
            && !s.split { !$0.isLetter }.contains { $0.count > 1 }
    }

    // MARK: everything outside of code

    private struct Tags {
        var count = 0, first = false, links: [String] = []

        static func attribute(_ tag: String, _ name: String) -> String {
            guard let place = tag.range(of: name + "=", options: .caseInsensitive) else { return "" }
            let rest = tag[place.upperBound...]
            if let quote = rest.first, quote == "\"" || quote == "'" { return String(rest.dropFirst().prefix { $0 != quote }) }
            return String(rest.prefix { $0 != " " && $0 != ">" })
        }

        /// The Markdown for one HTML tag, or nothing when it is none that people write into text (as in `Array<String>`).
        mutating func words(_ tag: String) -> String? {
            var inner = tag.dropFirst().dropLast()
            let closing = inner.first == "/"
            if closing { inner = inner.dropFirst() }
            let name = inner.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
            if let next = inner.dropFirst(name.count).first, !" /\n".contains(next) { return nil }
            switch name.lowercased() {
            case "br": return count > 0 ? " " : "\n"
            case "hr": return "\n\n---\n\n"
            case "b", "strong", "mark": return "**"
            case "i", "em", "cite", "var", "dfn": return "*"
            case "s", "del", "strike": return "~~"
            case "code", "kbd", "samp", "tt": return "`"
            case "sup": return closing ? "" : "\u{1}"
            case "sub": return closing ? "" : "\u{2}"
            case "summary": return closing ? "**\n\n" : "\n\n**"
            case "h1", "h2", "h3", "h4", "h5", "h6": return closing ? "\n\n" : "\n\n### "
            case "li": return closing ? "" : "\n- "
            case "tr":
                defer { count = 0; if closing { first = false } }
                return !closing ? "\n|" : first ? "\n|" + String(repeating: "---|", count: count) : ""
            case "th", "td":
                if closing { count += 1 }
                return closing ? " |" : " "
            case "table": if !closing { first = true }; return "\n\n"
            case "a":
                if !closing { links.append(Self.attribute(tag, "href")); return "[" }
                return links.popLast().map { "](" + $0 + ")" }
            case "img": let alt = Self.attribute(tag, "alt"); return "[" + (alt.isEmpty ? "Picture" : alt) + "](" + Self.attribute(tag, "src") + ")"
            case "p", "div", "section", "article", "center", "details", "blockquote", "ul", "ol": return "\n\n"
            case "thead", "tbody", "tfoot", "span", "font", "u", "ins", "small", "big", "abbr", "think", "thinking", "answer": return ""
            default: return nil
            }
        }
    }

    private static func soft(_ source: String) -> String {
        guard source.contains(where: { "`$\\<&【[!=:".contains($0) }) else { return source }
        let s = Array(source)
        var out = "", i = 0, tags = Tags()
        out.reserveCapacity(source.count)
        func has(_ words: String, _ at: Int) -> Bool { let w = Array(words); return at >= 0 && at + w.count <= s.count && s[at..<at + w.count].elementsEqual(w) }
        func find(_ words: String, _ from: Int, most: Int = .max) -> Int? {
            let w = Array(words)
            var k = from
            while k + w.count <= s.count, k - from < most { if s[k] == w[0], has(words, k) { return k }; k += 1 }
            return nil
        }
        func part(_ a: Int, _ b: Int) -> String { a < b ? String(s[a..<b]) : "" }
        while i < s.count {
            let c = s[i]
            switch c {
            case "`":  // code in a line stays as it is
                var n = i
                while n < s.count, s[n] == "`" { n += 1 }
                let end = find(part(i, n), n).map { $0 + n - i } ?? n
                out += part(i, end); i = end
                continue
            case "$", "\\":
                let open = has("$$", i) ? "$$" : c == "$" ? "$" : has("\\[", i) ? "\\[" : has("\\(", i) ? "\\(" : ""
                if !open.isEmpty, let end = find(open == "\\[" ? "\\]" : open == "\\(" ? "\\)" : open, i + open.count) {
                    let inner = part(i + open.count, end), after = end + open.count
                    if open != "$" || (isFormula(inner) && !(after < s.count && s[after].isNumber)) {
                        let words = formula(inner)
                        out += open == "$$" || open == "\\[" ? "\n```math\n" + words + "\n```\n" : guarded(words.replacingOccurrences(of: "\n", with: " "))
                        i = after
                        continue
                    }
                }
                let n = c == "$" ? open.count : 2
                out += part(i, min(s.count, i + n)); i += n
                continue
            case "<":
                if has("<!--", i) { i = find("-->", i).map { $0 + 3 } ?? s.count; continue }
                if has("<http", i), let end = find(">", i, most: 600) { out += part(i, end + 1); i = end + 1; continue }
                guard let end = find(">", i, most: 600), let words = tags.words(part(i, end + 1)) else { break }
                i = end + 1
                if words == "\u{1}" || words == "\u{2}" {
                    let up = words == "\u{1}"
                    if let stop = find(up ? "</sup>" : "</sub>", i, most: 200) {
                        let moved = raise(part(i, stop), up)
                        out += guarded(moved.hasPrefix("^(") ? String(moved.dropFirst()) : moved); i = stop + 6
                    }
                } else { out += words }
                continue
            case "&":
                guard let end = find(";", i, most: 9) else { break }
                let name = part(i + 1, end)
                var sign = entities[name]
                if name.hasPrefix("#") {
                    let hex = name.dropFirst().first.map { "xX".contains($0) } ?? false
                    if let n = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), n > 31, let one = Unicode.Scalar(n) { sign = guarded(String(Character(one))) }
                }
                guard let sign else { break }
                out += sign; i = end + 1
                continue
            case "【":
                guard let end = find("】", i, most: 80), s[i..<end].contains(where: { "†:".contains($0) }) else { break }
                i = end + 1
                continue
            case "[" where has("[^", i):
                guard let end = find("]", i, most: 24), end > i + 2 else { break }
                let name = part(i + 2, end), note = has(":", end + 1) && (out.isEmpty || out.hasSuffix("\n"))
                out += name.allSatisfy { $0.isASCII && $0.isNumber } ? raise(name, true) : "(" + name + ")"
                i = end + (note ? 2 : 1)
                continue
            case "!" where has("![", i):  // a picture from the web is shown as its link
                i += 1
                continue
            case "=" where has("==", i):
                guard let end = find("==", i + 2, most: 300), end > i + 2, s[i + 2] != " ", s[end - 1] != " ", !s[(i + 2)..<end].contains(where: { "\n=".contains($0) }) else {
                    while i < s.count, s[i] == "=" { out.append("="); i += 1 }
                    continue
                }
                out += "**" + part(i + 2, end) + "**"; i = end + 2
                continue
            case "h" where (has("https://", i) || has("http://", i)) && (i == 0 || !"(<\"'[=/".contains(s[i - 1])):  // a bare address can be tapped too
                var end = i
                while end < s.count, !s[end].isWhitespace, !"<>\"'`|".contains(s[end]) { end += 1 }
                while end > i, ".,;:!?*]".contains(s[end - 1]) || (s[end - 1] == ")" && !s[i..<end].contains("(")) { end -= 1 }
                out += "<" + part(i, end) + ">"; i = end
                continue
            default: break
            }
            out.append(c); i += 1
        }
        return out
    }

    // MARK: lines

    struct Fence { let sign: Character, many: Int, words: String }

    /// When a line opens or closes a block of code.
    static func fence(_ line: String) -> Fence? {
        let bare = line.trimmingCharacters(in: .whitespaces)
        guard let sign = bare.first, sign == "`" || sign == "~" else { return nil }
        let many = bare.prefix { $0 == sign }.count, words = bare.dropFirst(many).trimmingCharacters(in: .whitespaces)
        return many >= 3 && !(sign == "`" && words.contains("`")) ? Fence(sign: sign, many: many, words: words) : nil
    }
    static func closes(_ open: Fence, _ line: String) -> Bool { fence(line).map { $0.sign == open.sign && $0.many >= open.many && $0.words.isEmpty } ?? false }

    static func tidy(_ source: String) -> String {
        var out: [String] = [], plain: [String] = [], open: Fence?
        func flush() { if !plain.isEmpty { out.append(soft(plain.joined(separator: "\n"))) }; plain = [] }
        for line in source.components(separatedBy: "\n") {
            if let now = open { out.append(line); if closes(now, line) { open = nil } }
            else if let found = fence(line) { flush(); out.append(line); open = found }
            else { plain.append(line) }
        }
        flush()
        return out.joined(separator: "\n")
    }
}
