//! What models write besides plain Markdown (formulas, HTML, footnotes, source marks) becomes plain Markdown before it is read.
//! Markdown.swift and app.js do the same; change all three together.

const SIGNS: &str = "alpha α beta β gamma γ delta δ epsilon ε varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ lambda λ mu μ nu ν xi ξ pi π rho ρ sigma σ tau τ upsilon υ phi φ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Phi Φ Psi Ψ Omega Ω times × cdot · div ÷ pm ± mp ∓ leq ≤ le ≤ geq ≥ ge ≥ neq ≠ ne ≠ approx ≈ equiv ≡ sim ∼ cong ≅ propto ∝ infty ∞ partial ∂ nabla ∇ sum ∑ prod ∏ int ∫ iint ∬ oint ∮ to → rightarrow → longrightarrow → leftarrow ← Rightarrow ⇒ Leftarrow ⇐ leftrightarrow ↔ Leftrightarrow ⇔ implies ⇒ iff ⇔ mapsto ↦ uparrow ↑ downarrow ↓ in ∈ notin ∉ ni ∋ subset ⊂ subseteq ⊆ supset ⊃ supseteq ⊇ cup ∪ cap ∩ setminus ∖ emptyset ∅ varnothing ∅ forall ∀ exists ∃ neg ¬ land ∧ wedge ∧ lor ∨ vee ∨ oplus ⊕ otimes ⊗ angle ∠ degree ° circ ∘ bullet • star ⋆ ast ∗ ldots … dots … cdots ⋯ vdots ⋮ prime ′ ell ℓ hbar ℏ Re ℜ Im ℑ langle ⟨ rangle ⟩ lfloor ⌊ rfloor ⌋ lceil ⌈ rceil ⌉ mid | perp ⊥ parallel ∥ therefore ∴ because ∵ checkmark ✓ ll ≪ gg ≫";
const HIGH: &str = "0⁰1¹2²3³4⁴5⁵6⁶7⁷8⁸9⁹+⁺-⁻=⁼(⁽)⁾aᵃbᵇcᶜdᵈeᵉiⁱkᵏmᵐnⁿoᵒpᵖrʳsˢtᵗuᵘvᵛwʷxˣyʸzᶻTᵀ′′∘°";
const LOW: &str = "0₀1₁2₂3₃4₄5₅6₆7₇8₈9₉+₊-₋=₌(₍)₎aₐeₑiᵢjⱼkₖlₗmₘnₙoₒpₚrᵣsₛtₜuᵤvᵥxₓ";
/// Names of functions stay as they are; these only dress up what follows.
const BARE: [&str; 38] = [
    "left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "displaystyle", "textstyle", "limits", "nolimits", "text", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "mathcal", "mathfrak",
    "boldsymbol", "bm", "operatorname", "textbf", "textit", "textrm", "boxed", "mbox", "overline", "bar", "hat", "vec", "tilde", "underline", "notag", "nonumber",
];

/// Raised or lowered, if every letter has such a form; else with the sign in front.
fn raise(words: &str, high: bool) -> String {
    let forms: Vec<char> = if high { HIGH } else { LOW }.chars().collect();
    let moved: Option<String> = words.chars().map(|c| forms.chunks(2).find(|f| f[0] == c).map(|f| f[1])).collect();
    match moved {
        Some(m) => m,
        None if words.chars().count() < 2 => format!("{}{words}", if high { '^' } else { '_' }),
        None => format!("{}({words})", if high { '^' } else { '_' }),
    }
}

struct Formula {
    s: Vec<char>,
    i: usize,
}

impl Formula {
    fn at(&self) -> char {
        self.s.get(self.i).copied().unwrap_or('\0')
    }

    fn group(&mut self) -> String {
        while self.at() == ' ' {
            self.i += 1;
        }
        match self.at() {
            '\0' => String::new(),
            '{' => {
                self.i += 1;
                let r = self.run('}');
                self.i += 1;
                r
            }
            '\\' => self.command(),
            c => {
                self.i += 1;
                c.to_string()
            }
        }
    }

