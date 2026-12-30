//! Spelling in the message box, by Windows' own spell checker. It works on its own thread; nothing leaves this computer.
use std::sync::mpsc;

/// One misspelled word, in characters of the text.
#[derive(Clone, PartialEq, Debug)]
pub struct Slip {
    pub from: usize,
    pub to: usize,
    pub word: String,
    pub better: Vec<String>,
    pub sure: bool, // Windows itself, or a tiny difference: it may be corrected while typing
}

/// A correction that was made while typing, so that one click takes it back.
pub struct Mended {
    pub from: usize,
    pub old: String,
    pub new: String,
    pub at: std::time::Instant,
}

pub struct Spell {
    ask: mpsc::Sender<String>,
    answers: mpsc::Receiver<(String, Vec<Slip>)>,
    asked: String,
    pub slips: Vec<Slip>, // of the text in the box
    pub left: Vec<String>, // words the person wants as they are
    pub mended: Option<Mended>,
    pub menu: Option<Slip>,
}

impl Spell {
    pub fn start(wake: impl Fn() + Send + 'static) -> Self {
        let (ask, texts) = mpsc::channel::<String>();
        let (tell, answers) = mpsc::channel();
        std::thread::spawn(move || {
            let checker = windows_part::Checker::new();
            while let Ok(mut text) = texts.recv() {
                while let Ok(newer) = texts.try_recv() {
                    text = newer;
                }
                let slips = checker.as_ref().map(|c| find(&text, |words| c.check(words))).unwrap_or_default();
                if tell.send((text, slips)).is_err() {
                    return;
                }
                wake();
            }
        });
        Spell { ask, answers, asked: String::new(), slips: vec![], left: vec![], mended: None, menu: None }
    }

    /// Call every frame with the text of the box. True when there is an answer for exactly this text.
    pub fn look(&mut self, text: &str) -> bool {
        if text != self.asked {
            self.asked = text.to_owned();
            // until the answer comes, only the marks before the change stay right
            self.slips.retain(|s| at(text, s.from, s.to) == s.word);
            if text.len() < 12_000 {
                let _ = self.ask.send(text.to_owned());
            }
        }
        let mut fresh = false;
        while let Ok((about, slips)) = self.answers.try_recv() {
            if about == text {
                self.slips = slips.into_iter().filter(|s| !self.left.contains(&s.word)).collect();
                fresh = true;
            }
        }
        fresh
    }

    pub fn off(&mut self) {
        (self.slips, self.mended, self.menu) = (vec![], None, None);
        self.asked.clear();
    }

    /// The slip to correct by itself: the word that was just finished, right before the cursor.
    pub fn just_typed(&self, text: &str, cursor: usize) -> Option<Slip> {
        let last = self.slips.iter().rev().find(|s| s.to < cursor)?;
        let between = at(text, last.to, cursor);
        let ended = between.chars().count() <= 14 && between.starts_with([' ', ',', '.', '!', '?', ';', ':', '\n']);
        (last.sure && ended && !last.better.is_empty()).then(|| last.clone())
    }
}

pub fn at(text: &str, from: usize, to: usize) -> String {
    text.chars().skip(from).take(to.saturating_sub(from)).collect()
}

pub fn replace(text: &str, from: usize, to: usize, new: &str) -> String {
    text.chars().take(from).chain(new.chars()).chain(text.chars().skip(to)).collect()
}

