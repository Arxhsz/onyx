//! Long texts that were pasted. In the message box a short sign stands for each, inside a sent message two invisible marks go around it.
//! That way exactly what was pasted becomes a card, however long the rest is. The marks are the same on every device.
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

const FROM: char = '\u{2062}';
const TO: char = '\u{2063}';
/// Nobody types this much: messages from before the marks existed keep their card.
const OLD: usize = 8000;

pub fn is_long(text: &str) -> bool {
    text.chars().nth(300).is_some() || text.trim().lines().nth(5).is_some()
}

/// Without the marks: for titles, copies and picture descriptions.
pub fn plain(text: &str) -> String {
    text.replace([FROM, TO], "")
}

#[derive(Debug, PartialEq)]
pub enum Part<'a> {
    Typed(&'a str),
    Pasted(&'a str),
}

pub fn parts(text: &str) -> Vec<Part<'_>> {
    let mut out = Vec::new();
    let typed = |out: &mut Vec<_>, t| {
        let t = str::trim_matches(t, ['\n', ' ', TO]);
        if !t.is_empty() {
            out.push(if t.chars().nth(OLD).is_some() { Part::Pasted(t) } else { Part::Typed(t) });
        }
    };
    let mut rest = text;
    while let Some((before, more)) = rest.split_once(FROM) {
        let (inside, after) = more.split_once(TO).unwrap_or((more, ""));
        typed(&mut out, before);
        if !inside.trim().is_empty() {
            out.push(Part::Pasted(inside));
        }
        rest = after;
    }
    typed(&mut out, rest);
    out
}

#[derive(Default)]
pub struct Pastes {
    all: Vec<(String, String)>, // sign, text
    seen: String,               // the draft as it was before the last key
}

static COUNT: AtomicUsize = AtomicUsize::new(0);

impl Pastes {
    /// Keeps the text and tells what to put into the message box.
    pub fn add(&mut self, text: String) -> String {
        let n = if self.all.is_empty() { 1 } else { COUNT.load(Relaxed) + 1 };
        COUNT.store(n, Relaxed);
        let sign = format!("[Pasted text #{n} \u{b7} {} characters]", crate::panels::number(text.chars().count() as u64));
        self.all.push((sign.clone(), plain(&text)));
        sign
    }
    pub fn clear(&mut self) {
        self.all.clear();
        self.seen.clear();
    }
    /// The message as it is sent.
    pub fn unfold(&self, draft: &str) -> String {
        self.all.iter().fold(draft.to_owned(), |t, (sign, text)| t.replacen(sign, &format!("{FROM}{text}{TO}"), 1))
    }
    /// A sent message, back in the box.
    pub fn fold(&mut self, text: &str) -> String {
        let (mut out, mut rest) = (String::new(), text);
        while let Some((before, more)) = rest.split_once(FROM) {
            let (inside, after) = more.split_once(TO).unwrap_or((more, ""));
            out += before;
            out += &self.add(inside.to_owned());
            rest = after;
        }
        out + rest
    }
    /// Where the signs stand, in characters.
    pub fn places(&self, draft: &str) -> Vec<(usize, usize)> {
        self.all.iter().filter_map(|(sign, _)| draft.find(sign.as_str()).map(|at| { let from = draft[..at].chars().count(); (from, from + sign.chars().count()) })).collect()
    }
    /// A sign that was only partly deleted goes as a whole. Returns the draft and the cursor when something had to be changed.
    pub fn mend(&mut self, draft: &str) -> Option<(String, usize)> {
        if self.all.is_empty() || self.seen == draft {
            return None;
        }
        let old: Vec<char> = std::mem::replace(&mut self.seen, draft.to_owned()).chars().collect();
        let new: Vec<char> = draft.chars().collect();
        let head = old.iter().zip(&new).take_while(|(a, b)| a == b).count();
        let tail = old[head..].iter().rev().zip(new[head..].iter().rev()).take_while(|(a, b)| a == b).count();
        let (mut from, mut to) = (head, old.len() - tail); // what was replaced in the old text
        let put: String = new[head..new.len() - tail].iter().collect();
        let mut hurt = false;
        for (a, b) in self.places(&old.iter().collect::<String>()) {
            if from < b && to > a && !draft.contains(&old[a..b].iter().collect::<String>()) {
                hurt |= from > a || to < b;
                (from, to) = (from.min(a), to.max(b));
            }
        }
        if !hurt {
            return None;
        }
        let start: String = old[..from].iter().collect::<String>() + &put;
        let at = start.chars().count();
        self.seen = start + &old[to..].iter().collect::<String>();
        Some((self.seen.clone(), at))
    }
}