    fn command(&mut self) -> String {
        self.i += 1;
        let from = self.i;
        while self.at().is_ascii_alphabetic() {
            self.i += 1;
        }
        let name: String = self.s[from.min(self.s.len())..self.i.min(self.s.len())].iter().collect();
        if name.is_empty() {
            let c = self.at();
            self.i += 1;
            return match c {
                '\\' => "\n".into(),
                ',' | ';' | ':' | ' ' => " ".into(),
                '!' | '\0' => String::new(),
                c => c.to_string(),
            };
        }
        let whole = |t: String| if t.chars().count() > 1 && !t.chars().all(char::is_alphanumeric) { format!("({t})") } else { t };
        match name.as_str() {
            "frac" | "dfrac" | "tfrac" | "cfrac" => {
                let above = self.group();
                let below = self.group();
                format!("{}/{}", whole(above), whole(below))
            }
            "binom" => {
                let above = self.group();
                format!("C({above}, {})", self.group())
            }
            "sqrt" => {
                let mut root = String::new();
                if self.at() == '[' {
                    self.i += 1;
                    root = raise(&self.run(']'), true);
                    self.i += 1;
                }
                format!("{root}√{}", whole(self.group()))
            }
            "mathbb" => match self.group().as_str() {
                "R" => "ℝ".into(),
                "N" => "ℕ".into(),
                "Z" => "ℤ".into(),
                "Q" => "ℚ".into(),
                "C" => "ℂ".into(),
                "P" => "ℙ".into(),
                other => other.to_owned(),
            },
            "begin" | "end" => {
                self.group();
                String::new()
            }
            "quad" | "qquad" => "  ".into(),
            n if BARE.contains(&n) => String::new(),
            n => {
                let mut signs = SIGNS.split(' ');
                while let (Some(key), Some(sign)) = (signs.next(), signs.next()) {
                    if key == n {
                        return sign.into();
                    }
                }
                n.into()
            }
        }
    }

    fn run(&mut self, end: char) -> String {
        let mut out = String::new();
        while self.i < self.s.len() && self.at() != end {
            match self.at() {
                '\\' => out += &self.command(),
                c @ ('^' | '_') => {
                    self.i += 1;
                    let words = self.group();
                    out += &raise(&words, c == '^');
                }
                '{' => {
                    self.i += 1;
                    out += &self.run('}');
                    self.i += 1;
                }
                '}' | '&' => self.i += 1,
                c => {
                    out.push(c);
                    self.i += 1;
                }
            }
        }
        out
    }
}

pub fn formula(source: &str) -> String {
    let out = Formula { s: source.chars().collect(), i: 0 }.run('\0');
    out.lines().map(|l| l.split_whitespace().collect::<Vec<_>>().join(" ")).filter(|l| !l.is_empty()).collect::<Vec<_>>().join("\n")
}

fn guarded(words: &str) -> String {
    words.chars().flat_map(|c| if "*_~`[]<".contains(c) { vec!['\\', c] } else { vec![c] }).collect()
}

/// Whether what stands between two dollar signs is a formula and not two prices.
fn is_formula(s: &str) -> bool {
    !s.is_empty() && !s.contains('\n') && !s.starts_with(' ') && !s.ends_with(' ') && (s.contains(['\\', '^', '_', '=', '{']) || s.chars().count() == 1 && s.chars().all(char::is_alphabetic) || {
        s.chars().any(|c| "+-*/<>()".contains(c)) && s.chars().all(|c| c.is_ascii_digit() || " +-*/<>().,".contains(c) || c.is_alphabetic()) && !s.split(|c: char| !c.is_alphabetic()).any(|w| w.chars().count() > 1)
    })
}