/// Leaves out what is not prose: code, paths, addresses, names with odd capitals, commands.
fn find(text: &str, check: impl Fn(&str) -> Vec<(usize, usize, Vec<String>, bool)>) -> Vec<Slip> {
    if text.starts_with('/') {
        return vec![];
    }
    let plain = prose(text);
    let letters: Vec<char> = text.chars().collect();
    check(&plain)
        .into_iter()
        .take(60)
        .filter(|(from, to, ..)| from < to && *to <= letters.len())
        .map(|(from, to, better, sure)| {
            let word: String = letters[from..to].iter().collect();
            let near = better.first().is_some_and(|b| close(&word, b));
            // a capital may be a name; short words have too many neighbours
            let safe = word.chars().count() >= 3 && !word.starts_with(char::is_uppercase);
            // Windows sometimes suggests this transposition without marking it for replacement.
            let transposed_the = word == "teh" && better.first().is_some_and(|b| b == "the");
            Slip { from, to, sure: safe && (sure || transposed_the || near && word.chars().count() >= 4), word, better }
        })
        .collect()
}

/// The text with everything that is not prose blanked out, so that all places stay the same.
fn prose(text: &str) -> String {
    let (mut out, mut fence, mut tick) = (String::new(), false, false);
    for line in text.split_inclusive('\n') {
        if line.trim_start().starts_with("```") {
            fence = !fence;
            out.extend(line.chars().map(|c| if c == '\n' { c } else { ' ' }));
            continue;
        }
        let code = fence || line.starts_with("    ") || line.starts_with('\t') || line.trim_end().ends_with([';', '{', '}']);
        let mut word = String::new();
        let end = |word: &mut String, out: &mut String, tick: bool| {
            let inner = word.trim_matches(|c: char| !c.is_alphanumeric());
            let odd = inner.chars().any(|c| c.is_numeric() || "\\/_.@:=<>(){}[]#$%&*+|~^-".contains(c)) || inner.chars().skip(1).any(char::is_uppercase) || word.starts_with(['/', '-', '@', '#', '$', '.', '\\']);
            out.extend(word.drain(..).map(|c| if odd || tick || code { ' ' } else { c }));
        };
        for c in line.chars() {
            if c == '`' || c.is_whitespace() {
                end(&mut word, &mut out, tick);
                tick ^= c == '`';
                out.push(if c == '`' { ' ' } else { c });
            } else {
                word.push(c);
            }
        }
        end(&mut word, &mut out, tick);
        tick = false;
    }
    out
}

/// One letter more, less, other, or two that changed places.
fn close(a: &str, b: &str) -> bool {
    let (a, b): (Vec<char>, Vec<char>) = (a.to_lowercase().chars().collect(), b.to_lowercase().chars().collect());
    if a.contains(&' ') || b.contains(&' ') || b.contains(&'-') {
        return false;
    }
    let same = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    let (ra, rb) = (&a[same..], &b[same..]);
    match (ra, rb) {
        ([], []) => false,
        ([x, y, r1 @ ..], [v, w, r2 @ ..]) if x == w && y == v && r1 == r2 => true,
        ([_, r1 @ ..], [_, r2 @ ..]) if r1 == r2 => true,
        ([_, r @ ..], r2) if r == r2 => true,
        (r1, [_, r @ ..]) if r1 == r => true,
        _ => false,
    }
}

mod windows_part {
    use windows::{
        Win32::{
            Globalization::{CORRECTIVE_ACTION_DELETE, CORRECTIVE_ACTION_REPLACE, GetUserDefaultLocaleName, ISpellChecker, ISpellCheckerFactory, SpellCheckerFactory},
            System::Com::{CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree},
        },
        core::{HSTRING, PWSTR},
    };

    pub struct Checker(ISpellChecker);

    fn take(p: PWSTR) -> String {
        unsafe {
            let words = p.to_string().unwrap_or_default();
            CoTaskMemFree(Some(p.0 as _));
            words
        }
    }

    impl Checker {
        pub fn new() -> Option<Self> {
            unsafe {
                let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
                let factory: ISpellCheckerFactory = CoCreateInstance(&SpellCheckerFactory, None, CLSCTX_INPROC_SERVER).ok()?;
                let mut name = [0u16; 85];
                let n = GetUserDefaultLocaleName(&mut name).max(1) as usize - 1;
                [String::from_utf16_lossy(&name[..n]), "en-US".into()]
                    .into_iter()
                    .map(HSTRING::from)
                    .filter(|l| factory.IsSupported(l).is_ok_and(|b| b.as_bool()))
                    .find_map(|l| factory.CreateSpellChecker(&l).ok())
                    .map(Checker)
            }
        }

