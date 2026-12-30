//! Onyx Reflex: understands simple commands while they are still being spoken, without a language model.
//!
//! Speech arrives as "words so far", again and again, and earlier words can still change. Every time, the whole
//! text is read anew into steps and compared with what was already done. That is why nothing is done twice, and why
//! a changed word changes course. Only commands that are clear AND harmless run early. This file has no side effects.

#[derive(Clone, Debug, PartialEq)]
pub enum Command {
    /// An app: shows its window, or starts it. `nth` counts up with "no, the other one".
    Open { name: String, nth: usize },
    Switch { name: String, nth: usize },
    Folder(String),
    Browse(String),
    Search(String),
    Scroll { down: bool, amount: u8 }, // 1 a little, 2 usual, 3 a lot, 9 to the end
    Back,
    Forward,
    Reload,
    NewTab,
    NextTab,
    PreviousTab,
    CloseTab,
    CloseWindow,
    Media(&'static str), // play, pause, next, previous
    Volume(i8),          // steps up or down
    VolumeTo(u8),
    Mute(bool),
    Window(&'static str), // minimize, maximize, restore, left, right, desktop
    Click { name: String, nth: usize },
    Type(String),
    Key(&'static str),
    Zoom(i8), // 1 in, -1 out, 0 usual size
    /// Keys together, such as "ctrl+t". `main` is the key for shortcuts: Ctrl here, Command on a Mac.
    Keys(String),
    /// Moves the mouse to a control, to show where it is. Nothing is pressed.
    Point { name: String, nth: usize },
    Nothing, // "never mind"
}

impl Command {
    /// What was done, for the AI that goes on from there.
    pub fn words(&self) -> String {
        match self {
            Command::Open { name, .. } => format!("opened {name}"),
            Command::Switch { name, .. } => format!("switched to {name}"),
            Command::Folder(name) => format!("opened the folder {name}"),
            Command::Browse(to) => format!("opened {to} in the browser"),
            Command::Search(what) => format!("searched the web for {what}"),
            Command::Type(what) => format!("typed \"{what}\""),
            Command::Click { name, .. } => format!("clicked {name}"),
            Command::Point { name, .. } => format!("pointed at {name}"),
            Command::Keys(keys) => format!("pressed {keys}"),
            Command::Key(key) => format!("pressed {key}"),
            Command::Media(what) => format!("media: {what}"),
            Command::Window(what) => format!("window: {what}"),
            Command::Scroll { down, .. } => format!("scrolled {}", if *down { "down" } else { "up" }),
            Command::Mute(on) => if *on { "muted the sound" } else { "switched the sound on" }.into(),
            Command::VolumeTo(to) => format!("set the volume to {to}"),
            Command::Volume(by) => format!("turned the volume {}", if *by > 0 { "up" } else { "down" }),
            other => format!("{other:?}").to_lowercase(),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Phase {
    Partial, // words are still coming
    Pause,   // no new word for about half a second
    Final,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    Do(Command),
    Change { undo: Command, with: Command },
    Undo(Command),
    /// Runs only after the person confirmed it.
    Confirm(Command),
    /// For the language model: everything that was said and what was already done. `careful`: it must confirm first.
    Model { text: String, did: Vec<Command>, careful: bool },
    Stop,
}

#[derive(Clone, Debug, Default)]
pub struct Control {
    pub name: String,
    /// Tabs, tree and list items only select something, so they may be chosen early.
    pub harmless: bool,
}

/// What is on the device right now. Filled in the background, so matching never waits for it.
#[derive(Clone, Debug, Default)]
pub struct Scene {
    pub apps: Vec<String>,
    pub windows: Vec<String>,
    pub controls: Vec<Control>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum When {
    Now,
    Pause,
    End,
}

struct Step {
    command: Command,
    when: When,
    risky: bool,
}

#[derive(Default)]
pub struct Matcher {
    done: Vec<Command>,
    swaps: usize,
    from: usize, // words before this were ended by "stop"
    stopped: bool,
    last: Option<Command>, // of the time before, for "again"
}

const POLITE: [&str; 17] = ["please", "um", "uh", "hey", "ok", "okay", "now", "just", "so", "onyx", "alright", "well", "quickly", "also", "and", "then", "next"];
const VERBS: [&str; 38] = [
    "open", "launch", "start", "switch", "go", "scroll", "new", "search", "google", "play", "pause", "resume", "skip", "volume", "turn", "mute", "unmute", "minimize",
    "maximize", "restore", "snap", "show", "click", "press", "tap", "type", "write", "close", "reload", "refresh", "stop", "previous", "louder", "quieter", "set", "back", "zoom", "paste",
];
const RISKY: [&str; 34] = [
    "send", "post", "buy", "purchase", "order", "pay", "checkout", "delete", "remove", "erase", "submit", "publish", "tweet", "reply", "share", "uninstall", "format", "transfer",
    "confirm", "donate", "subscribe", "unsubscribe", "book", "bid", "sell", "trash", "discard", "empty", "accept", "agree", "allow", "install", "shutdown", "restart",
];
const VENDORS: [&str; 5] = ["google", "microsoft", "adobe", "mozilla", "apple"];
const ALIASES: [(&str, &str); 8] = [
    ("vs code", "visual studio code"),
    ("vscode", "visual studio code"),
    ("explorer", "file explorer"),
    ("files", "file explorer"),
    ("my files", "file explorer"),
    ("cmd", "command prompt"),
    ("the terminal", "terminal"),
    ("the calculator", "calculator"),
];
const SITES: [(&str, &str); 12] = [
    ("youtube", "youtube.com"), ("google", "google.com"), ("gmail", "mail.google.com"), ("github", "github.com"), ("reddit", "reddit.com"), ("wikipedia", "wikipedia.org"),
    ("netflix", "netflix.com"), ("twitter", "x.com"), ("amazon", "amazon.com"), ("twitch", "twitch.tv"), ("google maps", "maps.google.com"), ("chatgpt", "chatgpt.com"),
];
const FOLDERS: [&str; 6] = ["downloads", "documents", "desktop", "pictures", "music", "videos"];

fn plain(word: &str) -> String {
    let w: String = word.to_lowercase().chars().filter(|c| c.is_alphanumeric() || *c == '.').collect();
    w.trim_matches('.').to_owned()
}

pub fn normal(text: &str) -> String {
    text.split(|c: char| c.is_whitespace() || "-_/|:,()".contains(c)).map(plain).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ")
}

pub fn risky(text: &str) -> bool {
    normal(text).split(' ').any(|w| RISKY.contains(&w))
}

fn has_words(all: &str, part: &str) -> bool {
    format!(" {all} ").contains(&format!(" {part} "))
}

fn number(words: &[&str]) -> Option<(u8, usize)> {
    let first = words.first()?;
    if let Ok(n) = first.parse::<u8>() {
        return (n <= 100).then_some((n, 1));
    }
    let tens = ["zero", "ten", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred"];
    let n = tens.iter().position(|t| t == first)? as u8 * 10;
    let five = words.get(1) == Some(&"five") && (20..100).contains(&n);
    Some((n + if five { 5 } else { 0 }, 1 + five as usize))
}

struct Reader<'a> {
    words: &'a [&'a str],
    raw: &'a [&'a str],
    scene: &'a Scene,
    last: Option<&'a Command>,
}

/// Can be done once more without a thought.
fn repeatable(c: &Command) -> bool {
    use Command::*;
    matches!(c, Scroll { .. } | Back | Forward | Reload | NewTab | NextTab | PreviousTab | Media("next" | "previous") | Volume(_) | Zoom(1 | -1))
        || matches!(c, Keys(k) if ["tab", "space", "up", "down", "left", "right", "pageup", "pagedown", "main+z", "main+y"].contains(&k.as_str()))
}

type One = (Command, When, usize, bool);

impl Reader<'_> {
    /// The length of the first pattern the words at `at` start with.
    fn any(&self, at: usize, patterns: &[&str]) -> Option<usize> {
        patterns.iter().filter_map(|p| {
            let want: Vec<&str> = p.split(' ').collect();
            self.words[at..].starts_with(&want).then_some(want.len())
        }).max()
    }

    fn correction(&self, at: usize) -> Option<usize> {
        self.any(at, &["no", "no no", "no wait", "wait", "wait no", "actually", "sorry", "i mean", "no i mean", "not that", "no not that", "not that one", "no not that one", "oops"])
    }

    /// Something new begins here, so the words before it are complete.
    fn begins(&self, at: usize) -> bool {
        match self.words.get(at) {
            None => false,
            Some(w) if VERBS.contains(w) || RISKY.contains(w) => true,
            Some(&("and" | "then" | "also" | "please" | "now")) => at + 1 == self.words.len() || self.begins(at + 1),
            _ => self.correction(at).or_else(|| self.any(at, &["never mind", "nevermind", "cancel that", "undo that", "undo it", "again", "one more time", "do it again", "once more"])).is_some(),
        }
    }

    fn apps(&self, heard: &str) -> (Option<String>, bool) {
        let heard = ALIASES.iter().find(|a| a.0 == heard).map_or(heard, |a| a.1);
        let names: Vec<(String, String, &String)> = self.scene.apps.iter().map(|a| {
            let full = normal(a);
            let short = full.split_once(' ').filter(|(v, _)| VENDORS.contains(v)).map_or(full.clone(), |(_, rest)| rest.to_owned());
            (full, short, a)
        }).collect();
        let exact = names.iter().find(|n| n.0 == heard).or_else(|| names.iter().find(|n| n.1 == heard));
        // more words, or the rest of this word, could still turn it into another app
        let longer = |n: &(String, String, &String)| n.0 != heard && n.1 != heard && (n.0.starts_with(heard) || n.1.starts_with(heard));
        if let Some(found) = exact {
            return (Some(found.2.clone()), !names.iter().any(longer));
        }
        let mut holding = names.iter().filter(|n| heard.len() > 2 && has_words(&n.0, heard));
        match (holding.next(), holding.next()) {
            (Some(only), None) => (Some(only.2.clone()), false),
            _ => (None, false),
        }
    }

    /// The longest run of words from `at` for which `find` knows something, how sure it is, and where it ends.
    fn named<T>(&self, at: usize, find: impl Fn(&str) -> Option<(T, bool)>) -> Option<(T, When, usize)> {
        let start = at + self.any(at, &["the", "my", "a", "up"]).unwrap_or(0);
        for from in [at, start] {
            for end in (from + 1..=self.words.len().min(from + 7)).rev() {
                let Some((what, sure)) = find(&self.words[from..end].join(" ")) else { continue };
                let end = end + self.any(end, &["app", "window", "program", "for me", "website", "please"]).unwrap_or(0);
                if end == self.words.len() {
                    return Some((what, if sure { When::Now } else { When::Pause }, end));
                }
                return self.begins(end).then_some((what, When::Now, end)); // otherwise it means something else
            }
            if from == start {
                break;
            }
        }
        None
    }

    fn target(&self, at: usize) -> Option<One> {
        if let Some(n) = self.any(at, &["a new tab", "new tab", "another tab"]) {
            return Some((Command::NewTab, When::Now, at + n, false));
        }
        if let Some((name, when, end)) = self.named(at, |w| {
            let (app, sure) = self.apps(w);
            app.map(|a| (a, sure))
        }) {
            return Some((Command::Open { name, nth: 0 }, when, end, false));
        }
        let start = at + self.any(at, &["the", "my"]).unwrap_or(0);
        if let Some(f) = self.words.get(start).filter(|w| FOLDERS.contains(w)) {
            let end = start + 1 + self.any(start + 1, &["folder"]).unwrap_or(0);
            if end == self.words.len() || self.begins(end) {
                let when = if end > start + 1 { When::Now } else { When::Pause };
                return Some((Command::Folder(f.to_string()), when, end, false));
            }
        }
        self.site(at)
    }

    fn site(&self, at: usize) -> Option<One> {
        let (url, when, end) = self.named(at, |w| {
            let known = SITES.iter().find(|s| s.0 == w).map(|s| (format!("https://{}", s.1), false));
            known.or_else(|| {
                let w = w.replace(" dot ", ".");
                let (host, tail) = w.rsplit_once('.')?;
                let good = !w.contains(' ') && !host.is_empty() && (2..=6).contains(&tail.len()) && tail.chars().all(|c| c.is_ascii_alphabetic());
                good.then(|| (format!("https://{w}"), false))
            })
        })?;
        Some((Command::Browse(url), when.max_pause(), end, false))
    }

    /// Free text runs to the end, or to "and then" with another command.
    fn text(&self, at: usize) -> Option<(String, usize)> {
        let end = (at..self.words.len()).find(|&k| self.any(k, &["and then"]).is_some() && k + 2 < self.words.len() && self.begins(k + 2)).unwrap_or(self.words.len());
        (end > at).then(|| (self.raw[at..end].join(" "), end))
    }

    /// "control t", "ctrl+shift+t", "page down". Keys that can send, close or delete something are confirmed.
    fn keys(&self, at: usize) -> Option<(String, usize, bool)> {
        let raw = self.raw.get(at)?.to_lowercase();
        // written together, the signs between the keys are only in the raw words
        let (parts, end): (Vec<String>, usize) = if raw.contains('+') && raw.len() > 2 {
            (raw.split('+').map(plain).collect(), at + 1)
        } else {
            let mut end = at;
            while end < self.words.len() && end < at + 5 && (end == at || !self.begins(end)) {
                end += 1;
            }
            (self.words[at..end].iter().map(|w| w.to_string()).collect(), end)
        };
        let (mut holds, mut key, mut n) = (Vec::new(), None, 0);
        while n < parts.len() {
            match (parts[n].as_str(), parts.get(n + 1).map(String::as_str)) {
                ("control" | "ctrl" | "command" | "cmd", _) => holds.push("main"),
                ("shift", _) => holds.push("shift"),
                ("alt" | "option", _) => holds.push("alt"),
                ("page", Some("up")) => (key, n) = (Some("pageup".to_owned()), n + 1),
                ("page", Some("down")) => (key, n) = (Some("pagedown".to_owned()), n + 1),
                ("plus" | "key" | "the" | "arrow", _) => {}
                (k @ ("up" | "down" | "left" | "right" | "space" | "tab" | "enter" | "escape" | "home" | "end" | "backspace" | "delete"), _) if key.is_none() => key = Some(k.to_owned()),
                (k, _) if key.is_none() && !holds.is_empty() && k.len() == 1 && k.as_bytes()[0].is_ascii_alphanumeric() => key = Some(k.to_owned()),
                _ => return None,
            }
            n += 1;
        }
        let key = key?;
        if holds.is_empty() && ["enter", "escape", "tab"].contains(&key.as_str()) {
            return None; // these have their own rule
        }
        holds.sort_by_key(|h| ["main", "alt", "shift"].iter().position(|x| x == h));
        holds.dedup();
        let calm = match holds.as_slice() {
            [] => !["enter", "delete", "backspace"].contains(&key.as_str()),
            ["main"] => "tnflacvzyrs0123456789".contains(key.as_str()) || ["home", "end", "left", "right"].contains(&key.as_str()),
            ["shift"] => ["tab", "left", "right", "up", "down"].contains(&key.as_str()),
            ["main", "shift"] => ["t", "z", "tab"].contains(&key.as_str()),
            _ => false,
        };
        holds.push(&key);
        Some((holds.join("+"), end, !calm))
    }

    /// "again", "a little more": what was done last, now or the time before.
    fn more(&self, at: usize, last: &Command) -> Option<(Command, usize)> {
        let whole = |n: usize| at + n == self.words.len() || self.begins(at + n);
        if let Some(n) = self.any(at, &["again", "one more time", "do it again", "do that again", "once more"]).filter(|n| whole(*n)) {
            return repeatable(last).then(|| (last.clone(), n));
        }
        let n = self.any(at, &["more", "a little more", "a bit more", "keep going", "keep scrolling", "further", "a lot more", "even more"]).filter(|n| whole(*n))?;
        let command = match last {
            Command::Scroll { down, .. } => Command::Scroll { down: *down, amount: if self.any(at, &["a little more", "a bit more"]).is_some() { 1 } else if self.any(at, &["a lot more"]).is_some() { 3 } else { 2 } },
            Command::Volume(_) | Command::Zoom(1 | -1) => last.clone(),
            _ => return None,
        };
        Some((command, n))
    }

    fn click(&self, at: usize) -> Option<One> {
        let start = at + self.any(at, &["on the", "on", "the"]).unwrap_or(0);
        let full = |w: &str| {
            let w = w.trim_end_matches(" button").trim_end_matches(" tab").trim_end_matches(" link");
            let names: Vec<String> = self.scene.controls.iter().map(|c| normal(&c.name)).collect();
            let place = names.iter().position(|n| n == w).or_else(|| {
                let mut near = names.iter().enumerate().filter(|(_, n)| has_words(n, w));
                near.next().filter(|_| near.next().is_none()).map(|(i, _)| i)
            })?;
            let sure = names[place] == w && !names.iter().any(|n| n != w && n.starts_with(w));
            Some(((self.scene.controls[place].name.clone(), self.scene.controls[place].harmless), sure))
        };
        let ((name, harmless), when, end) = self.named(start, full)?;
        let danger = risky(&name) || risky(&self.words[start..end].join(" "));
        let when = if danger || !harmless { When::End } else { when };
        Some((Command::Click { name, nth: 0 }, when, end, danger))
    }

    fn one(&self, at: usize) -> Option<One> {
        use Command::*;
        let w = self.words;
        // complete as soon as it is heard, or only when nothing follows that would give it another meaning
        let fixed = |command: Command, n: usize| Some((command, When::Now, at + n, false));
        let alone = |command: Command, n: usize| {
            let end = at + n;
            (end == w.len() || self.begins(end)).then_some((command, When::Pause, end, false))
        };
        if let Some(n) = self.any(at, &["scroll down", "scroll up"]) {
            let down = w[at + 1] == "down";
            let more = at + n;
            if let Some(k) = self.any(more, &["to the bottom", "to the top", "to the end", "all the way", "all the way to the bottom", "all the way to the top"]) {
                return fixed(Scroll { down, amount: 9 }, n + k);
            }
            if let Some(k) = self.any(more, &["a little", "a bit", "a little bit", "slightly", "a little more", "a bit more"]) {
                return fixed(Scroll { down, amount: 1 }, n + k);
            }
            if let Some(k) = self.any(more, &["a lot", "more", "further", "a lot more"]) {
                return fixed(Scroll { down, amount: 3 }, n + k);
            }
            return fixed(Scroll { down, amount: 2 }, n);
        }
        if let Some(n) = self.any(at, &["scroll to the bottom", "go to the bottom", "scroll to the end"]) {
            return fixed(Scroll { down: true, amount: 9 }, n);
        }
        if let Some(n) = self.any(at, &["scroll to the top", "go to the top", "scroll back up", "back to the top"]) {
            return fixed(Scroll { down: false, amount: 9 }, n);
        }
        if let Some(n) = self.any(at, &["go back a page", "go back one page", "go back to the previous page", "go back to the last page", "previous page"]) {
            return fixed(Back, n);
        }
        if let Some(n) = self.any(at, &["go forward", "go forward a page"]) {
            return fixed(Forward, n);
        }
        if let Some(n) = self.any(at, &["reload the page", "refresh the page", "reload this page", "refresh this page"]) {
            return fixed(Reload, n);
        }
        if let Some(n) = self.any(at, &["reload", "refresh"]) {
            return alone(Reload, n);
        }
        if let Some(n) = self.any(at, &["new tab"]) {
            return fixed(NewTab, n);
        }
        if let Some(n) = self.any(at, &["go to the next tab", "next tab", "switch to the next tab"]) {
            return fixed(NextTab, n);
        }
        if let Some(n) = self.any(at, &["go to the previous tab", "previous tab", "switch to the previous tab"]) {
            return fixed(PreviousTab, n);
        }
        if let Some(n) = self.any(at, &["play the music", "resume the music", "play the video", "resume the video", "resume playing", "unpause"]) {
            return fixed(Media("play"), n);
        }
        if let Some(n) = self.any(at, &["pause the music", "pause the video", "pause the song", "stop the music", "stop the video", "stop the song", "stop playing"]) {
            return fixed(Media("pause"), n);
        }
        if let Some(n) = self.any(at, &["next song", "next track", "skip this song", "skip the song", "play the next song", "skip song"]) {
            return fixed(Media("next"), n);
        }
        if let Some(n) = self.any(at, &["previous song", "previous track", "play the previous song", "last song"]) {
            return fixed(Media("previous"), n);
        }
        if let Some(n) = self.any(at, &["play", "resume"]) {
            return alone(Media("play"), n);
        }
        if let Some(n) = self.any(at, &["pause", "pause it"]) {
            return alone(Media("pause"), n);
        }
        if let Some(n) = self.any(at, &["volume up", "turn the volume up", "turn up the volume", "turn the music up", "turn up the music", "louder", "make it louder"]) {
            return fixed(Volume(5), n);
        }
        if let Some(n) = self.any(at, &["volume down", "turn the volume down", "turn down the volume", "turn the music down", "turn down the music", "quieter", "make it quieter"]) {
            return fixed(Volume(-5), n);
        }
        if let Some(n) = self.any(at, &["turn it up", "turn it down"]) {
            return alone(Volume(if w[at + 2] == "up" { 5 } else { -5 }), n);
        }
        if let Some(n) = self.any(at, &["set the volume to", "set volume to", "volume to", "turn the volume to", "volume at"]) {
            let (value, used) = number(&w[at + n..])?;
            let end = n + used + self.any(at + n + used, &["percent"]).unwrap_or(0);
            return if end > n + used { fixed(VolumeTo(value), end) } else { alone(VolumeTo(value), end) };
        }
        if let Some(n) = self.any(at, &["mute the volume", "mute the sound", "mute the pc", "mute the computer"]) {
            return fixed(Mute(true), n);
        }
        if let Some(n) = self.any(at, &["unmute", "unmute the volume", "unmute the sound"]) {
            return alone(Mute(false), n);
        }
        if let Some(n) = self.any(at, &["mute", "mute it"]) {
            return alone(Mute(true), n);
        }
        if let Some(n) = self.any(at, &["show the desktop", "show desktop", "minimize everything", "minimize all windows", "minimize all the windows"]) {
            return fixed(Window("desktop"), n);
        }
        for (verb, what) in [("minimize", "minimize"), ("maximize", "maximize"), ("restore", "restore")] {
            if w[at] == verb {
                if let Some(n) = self.any(at + 1, &["this window", "the window", "this", "it", "window"]) {
                    return if n == 2 { fixed(Window(what), n + 1) } else { alone(Window(what), n + 1) };
                }
                return alone(Window(what), 1);
            }
        }
        for (side, what) in [("left", "left"), ("right", "right")] {
            for lead in ["snap", "snap it", "snap this", "snap this window", "snap the window", "move this window", "move the window", "put this window", "move it", "put it"] {
                for link in ["", " to", " to the", " on the"] {
                    if let Some(n) = self.any(at, &[&format!("{lead}{link} {side}")]) {
                        return fixed(Window(what), n + self.any(at + n, &["side", "half"]).unwrap_or(0));
                    }
                }
            }
        }
        if let Some(n) = self.any(at, &["search the web for", "search online for", "search google for", "search for", "google"]) {
            let (text, end) = self.text(at + n)?;
            return Some((Search(text), When::End, end, false));
        }
        if let Some(n) = self.any(at, &["type", "write", "type in"]) {
            // "write an email" is a task, "write hello" is dictation; only "type" is certain
            if w[at] == "write" {
                return None;
            }
            let (text, end) = self.text(at + n)?;
            return Some((Type(text), When::End, end, false));
        }
        if let Some(n) = self.any(at, &["zoom in", "zoom in more", "zoom in a little", "zoom in a bit"]) {
            return fixed(Zoom(1), n);
        }
        if let Some(n) = self.any(at, &["zoom out", "zoom out more", "zoom out a little", "zoom out a bit"]) {
            return fixed(Zoom(-1), n);
        }
        if let Some(n) = self.any(at, &["reset the zoom", "reset zoom", "zoom back to normal", "normal zoom", "actual size"]) {
            return fixed(Zoom(0), n);
        }
        for (said, keys) in [
            (&["copy", "copy it", "copy that", "copy this"][..], "main+c"), (&["paste", "paste it", "paste that", "paste it here", "paste here"], "main+v"), (&["select all", "select everything"], "main+a"),
            (&["save", "save it", "save this", "save the file", "save the document"], "main+s"), (&["undo", "undo the last change"], "main+z"), (&["redo", "redo it"], "main+y"),
        ] {
            if let Some(n) = self.any(at, said) && w.get(at + n).is_none_or(|next| ["and", "then"].contains(next) || self.begins(at + n)) {
                return Some((Keys(keys.into()), When::End, at + n, false));
            }
        }
        if let Some(n) = self.any(at, &["press", "hit"]) && let Some((keys, end, risky)) = self.keys(at + n) {
            return Some((Keys(keys), When::End, end, risky));
        }
        if let Some(n) = self.any(at, &["where is", "wheres", "point to", "point at", "show me where to find"]) {
            return match self.click(at + n) {
                Some((Click { name, nth }, _, end, _)) => Some((Point { name, nth }, When::End, end, false)),
                _ => None,
            };
        }
        if let Some(n) = self.any(at, &["press enter", "press escape", "press tab"]) {
            // Enter can send or submit, so it is confirmed like Send
            let key = match w[at + 1] { "enter" => "enter", "tab" => "tab", _ => "escape" };
            return Some((Key(key), When::End, at + n, key == "enter"));
        }
        if let Some(n) = self.any(at, &["click", "press", "tap", "select", "choose"]) {
            return self.click(at + n);
        }
        if let Some(n) = self.any(at, &["close this tab", "close the tab", "close tab"]) {
            return Some((CloseTab, When::End, at + n, false));
        }
        if let Some(n) = self.any(at, &["close this window", "close the window", "close this", "close it", "close window"]) {
            return Some((CloseWindow, When::End, at + n, false)).filter(|s| s.2 == w.len() || self.begins(s.2));
        }
        if let Some(n) = self.any(at, &["switch to", "go to", "go back to", "switch back to", "show me", "bring up"]) {
            let window = |heard: &str| {
                let hits = self.scene.windows.iter().filter(|t| has_words(&normal(t), heard)).count();
                (hits > 0 && heard.len() > 2).then(|| (heard.to_owned(), hits == 1))
            };
            if let Some((Open { name, .. }, when, end, _)) = self.target(at + n) {
                return Some((Switch { name, nth: 0 }, when, end, false));
            }
            if let Some((name, when, end)) = self.named(at + n, window) {
                return Some((Switch { name, nth: 0 }, when.max_pause(), end, false));
            }
            return self.target(at + n);
        }
        if let Some(n) = self.any(at, &["go back", "back"]) {
            return alone(Back, n);
        }
        if let Some(n) = self.any(at, &["open", "open up", "launch", "start"]) {
            return self.target(at + n);
        }
        // a bare "send it" with exactly that button in view
        if let Some(verb) = w.get(at).filter(|v| RISKY.contains(v)) {
            let n = 1 + self.any(at + 1, &["it", "this", "that"]).unwrap_or(0);
            if at + n == w.len() && let Some(c) = self.scene.controls.iter().find(|c| normal(&c.name) == **verb) {
                return Some((Click { name: c.name.clone(), nth: 0 }, When::End, at + n, true));
            }
        }
        None
    }

    fn read(&self) -> (Vec<Step>, Option<usize>) {
        let mut steps: Vec<Step> = Vec::new();
        let mut at = 0;
        loop {
            while at < self.words.len() && (POLITE.contains(&self.words[at]) && self.any(at, &["next song", "next track", "next tab"]).is_none()) {
                at += 1;
            }
            if let Some(n) = self.any(at.min(self.words.len()), &["can you", "could you", "would you", "will you", "i want you to", "go ahead and", "lets", "let us"]) {
                at += n;
                continue;
            }
            if at >= self.words.len() {
                return (steps, None);
            }
            if steps.is_empty() && let Some((command, n)) = self.last.and_then(|l| self.more(at, l)) {
                let when = if matches!(command, Command::Keys(_)) { When::End } else { When::Pause };
                steps.push(Step { command, when, risky: false });
                at += n;
                continue;
            }
            if !steps.is_empty() {
                if let Some((command, n)) = self.more(at, &steps.last().unwrap().command).filter(|_| self.any(at, &["again", "one more time", "do it again", "once more"]).is_none()) {
                    steps.push(Step { command, when: When::Pause, risky: false });
                    at += n;
                    continue;
                }
                if let Some(n) = self.any(at, &["never mind", "nevermind", "cancel that", "undo that", "undo it", "no undo that"]) {
                    steps.last_mut().unwrap().command = Command::Nothing;
                    at += n;
                    continue;
                }
                if let Some(n) = self.any(at, &["again", "one more time", "do it again", "once more"]) {
                    let (command, risky) = (steps.last().unwrap().command.clone(), steps.last().unwrap().risky);
                    steps.push(Step { command, when: if risky { When::End } else { When::Now }, risky });
                    at += n;
                    continue;
                }
                if let Some(n) = self.correction(at) {
                    at += n;
                    if at == self.words.len() {
                        return (steps, None);
                    }
                    if let Some(k) = self.any(at, &["the other one", "the other", "other one", "the next one", "the second one"]) {
                        let last = steps.last_mut().unwrap();
                        if let Command::Open { nth, .. } | Command::Switch { nth, .. } | Command::Click { nth, .. } = &mut last.command {
                            *nth += 1;
                            if last.when == When::Pause {
                                last.when = When::Now; // said plainly, so there is nothing to wait for
                            }
                            at += k;
                            continue;
                        }
                        return (steps, Some(at));
                    }
                    let bare = match &steps.last().unwrap().command {
                        Command::Open { .. } | Command::Browse(_) | Command::Folder(_) => self.target(at),
                        Command::Switch { .. } => self.target(at).map(|o| match o {
                            (Command::Open { name, nth }, w, e, r) => (Command::Switch { name, nth }, w, e, r),
                            other => other,
                        }),
                        Command::Click { .. } => self.click(at),
                        _ => None,
                    };
                    match self.one(at).or(bare) {
                        Some((command, when, end, risky)) => {
                            *steps.last_mut().unwrap() = Step { command, when, risky };
                            at = end;
                            continue;
                        }
                        None => return (steps, Some(at)),
                    }
                }
            }
            match self.one(at) {
                Some((command, when, end, risky)) => {
                    steps.push(Step { command, when, risky });
                    at = end;
                }
                None => return (steps, Some(at)),
            }
        }
    }
}

impl When {
    fn max_pause(self) -> When {
        if self == When::Now { When::Pause } else { self }
    }
}

/// Words that only refine what already runs do not start it a second time.
fn same(a: &Command, b: &Command) -> bool {
    match (a, b) {
        (Command::Scroll { down: x, amount: m }, Command::Scroll { down: y, amount: n }) => x == y && (*n != 9 || m == n),
        _ => a == b,
    }
}

impl Matcher {
    /// For the next time somebody speaks. Only what was done last is kept.
    pub fn fresh(&mut self) {
        *self = Matcher { last: self.last.take(), ..Default::default() };
    }

    pub fn feed(&mut self, text: &str, phase: Phase, scene: &Scene) -> Vec<Event> {
        let raw: Vec<&str> = text.split_whitespace().collect();
        let (raw, plain_words): (Vec<&str>, Vec<String>) = raw.into_iter().map(|r| (r, plain(r))).filter(|(_, p)| !p.is_empty()).unzip();
        let words: Vec<&str> = plain_words.iter().map(String::as_str).collect();
        let mut out = Vec::new();

        // "stop" counts anywhere it starts a phrase, before anything else is looked at
        let from = self.from.min(words.len());
        let music = |k: usize| words.get(k + 1).is_some_and(|w| ["the", "playing"].contains(w));
        if self.stopped && music(from) {
            self.stopped = false; // it was "stop the music" after all
        }
        let skip = from + self.stopped as usize;
        if let Some(k) = (skip..words.len()).rev().find(|&k| words[k] == "stop" && !music(k) && (k == 0 || !["dont", "not", "never", "to", "bus", "full", "non"].contains(&words[k - 1])))
            && words.get(k + 1).is_none_or(|w| ["it", "that", "stop", "everything", "now", "please", "no"].contains(w) || words.len() > k + 1 && k == skip)
        {
            (self.from, self.stopped) = (k, true);
            self.done.clear();
            (self.swaps, self.last) = (0, None);
            out.push(Event::Stop);
        }
        let mut start = self.from.min(words.len()) + self.stopped as usize;
        while self.stopped && words.get(start).is_some_and(|w| ["it", "that", "stop", "everything", "now"].contains(w)) {
            start += 1;
        }
        let start = start.min(words.len());

        let reader = Reader { words: &words[start..], raw: &raw[start..], scene, last: self.last.as_ref() };
        let (steps, rest) = reader.read();
        let last = steps.len().saturating_sub(1);
        let mut blocked = false;
        for (i, step) in steps.iter().enumerate() {
            let closed = i < last || rest.is_some();
            let old = self.done.get(i).cloned();
            if old.as_ref().is_some_and(|o| same(o, &step.command)) {
                continue;
            }
            let allowed = match step.when {
                When::Now => true,
                When::Pause => phase != Phase::Partial || closed,
                When::End => phase == Phase::Final,
            };
            // changing course over and over means the words are not settled yet
            if !allowed || (old.is_some() && self.swaps >= 2 && phase == Phase::Partial) {
                blocked = true;
                break; // later steps must not overtake this one
            }
            if step.risky {
                out.push(Event::Confirm(step.command.clone()));
            } else {
                out.push(match (old.clone(), step.command.clone()) {
                    (Some(undo), Command::Nothing) => Event::Undo(undo),
                    (None, Command::Nothing) => { self.done.push(Command::Nothing); continue }
                    // further the same way: nothing to undo
                    (Some(Command::Scroll { down: a, .. }), Command::Scroll { down: b, amount }) if a == b => Event::Do(Command::Scroll { down: b, amount }),
                    (Some(undo), with) => Event::Change { undo, with },
                    (None, command) => Event::Do(command),
                });
            }
            self.swaps += old.is_some() as usize;
            if i < self.done.len() { self.done[i] = step.command.clone() } else { self.done.push(step.command.clone()) }
        }
        if phase == Phase::Final {
            if let Some(at) = rest && !blocked {
                let left = reader.raw[at..].join(" ");
                out.push(Event::Model { careful: risky(&left), text: text.trim().to_owned(), did: self.done.iter().filter(|c| **c != Command::Nothing).cloned().collect() });
            }
            self.last = self.done.iter().rev().find(|c| **c != Command::Nothing).filter(|c| repeatable(c)).cloned().or(self.last.take().filter(|_| self.done.is_empty()));
            self.fresh();
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scene() -> Scene {
        let c = |name: &str, harmless| Control { name: name.into(), harmless };
        Scene {
            apps: ["Google Chrome", "Chrome Remote Desktop", "Firefox", "Notepad", "Word", "WordPad", "Discord", "Visual Studio Code", "Spotify", "Calculator", "Play Store", "Settings", "File Explorer"].map(String::from).to_vec(),
            windows: ["Report - Word", "Inbox - Mail", "Budget 2026 - Excel", "Budget 2025 - Excel"].map(String::from).to_vec(),
            controls: vec![c("Send", false), c("Bookmarks", true), c("Save draft", false), c("Delete", false), c("General", true)],
        }
    }

    /// Says the words one by one, as a speech engine does, then ends. Returns what happened early and what at the end.
    fn say(text: &str) -> (Vec<Event>, Vec<Event>) {
        let (mut m, s) = (Matcher::default(), scene());
        let words: Vec<&str> = text.split(' ').collect();
        let mut early = Vec::new();
        for n in 1..=words.len() {
            early.extend(m.feed(&words[..n].join(" "), Phase::Partial, &s));
        }
        (early, m.feed(text, Phase::Final, &s))
    }

    /// Each entry replaces the text so far, as when the engine corrects itself.
    fn revise(parts: &[&str]) -> Vec<Event> {
        let (mut m, s) = (Matcher::default(), scene());
        parts.iter().flat_map(|p| m.feed(p, Phase::Partial, &s)).collect()
    }

    fn open(name: &str) -> Command {
        Command::Open { name: name.into(), nth: 0 }
    }
    const DOWN: Command = Command::Scroll { down: true, amount: 2 };

    #[test]
    fn clear_commands_run_before_the_sentence_ends() {
        assert_eq!(revise(&["open", "open fire", "open firefox"]), [Event::Do(open("Firefox"))]);
        assert_eq!(revise(&["please scroll", "please scroll down"]), [Event::Do(DOWN)]);
        assert_eq!(revise(&["can you open a new tab"]), [Event::Do(Command::NewTab)]);
        let (early, end) = say("Open Firefox and scroll down and then pause the music");
        assert_eq!(early, [Event::Do(open("Firefox")), Event::Do(DOWN), Event::Do(Command::Media("pause"))]);
        assert_eq!(end, []);
    }

    #[test]
    fn an_app_that_could_become_another_waits() {
        let (mut m, s) = (Matcher::default(), scene());
        assert_eq!(m.feed("open word", Phase::Partial, &s), []); // WordPad
        assert_eq!(m.feed("open word", Phase::Pause, &s), [Event::Do(open("Word"))]);
        assert_eq!(m.feed("open word", Phase::Final, &s), []);
        assert_eq!(revise(&["open chrome", "open chrome remote", "open chrome remote desktop"]), [Event::Do(open("Chrome Remote Desktop"))]);
        assert_eq!(revise(&["open chrome and"]), [Event::Do(open("Google Chrome"))]);
        assert_eq!(revise(&["open play store"]), [Event::Do(open("Play Store"))]);
    }

    #[test]
    fn nothing_happens_twice() {
        assert_eq!(revise(&["scroll down", "scroll down", "Scroll down.", "scroll down a", "scroll down a bit"]), [Event::Do(DOWN)]);
        assert_eq!(revise(&["open firefox", "open fire", "open firefox", "Open Firefox, and"]), [Event::Do(open("Firefox"))]);
        // asked for twice is something else
        assert_eq!(revise(&["scroll down", "scroll down again"]), [Event::Do(DOWN), Event::Do(DOWN)]);
        assert_eq!(revise(&["scroll down", "scroll down scroll down"]), [Event::Do(DOWN), Event::Do(DOWN)]);
    }

    #[test]
    fn corrections_change_course() {
        let change = |a: Command, b: Command| Event::Change { undo: a, with: b };
        assert_eq!(revise(&["open firefox", "open firefox no", "open firefox no discord"]), [Event::Do(open("Firefox")), change(open("Firefox"), open("Discord"))]);
        assert_eq!(revise(&["open firefox", "open firefox no wait open spotify"]), [Event::Do(open("Firefox")), change(open("Firefox"), open("Spotify"))]);
        // the engine itself corrected a word
        assert_eq!(revise(&["open discord", "open firefox"]), [Event::Do(open("Discord")), change(open("Discord"), open("Firefox"))]);
        assert_eq!(revise(&["open firefox", "open firefox never mind"]), [Event::Do(open("Firefox")), Event::Undo(open("Firefox"))]);
        // corrected before anything ran: only the last wish counts
        assert_eq!(revise(&["open firefox no discord"]), [Event::Do(open("Discord"))]);
        let (mut m, s) = (Matcher::default(), scene());
        let budget = |nth| Command::Switch { name: "budget".into(), nth };
        assert_eq!(m.feed("switch to budget", Phase::Partial, &s), []);
        assert_eq!(m.feed("switch to budget", Phase::Pause, &s), [Event::Do(budget(0))]);
        assert_eq!(m.feed("switch to budget no the other one", Phase::Partial, &s), [change(budget(0), budget(1))]);
    }

    #[test]
    fn words_that_keep_changing_do_not_flicker() {
        let events = revise(&["open discord", "open firefox", "open discord", "open firefox", "open discord", "open firefox"]);
        assert!(events.len() <= 3, "{events:?}");
    }

    #[test]
    fn these_must_not_act_early() {
        for text in [
            "don't open firefox", "do not scroll down", "how do I open firefox", "what happens if I scroll down", "tell me about spotify", "I opened firefox yesterday",
            "never open discord", "write an email to Bob", "send it", "delete this", "click send", "click delete", "close this window", "close this tab", "type hello world",
            "search the web for cats", "run the build", "play some jazz on spotify", "order a pizza", "press enter", "open the attachment from Anna", "if you open firefox then",
            "shut down the computer", "post this on reddit", "buy the first one", "mute Anna in the call", "go back to work on the report", "turn it up on the grill",
            "click save draft", "pay the invoice", "why did you open firefox", "remind me to open firefox",
        ] {
            let (early, end) = say(text);
            assert_eq!(early, [], "{text}");
            assert!(!end.is_empty(), "{text} was dropped");
        }
    }

    #[test]
    fn dangerous_things_ask_at_the_end() {
        let click = |name: &str| Command::Click { name: name.into(), nth: 0 };
        assert_eq!(say("click send").1, [Event::Confirm(click("Send"))]);
        assert_eq!(say("send it").1, [Event::Confirm(click("Send"))]);
        assert_eq!(say("delete this").1, [Event::Confirm(click("Delete"))]);
        assert_eq!(say("press enter").1, [Event::Confirm(Command::Key("enter"))]);
        assert!(matches!(&say("buy the first one").1[..], [Event::Model { careful: true, .. }]));
        assert_eq!(say("click save draft").1, [Event::Do(click("Save draft"))]);
        assert_eq!(say("click bookmarks").0, [Event::Do(click("Bookmarks"))]);
    }

    #[test]
    fn the_rest_goes_to_the_model_with_what_was_done() {
        let (early, end) = say("open firefox and find the cheapest flight to Oslo");
        assert_eq!(early, [Event::Do(open("Firefox"))]);
        assert_eq!(end, [Event::Model { text: "open firefox and find the cheapest flight to Oslo".into(), did: vec![open("Firefox")], careful: false }]);
        // later commands may depend on the part that was not understood
        assert_eq!(say("find my report and scroll down").0, []);
        assert!(matches!(&say("open discord and delete the server").1[..], [Event::Model { careful: true, .. }]));
    }

    #[test]
    fn free_text_is_kept_as_spoken() {
        assert_eq!(say("search for cats and dogs in Tokyo").1, [Event::Do(Command::Search("cats and dogs in Tokyo".into()))]);
        assert_eq!(say("type Hello Bob, open the door").1, [Event::Do(Command::Type("Hello Bob, open the door".into()))]);
        assert_eq!(say("search for cats and then scroll down").1, [Event::Do(Command::Search("cats".into())), Event::Do(DOWN)]);
        assert_eq!(say("go to example.com").1, [Event::Do(Command::Browse("https://example.com".into()))]);
        assert_eq!(say("open youtube").1, [Event::Do(Command::Browse("https://youtube.com".into()))]);
    }

    #[test]
    fn stop_works_at_once() {
        assert_eq!(revise(&["stop"]), [Event::Stop]);
        assert_eq!(revise(&["open firefox", "open firefox stop"]), [Event::Do(open("Firefox")), Event::Stop]);
        assert_eq!(revise(&["stop", "stop", "stop it"]), [Event::Stop]);
        assert_eq!(revise(&["stop open discord"]), [Event::Stop, Event::Do(open("Discord"))]);
        let music = revise(&["stop", "stop the", "stop the music"]);
        assert_eq!(music, [Event::Stop, Event::Do(Command::Media("pause"))]);
        assert_eq!(revise(&["don't stop"]), []);
        assert_eq!(revise(&["type at the bus stop"]), []);
    }

    #[test]
    fn again_and_a_little_more() {
        let scroll = |amount| Event::Do(Command::Scroll { down: true, amount });
        assert_eq!(revise(&["scroll down a little more"]), [scroll(1)]);
        let (mut m, s) = (Matcher::default(), scene());
        assert_eq!(m.feed("again", Phase::Final, &s).len(), 1, "nothing to repeat yet: for the model");
        assert_eq!(m.feed("scroll down", Phase::Final, &s), [scroll(2)]);
        assert_eq!(m.feed("a little", Phase::Partial, &s), []);
        assert_eq!(m.feed("a little more", Phase::Partial, &s), []);
        assert_eq!(m.feed("a little more", Phase::Pause, &s), [scroll(1)]);
        assert_eq!(m.feed("a little more", Phase::Final, &s), []);
        assert_eq!(m.feed("keep going", Phase::Final, &s), [scroll(2)]);
        assert!(matches!(m.feed("more about cats", Phase::Final, &s)[..], [Event::Model { .. }]));
        assert_eq!(m.feed("zoom in", Phase::Final, &s), [Event::Do(Command::Zoom(1))]);
        assert_eq!(m.feed("again", Phase::Final, &s), [Event::Do(Command::Zoom(1))]);
        m.feed("press enter", Phase::Final, &s);
        assert!(matches!(m.feed("again", Phase::Final, &s)[..], [Event::Model { .. }]), "Enter is never repeated by itself");
        assert_eq!(say("scroll down keep going"), (vec![scroll(2)], vec![scroll(2)]));
    }

    #[test]
    fn keys_and_pointing() {
        let keys = |k: &str| Command::Keys(k.into());
        for (text, k) in [("press control t", "main+t"), ("press Ctrl+T", "main+t"), ("press command shift t", "main+shift+t"), ("hit page down", "pagedown"), ("press the left arrow key", "left"), ("press space", "space"), ("copy that", "main+c"), ("select all", "main+a"), ("undo", "main+z"), ("save the file", "main+s")] {
            assert_eq!(say(text), (vec![], vec![Event::Do(keys(k))]), "{text}");
        }
        for (text, k) in [("press control w", "main+w"), ("press alt f4", ""), ("press control enter", "main+enter"), ("press delete", ""), ("press backspace", "backspace")] {
            assert!(matches!(&say(text).1[..], [Event::Confirm(c)] if k.is_empty() || *c == keys(k)) || matches!(&say(text).1[..], [Event::Model { .. }]), "{text}");
        }
        assert_eq!(say("select all and then copy it").1, [Event::Do(keys("main+a")), Event::Do(keys("main+c"))]);
        assert_eq!(say("where is the send button").1, [Event::Do(Command::Point { name: "Send".into(), nth: 0 })]);
        for text in ["where is my report", "copy the file to the desktop", "save me a seat", "undo the damage in chapter two", "zoom call with Anna"] {
            assert!(matches!(&say(text), (a, b) if a.is_empty() && matches!(&b[..], [Event::Model { .. }])), "{text}: {:?}", say(text));
        }
    }

    #[test]
    fn numbers_wait_for_the_rest() {
        let (mut m, s) = (Matcher::default(), scene());
        assert_eq!(m.feed("set the volume to 5", Phase::Partial, &s), []);
        assert_eq!(m.feed("set the volume to 50", Phase::Partial, &s), []);
        assert_eq!(m.feed("set the volume to 50 percent", Phase::Partial, &s), [Event::Do(Command::VolumeTo(50))]);
        assert_eq!(say("set volume to twenty five").1, [Event::Do(Command::VolumeTo(25))]);
    }

    #[test]
    fn any_text_is_survived() {
        let bits = ["stop", "no", "open", "the", "and", "then", "firefox", "scroll", "down", "again", "never", "mind", "click", "set", "volume", "to", "é", "...", "other", "one", "type", "more", "zoom", "in", "press", "control", "t", "where", "is", "send", "copy", "minimize", "turn"];
        let (mut m, s, mut seed) = (Matcher::default(), scene(), 7u64);
        for _ in 0..20000 {
            let mut words = Vec::new();
            for _ in 0..(seed >> 20) % 9 {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                words.push(bits[(seed >> 33) as usize % bits.len()]);
            }
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let phase = [Phase::Partial, Phase::Pause, Phase::Final][(seed >> 40) as usize % 3];
            m.feed(&words.join(" "), phase, &s);
        }
    }

    /// With as much on screen as a busy PC has.
    #[test]
    fn it_is_fast() {
        let mut s = scene();
        s.apps.extend((0..300).map(|i| format!("Some Program Number {i}")));
        s.controls.extend((0..400).map(|i| Control { name: format!("Element with a name {i}"), harmless: false }));
        s.windows.extend((0..30).map(|i| format!("Document {i} - Editor")));
        let mut times = Vec::new();
        for text in ["open firefox and scroll down and then pause the music", "click bookmarks no the general tab", "switch to budget no the other one and find the cheapest flight"] {
            for _ in 0..50 {
                let mut m = Matcher::default();
                let words: Vec<&str> = text.split(' ').collect();
                for n in 1..=words.len() {
                    let part = words[..n].join(" ");
                    let t = std::time::Instant::now();
                    m.feed(&part, Phase::Partial, &s);
                    times.push(t.elapsed().as_secs_f64() * 1000.);
                }
            }
        }
        times.sort_by(f64::total_cmp);
        println!("matcher: median {:.3} ms, 99% {:.3} ms, most {:.3} ms", times[times.len() / 2], times[times.len() * 99 / 100], times.last().unwrap());
        let limit = if cfg!(debug_assertions) { 60. } else { 20. }; // the test build is about five times slower
        assert!(times[times.len() * 99 / 100] < limit);
    }
}