fn attribute(tag: &str, name: &str) -> String {
    let Some(from) = tag.to_ascii_lowercase().find(&format!("{name}=")) else { return String::new() };
    let rest = &tag[from + name.len() + 1..];
    match rest.chars().next() {
        Some(q @ ('"' | '\'')) => rest[1..].split(q).next().unwrap_or_default().into(),
        _ => rest.split([' ', '>']).next().unwrap_or_default().into(),
    }
}

/// Replaces what is outside of code. `cells` counts the cells of an HTML table's first row.
fn soft(source: &str) -> String {
    let mut out = String::with_capacity(source.len());
    let (mut rest, mut cells, mut first) = (source, 0, false);
    let mut links: Vec<String> = vec![];
    while let Some(c) = rest.chars().next() {
        // code in a line stays as it is
        if c == '`' {
            let ticks = rest.chars().take_while(|c| *c == '`').count();
            if let Some(end) = rest[ticks..].find(&rest[..ticks]) {
                out += &rest[..ticks * 2 + end];
                rest = &rest[ticks * 2 + end..];
            } else {
                out += &rest[..ticks];
                rest = &rest[ticks..];
            }
            continue;
        }
        if c == '$' || rest.starts_with("\\[") || rest.starts_with("\\(") {
            let (open, close) = if rest.starts_with("$$") { ("$$", "$$") } else if c == '$' { ("$", "$") } else if rest.starts_with("\\[") { ("\\[", "\\]") } else { ("\\(", "\\)") };
            if let Some(end) = rest[open.len()..].find(close) {
                let inner = &rest[open.len()..open.len() + end];
                let after = &rest[open.len() * 2 + end..];
                if open != "$" || (is_formula(inner) && !after.starts_with(|c: char| c.is_ascii_digit())) {
                    let words = formula(inner);
                    if open == "$$" || open == "\\[" {
                        out += &format!("\n```math\n{words}\n```\n");
                    } else {
                        out += &guarded(&words.replace('\n', " "));
                    }
                    rest = after;
                    continue;
                }
            }
            if c == '$' {
                let n = open.len();
                out += &rest[..n];
                rest = &rest[n..];
                continue;
            }
        }
        if c == '\\' {
            let n = 1 + rest[1..].chars().next().map_or(0, char::len_utf8);
            out += &rest[..n];
            rest = &rest[n..];
            continue;
        }
        if c == '<' {
            if rest.starts_with("<!--") {
                match rest.find("-->") {
                    Some(end) => rest = &rest[end + 3..],
                    None => rest = "",
                }
                continue;
            }
            if let Some(end) = rest.find('>').filter(|e| *e < 600)
                && let Some(words) = tag(&rest[..=end], &mut links, &mut cells, &mut first)
            {
                if words == "\u{1}" || words == "\u{2}" {
                    let close = if words == "\u{1}" { "</sup>" } else { "</sub>" };
                    let inside = &rest[end + 1..];
                    let stop = inside.find(close).unwrap_or(0);
                    out += &guarded(&raise(&inside[..stop], words == "\u{1}")).replace("^(", "(");
                    rest = &inside[(stop + if stop > 0 { 6 } else { 0 }).min(inside.len())..];
                } else {
                    out += &words;
                    rest = &rest[end + 1..];
                }
                continue;
            }
        }
        if c == '&'
            && let Some(end) = rest.find(';').filter(|e| *e < 9)
            && let Some(sign) = entity(&rest[1..end])
        {
            out.push_str(&sign);
            rest = &rest[end + 1..];
            continue;
        }
        if c == '【'
            && let Some(end) = rest.find('】').filter(|e| rest[..*e].contains(['†', ':']))
        {
            rest = &rest[end + '】'.len_utf8()..];
            continue;
        }
        if rest.starts_with("[^")
            && let Some(end) = rest.find(']').filter(|e| *e < 24)
        {
            let name = &rest[2..end];
            let note = rest[end + 1..].starts_with(':') && (out.is_empty() || out.ends_with('\n'));
            let number = if name.chars().all(|c| c.is_ascii_digit()) { raise(name, true) } else { format!("({name})") };
            out += &number;
            rest = &rest[end + if note { 2 } else { 1 }..];
            continue;
        }
        if rest.starts_with("![") {
            rest = &rest[1..]; // a picture from the web is shown as its link
            continue;
        }
        if rest.starts_with("==")
            && let Some(end) = rest[2..].find("==").filter(|e| *e > 0 && !rest[2..2 + e].contains(['\n', '=']) && !rest[2..].starts_with(' ') && !rest[..2 + e].ends_with(' '))
        {
            out += &format!("**{}**", &rest[2..2 + end]);
            rest = &rest[4 + end..];
            continue;
        }
        out.push(c);
        rest = &rest[c.len_utf8()..];
    }
    out
}