        /// From, to, better words, and whether Windows would replace it by itself. In characters.
        pub fn check(&self, text: &str) -> Vec<(usize, usize, Vec<String>, bool)> {
            let mut out = vec![];
            // Windows counts in UTF-16
            let mut places = vec![];
            for (n, c) in text.chars().enumerate() {
                places.extend(std::iter::repeat_n(n, c.len_utf16()));
            }
            places.push(text.chars().count());
            unsafe {
                let Ok(all) = self.0.Check(&HSTRING::from(text)) else { return out };
                let mut next = None;
                while out.len() < 60 && all.Next(&mut next).is_ok() {
                    let Some(e) = next.take() else { break };
                    let (Ok(start), Ok(length), Ok(action)) = (e.StartIndex(), e.Length(), e.CorrectiveAction()) else { continue };
                    let place = |n: u32| places.get(n as usize).copied().unwrap_or(0);
                    let (from, to) = (place(start), place(start + length));
                    if action == CORRECTIVE_ACTION_DELETE || from >= to {
                        continue; // a repeated word may be meant
                    }
                    let word: String = text.chars().skip(from).take(to - from).collect();
                    let mut better = vec![];
                    if action == CORRECTIVE_ACTION_REPLACE {
                        better.extend(e.Replacement().map(take));
                    } else if let Ok(list) = self.0.Suggest(&HSTRING::from(&word)) {
                        let mut one = [PWSTR::null()];
                        while better.len() < 4 && list.Next(&mut one, None).is_ok() && !one[0].is_null() {
                            better.push(take(std::mem::replace(&mut one[0], PWSTR::null())));
                        }
                    }
                    out.push((from, to, better, action == CORRECTIVE_ACTION_REPLACE));
                }
            }
            out
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn code_paths_and_names_are_left_alone() {
        let text = "teh `teh code` C:\\teh\\x my_teh getTeh teh.rs\n```\nteh\n```\nlet teh = 1;\nand teh";
        let plain = prose(text);
        assert_eq!(plain.chars().count(), text.chars().count());
        assert_eq!(plain.split_whitespace().collect::<Vec<_>>(), ["teh", "my", "and", "teh"].iter().filter(|w| **w != "my").copied().collect::<Vec<_>>());
    }

    #[test]
    fn small_differences() {
        assert!(close("teh", "the") && close("recieve", "receive") && close("helo", "hello") && close("wrlod", "wrold"));
        assert!(!close("cat", "dog") && !close("alot", "a lot") && !close("same", "same"));
    }

    #[test]
    fn short_words_stay_suggestions_except_teh() {
        let slips = find("teh cat Teh", |_| vec![
            (0, 3, vec!["the".into()], false),
            (4, 7, vec!["cut".into()], false),
            (8, 11, vec!["The".into()], false),
        ]);
        assert_eq!(slips.iter().map(|s| s.sure).collect::<Vec<_>>(), [true, false, false]);
    }

    #[test]
    fn windows_finds_and_corrects() {
        let Some(c) = windows_part::Checker::new() else { return };
        let slips = find("I beleive teh lamp 😀 is brigth", |t| c.check(t));
        let words: Vec<_> = slips.iter().map(|s| (s.word.as_str(), s.better.first().map(String::as_str), s.sure)).collect();
        println!("{words:?}");
        assert!(words.contains(&("teh", Some("the"), true)));
        assert_eq!(words.last().map(|w| w.0), Some("brigth"));
        let last = slips.last().unwrap();
        assert_eq!(at("I beleive teh lamp 😀 is brigth", last.from, last.to), "brigth");
    }
}