fn entity(name: &str) -> Option<String> {
    if let Some(n) = name.strip_prefix('#') {
        let n = n.strip_prefix(['x', 'X']).map_or_else(|| n.parse().ok(), |h| u32::from_str_radix(h, 16).ok())?;
        return char::from_u32(n).filter(|c| !c.is_control()).map(|c| guarded(&c.to_string()));
    }
    Some(
        match name {
            "nbsp" | "ensp" | "emsp" => " ",
            "lt" => "\\<",
            "gt" => "\\>",
            "amp" => "&",
            "quot" => "\"",
            "apos" => "'",
            "mdash" => "—",
            "ndash" => "–",
            "hellip" => "…",
            "copy" => "©",
            "reg" => "®",
            "trade" => "™",
            "deg" => "°",
            "bull" => "•",
            "middot" => "·",
            "times" => "×",
            "divide" => "÷",
            "plusmn" => "±",
            "le" => "≤",
            "ge" => "≥",
            "ne" => "≠",
            "rarr" => "→",
            "larr" => "←",
            "euro" => "€",
            "pound" => "£",
            "lsquo" => "‘",
            "rsquo" => "’",
            "ldquo" => "“",
            "rdquo" => "”",
            _ => return None,
        }
        .into(),
    )
}

/// The Markdown for one HTML tag, or nothing when it is none that people write into text (as in `Vec<String>`).
fn tag(tag: &str, links: &mut Vec<String>, cells: &mut usize, first: &mut bool) -> Option<String> {
    let inner = tag.trim_start_matches('<').trim_end_matches('>');
    let closing = inner.starts_with('/');
    let name: String = inner.trim_start_matches('/').chars().take_while(char::is_ascii_alphanumeric).collect::<String>().to_ascii_lowercase();
    let after = inner.trim_start_matches('/').get(name.len()..)?;
    if !(after.is_empty() || after.starts_with([' ', '/', '\n'])) {
        return None;
    }
    Some(match (name.as_str(), closing) {
        ("br", _) => if *cells > 0 { " " } else { "\n" }.into(),
        ("hr", _) => "\n\n---\n\n".into(),
        ("b" | "strong" | "mark", _) => "**".into(),
        ("i" | "em" | "cite" | "var" | "dfn", _) => "*".into(),
        ("s" | "del" | "strike", _) => "~~".into(),
        ("code" | "kbd" | "samp" | "tt", _) => "`".into(),
        ("sup", false) => "\u{1}".into(),
        ("sub", false) => "\u{2}".into(),
        ("summary", false) => "\n\n**".into(),
        ("summary", true) => "**\n\n".into(),
        ("h1" | "h2" | "h3" | "h4" | "h5" | "h6", false) => "\n\n### ".into(),
        ("li", false) => "\n- ".into(),
        ("tr", false) => {
            *cells = 0;
            "\n|".into()
        }
        ("th" | "td", true) => {
            *cells += 1;
            " |".into()
        }
        ("th" | "td", false) => " ".into(),
        ("tr", true) => {
            let line = if *first { format!("\n|{}", "---|".repeat(*cells)) } else { String::new() };
            (*first, *cells) = (false, 0);
            line
        }
        ("table", false) => {
            *first = true;
            "\n\n".into()
        }
        ("a", false) => {
            links.push(attribute(tag, "href"));
            "[".into()
        }
        ("a", true) => format!("]({})", links.pop()?),
        ("img", _) => {
            let words = attribute(tag, "alt");
            format!("[{}]({})", if words.is_empty() { "Picture" } else { &words }, attribute(tag, "src"))
        }
        ("p" | "div" | "section" | "article" | "center" | "details" | "blockquote" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "table" | "ul" | "ol", _) => "\n\n".into(),
        ("li" | "sup" | "sub" | "thead" | "tbody" | "tfoot" | "span" | "font" | "u" | "ins" | "small" | "big" | "abbr" | "think" | "thinking" | "answer", _) => String::new(),
        _ => return None,
    })
}

/// (sign, how many, words after it) when a line opens or closes a block of code.
pub fn fence(line: &str) -> Option<(char, usize, &str)> {
    let bare = line.trim();
    let sign = bare.chars().next().filter(|c| "`~".contains(*c))?;
    let many = bare.chars().take_while(|c| *c == sign).count();
    let words = bare[many..].trim();
    (many >= 3 && !(sign == '`' && words.contains('`'))).then_some((sign, many, words))
}

pub fn tidy(source: &str) -> String {
    let (mut out, mut open, mut plain) = (String::with_capacity(source.len() + 16), None::<(char, usize)>, String::new());
    for line in source.split_inclusive('\n') {
        match (open, fence(line)) {
            (None, Some((sign, many, _))) => {
                out += &soft(&std::mem::take(&mut plain));
                out += line;
                open = Some((sign, many));
            }
            (Some((sign, many)), found) => {
                out += line;
                if found.is_some_and(|f| f.0 == sign && f.1 >= many && f.2.is_empty()) {
                    open = None;
                }
            }
            (None, None) => plain += line,
        }
    }
    out + &soft(&plain)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn odd_text_becomes_plain_markdown() {
        for (from, to) in [
            (r"so \(x^2 + y_1 \leq \frac{a+b}{2}\) holds", "so x² + y₁ ≤ (a+b)/2 holds"),
            ("costs $5 and $10 today", "costs $5 and $10 today"),
            ("take $x$ and $\\sqrt{n}$", "take x and √n"),
            ("a<br>b <b>c</b> &amp; Vec<String>", "a\nb **c** & Vec<String>"),
            ("H<sub>2</sub>O, 10<sup>6</sup>", "H₂O, 10⁶"),
            ("said【4†source】. Note[^1]", "said. Note¹"),
            ("`a<br>$x$` stays", "`a<br>$x$` stays"),
            ("```\n<b>$x$</b>\n```\n<b>y</b>", "```\n<b>$x$</b>\n```\n**y**"),
            ("<a href=\"https://a.de/x\">here</a>", "[here](https://a.de/x)"),
            ("if a < b and c > d", "if a < b and c > d"),
            ("==new== but a == b == c", "**new** but a == b == c"),
        ] {
            assert_eq!(tidy(from), to);
        }
        assert_eq!(tidy("$$\n\\int_0^1 x\\,dx = \\frac{1}{2}\n$$"), "\n```math\n∫₀¹ x dx = 1/2\n```\n");
        assert_eq!(tidy("<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>").trim(), "| A | B |\n|---|---|\n| 1 | 2 |");
        for cut in ["$", "\\", "<", "<b", "`", "$$ \\frac{", "\\(\\", "[^", "&", "【", "<sup>", "\\[ x^", "==", "ä<", "$$é"] {
            tidy(cut); // while a reply is still coming in
        }
    }
}
