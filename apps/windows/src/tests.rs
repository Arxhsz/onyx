//! The window without a screen: made-up messages of the PC go in, clicks and keys follow, and what would be sent comes out.
use crate::{
    app::{App, Page, Panel, Phase},
    frame,
    model,
};
use eframe::{
    App as _,
    egui::{self, Event, Key, Modifiers, PointerButton, Pos2, RawInput, Rect, pos2, vec2},
};
use serde_json::{Value, json};
use std::sync::{Mutex, MutexGuard};

static ONE: Mutex<()> = Mutex::new(()); // they share the test folder

struct Window {
    app: App,
    ctx: egui::Context,
    time: f64,
    paper: paint::Paper,
    size: egui::Vec2,
    dark: (usize, usize), // pictures in a row without a word of the chat: now, and at most
    _turn: MutexGuard<'static, ()>,
}

const SIZE: egui::Vec2 = vec2(1100., 760. + frame::BAR); // places in the tests are counted from below the title bar

impl Window {
    fn new() -> Self {
        let turn = ONE.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join("onyx-window-tests");
        let _ = std::fs::remove_dir_all(&dir);
        // nothing listens there, so nothing is reached
        unsafe {
            std::env::set_var("ONYX_DATA", &dir);
            std::env::set_var("ONYX_URL", "http://127.0.0.1:9");
        }
        let ctx = egui::Context::default();
        let app = App::new(&eframe::CreationContext::_new_kittest(ctx.clone()));
        let mut w = Window { app, ctx, time: 0., paper: Default::default(), size: SIZE, dark: (0, 0), _turn: turn };
        (w.app.phase, w.app.online) = (Phase::Ready, true);
        w.say(json!({"type": "model", "current": "coding", "available": {"coding": "Coder", "chat": "Chat"}}));
        w.settle();
        w
    }
    fn say(&mut self, m: Value) {
        let m = model::parse(&m).expect("a known message");
        self.app.receive(m);
    }
    fn frame(&mut self, events: Vec<Event>) {
        self.time += 0.05;
        let input = RawInput { screen_rect: Some(Rect::from_min_size(Pos2::ZERO, self.size)), time: Some(self.time), focused: true, events, ..Default::default() };
        let app = &mut self.app;
        (app.phase, app.online) = (Phase::Ready, true);
        let out = self.ctx.run_ui(input, |ui| app.ui(ui, &mut eframe::Frame::_new_kittest()));
        self.paper.take(&self.ctx, out);
        self.dark.0 = if self.size.y < 200. || self.chat_seen() { 0 } else { self.dark.0 + 1 };
        self.dark.1 = self.dark.1.max(self.dark.0);
        if self.dark.0 == 2 {
            self.shot(&format!("empty-{}", self.time as u64));
        }
    }
    fn chat_seen(&self) -> bool {
        let from = if self.app.settings.sidebar { (self.size.x * 0.3).min(300.) } else { 5. };
        self.paper.words.iter().any(|t| t.1.x > from && t.1.y > 70. && t.1.y < self.size.y - 130. && ["line", "question", "go on", "dir"].iter().any(|p| t.0.contains(p)))
    }
    /// A picture of the window, when ONYX_SHOTS names a folder for it.
    fn shot(&mut self, name: &str) {
        if let Some(dir) = std::env::var_os("ONYX_SHOTS") {
            self.paper.save(&self.ctx, self.size, &std::path::Path::new(&dir).join(format!("{name}.png")));
        }
    }
    fn hover(&mut self, x: f32, y: f32) {
        for _ in 0..8 {
            self.frame(vec![Event::PointerMoved(pos2(x, y + frame::BAR))]);
        }
    }
    fn settle(&mut self) {
        for _ in 0..12 {
            self.frame(vec![]);
        }
    }
    fn click_with(&mut self, at: Pos2, button: PointerButton) {
        let at = at + vec2(0., frame::BAR);
        let press = |pressed| Event::PointerButton { pos: at, button, pressed, modifiers: Modifiers::NONE };
        self.frame(vec![Event::PointerMoved(at)]);
        self.frame(vec![Event::PointerMoved(at)]);
        self.frame(vec![press(true)]);
        self.frame(vec![press(false)]);
    }
    fn click(&mut self, x: f32, y: f32) {
        self.click_with(pos2(x, y), PointerButton::Primary);
    }
    fn key(&mut self, key: Key) {
        self.frame(vec![Event::Key { key, physical_key: None, pressed: true, repeat: false, modifiers: Modifiers::NONE }]);
        self.frame(vec![Event::Key { key, physical_key: None, pressed: false, repeat: false, modifiers: Modifiers::NONE }]);
    }
    /// Where these words are drawn, as window coordinates.
    fn spots(&mut self, words: &str) -> Vec<Pos2> {
        self.frame(vec![]);
        self.paper.words.iter().filter(|w| w.0 == words).map(|w| w.1).collect()
    }
    fn find(&mut self, words: &str) -> Option<Pos2> {
        self.spots(words).first().copied()
    }
    fn find_last(&mut self, words: &str) -> Option<Pos2> {
        self.spots(words).last().copied()
    }
    fn click_seen(&mut self, at: Pos2) {
        self.click_with(at - vec2(0., frame::BAR), PointerButton::Primary);
    }
    fn sent(&self) -> Vec<Value> {
        std::mem::take(&mut *self.app.net.sent.lock().unwrap())
    }
    fn sent_op(&self, op: &str) -> Vec<Value> {
        self.sent().into_iter().filter(|m| m["op"] == op).collect()
    }
    fn chats(&mut self, n: usize) {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs();
        let list: Vec<Value> = (0..n).map(|i| json!({"id": format!("c{i}"), "name": format!("Hi {i}"), "cwd": "C:\\x", "updatedAt": now + 100 - i as u64})).collect();
        self.say(json!({"type": "threads", "threads": list, "busy": [], "waiting": [], "unread": [], "next": null}));
        self.settle();
    }
    fn pins(&mut self) {
        self.say(json!({"type": "pins", "chats": [], "folders": [], "files": []}));
    }
    fn open_chat(&mut self, turns: usize) {
        let turns: Vec<Value> = (0..turns).map(|t| json!({"id": format!("t{t}"), "items": [
            {"type": "userMessage", "id": format!("u{t}"), "content": [{"type": "text", "text": format!("question {t}")}]},
            {"type": "agentMessage", "id": format!("a{t}"), "text": format!("answer {t}")}]})).collect();
        self.app.pending_opens = 1;
        self.say(json!({"type": "thread", "thread": {"id": "c0", "name": "Hi 0", "cwd": "C:\\x", "turns": turns}, "busy": false, "earlier": null}));
        self.settle();
    }
}

/// Where the first chat of the list is: below New chat, Images, Library, Scheduled, Search and "Today".
const FIRST: f32 = 8. + 4. * 40. + 6. + 34. + 6. + 34. + 1.;

#[test]
fn search_escape_leaves_the_reply_and_draft_alone() {
    let mut w = Window::new();
    w.chats(2);
    w.open_chat(1);
    w.app.working = true;
    w.app.draft = "/keep".into();
    w.click(80., 191.);
    w.frame(vec![Event::Text("test".into())]);
    assert_eq!(w.app.search, "test");
    w.key(Key::Escape);
    assert!(w.app.search.is_empty());
    assert_eq!(w.app.draft, "/keep");
    assert!(w.app.working);
    assert!(w.sent_op("stop").is_empty());
    w.app.draft.clear();
    w.key(Key::Escape);
    assert_eq!(w.sent_op("stop").len(), 1);
}

#[test]
fn search_clear_and_empty_results() {
    let mut w = Window::new();
    w.chats(2);
    w.pins();
    w.app.search = "missing".into();
    w.app.search_chats(&w.ctx);
    assert_eq!(w.app.empty_chat_label(), "Searching…");
    std::thread::sleep(std::time::Duration::from_millis(270));
    w.app.search_chats(&w.ctx);
    assert_eq!(w.sent_op("list").last().unwrap()["search"], "missing");
    w.say(json!({"type":"threads","search":"old","threads":[]}));
    assert_eq!(w.app.empty_chat_label(), "Searching…");
    w.say(json!({"type":"threads","search":"missing","threads":[]}));
    assert_eq!(w.app.empty_chat_label(), "No matching chats");
    w.settle();
    w.shot("search-empty");
    w.click(183., 191.); // the button for selecting stands beside it
    assert!(w.app.search.is_empty());
    w.frame(vec![Event::Text("Hi".into())]);
    assert_eq!(w.app.search, "Hi");
}

#[test]
fn every_spot_of_a_chat_row_opens_it() {
    let mut w = Window::new();
    w.chats(3);
    let mut missed = vec![];
    for row in 0..3 {
        for y in [1.5, 9., 18., 27., 36.] {
            for x in (1..264).step_by(6) {
                if (225..252).contains(&x) {
                    continue; // the three dots open the menu
                }
                w.app.thread = None;
                w.click(x as f32, FIRST + row as f32 * 38. + y);
                if w.app.thread.as_deref() != Some(format!("c{row}").as_str()) {
                    missed.push((row, x, y));
                }
            }
        }
    }
    assert!(missed.is_empty(), "{} missed, such as {:?}", missed.len(), &missed[..missed.len().min(12)]);
}

#[test]
fn one_page_at_a_time() {
    let mut w = Window::new();
    w.chats(2);
    let spots = [(Page::Images, 8. + 59.), (Page::Library, 8. + 99.), (Page::Chat, FIRST + 18.), (Page::Chat, FIRST + 56.)];
    for (a, ya) in spots {
        for (b, yb) in spots {
            w.click(30., ya);
            assert_eq!(w.app.page, a);
            w.click(30., yb);
            assert_eq!(w.app.page, b);
        }
    }
    // the header's menu leaves the Library as well
    w.app.open_library(false);
    w.app.choose_model("images");
    assert_eq!(w.app.page, Page::Images);
    // picking something for a picture leads back to the pictures
    w.app.open_library(true);
    let kept = model::Kept { id: "k".into(), picture: true, made: false, in_chat: false, name: "k.png".into(), size: 1, at: 0, thread: None, width: 1., height: 1. };
    w.app.use_kept(&kept);
    assert_eq!(w.app.page, Page::Images);
    w.app.open_library(false);
    w.app.use_kept(&kept);
    assert_eq!(w.app.page, Page::Chat);
}

#[test]
fn whole_rows_in_the_folder_list() {
    let mut w = Window::new();
    w.app.choose_folder();
    let (mut missed, mut hit) = (0, 0);
    let mut opens = |x: f32, y: f32| {
        w.say(json!({"type": "dirs", "path": "C:\\a", "parent": null, "folders": ["C:\\a\\one", "C:\\a\\two"], "shortcuts": []}));
        w.app.panel = Some(Panel::Folders);
        w.settle();
        w.sent();
        w.click(x, y);
        w.sent_op("dirs").iter().any(|m| m["path"] == "C:\\a\\one")
    };
    let y = (100..600).step_by(12).map(|y| y as f32).find(|y| opens(550., *y)).expect("no row there");
    // every spot between the first and the last hit has to work
    let spots: Vec<bool> = (300..800).step_by(20).map(|x| opens(x as f32, y + 8.)).collect();
    let (first, last) = (spots.iter().position(|s| *s).expect("no row there"), spots.iter().rposition(|s| *s).unwrap());
    for s in &spots[first..=last] {
        if *s { hit += 1 } else { missed += 1 }
    }
    assert!(missed == 0 && hit >= 20, "hit {hit}, missed {missed}");
}

#[test]
fn an_older_server_offers_nothing_new() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    assert!(!w.app.may_edit());
    w.pins();
    assert!(w.app.may_edit());
}

fn pencil(w: &mut Window) -> bool {
    // left of the bubble of the newest question
    for y in (60..740).step_by(8) {
        for x in (700..1040).step_by(10) {
            w.click(x as f32, y as f32);
            if w.app.editing.is_some() || w.app.panel.is_some() {
                return true;
            }
        }
    }
    false
}

#[test]
fn a_message_is_changed_and_given_back_when_the_pc_says_no() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(2);
    w.pins();
    w.app.draft = "half a thought".into();
    assert!(pencil(&mut w), "no pencil found");
    assert_eq!(w.app.draft, "question 0");
    w.app.draft = "a better question".into();
    w.sent();
    w.app.submit();
    let m = w.sent_op("edit").remove(0);
    assert_eq!((m["threadId"].as_str(), m["turnId"].as_str(), m["text"].as_str()), (Some("c0"), Some("t0"), Some("a better question")));
    w.app.submit(); // a second Enter does nothing
    assert!(w.sent_op("edit").is_empty());
    w.say(json!({"type": "error", "message": "Stop the reply first."}));
    assert_eq!((w.app.draft.as_str(), w.app.notice.as_str(), w.app.entries.len()), ("a better question", "Stop the reply first.", 4));
    w.app.submit();
    w.say(json!({"type": "reverted", "threadId": "c0", "turnId": "t0"}));
    assert_eq!((w.app.draft.as_str(), w.app.editing.is_none(), w.app.is_blank()), ("half a thought", true, true));
    w.say(json!({"type": "event", "method": "item/completed", "params": {"threadId": "c0", "turnId": "t9", "item": {"type": "userMessage", "id": "n", "content": [{"type": "text", "text": "a better question"}], "versions": {"at": 2, "threads": ["old", "c0"]}}}}));
    w.app.working = false;
    w.settle();
    assert_eq!(w.app.entries[0].item.versions, Some((1, vec!["old".into(), "c0".into()])));
    // the arrow opens the older version
    'all: for y in (60..200).step_by(6) {
        for x in (900..1050).step_by(6) {
            w.click(x as f32, y as f32);
            if w.app.editing.is_some() {
                w.app.end_edit();
            }
            if w.app.thread.as_deref() == Some("old") {
                break 'all;
            }
        }
    }
    assert_eq!(w.app.thread.as_deref(), Some("old"));
    assert!(w.app.is_blank() && w.app.loading);
}

/// What is written while the AI works joins its reply, or waits for the end of it.
#[test]
fn messages_can_wait_or_join() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    w.app.working = true;
    w.app.draft = "add this".into();
    w.app.submit();
    w.app.draft = "do this later".into();
    w.app.focus_draft = true;
    w.settle();
    w.frame(vec![Event::Key { key: Key::Enter, physical_key: None, pressed: true, repeat: false, modifiers: Modifiers::CTRL }]);
    let sent = w.sent_op("send");
    assert_eq!(sent.len(), 2);
    assert!(sent[0]["when"].is_null());
    assert_eq!(sent[1]["when"], "next");
    assert!(w.app.draft.is_empty());
    w.say(json!({"type": "queued", "threadId": "c0", "held": true, "items": [{"id": "a", "text": "add this", "joins": true, "extra": 0}, {"id": "b", "text": "do this later", "joins": false, "extra": 0}]}));
    w.settle();
    assert_eq!(w.app.queued["c0"].1.len(), 2);
    w.say(json!({"type": "reading", "threadId": "c0", "percent": 42}));
    assert_eq!(w.app.doing().as_deref(), Some("Reading the chat, 42%"));
    w.say(json!({"type": "reading", "threadId": "c0", "percent": null}));
    assert!(w.app.reading.is_none());
    w.say(json!({"type": "queued", "threadId": "", "items": []}));
    assert!(w.app.queued.is_empty());
}

/// Scrolling up through a long chat: what is read stays in its place while older messages come in above it.
#[test]
fn older_messages_push_nothing_away() {
    let mut w = Window::new();
    w.chats(1);
    let turns = |from: usize| -> Vec<Value> {
        (from..from + 20).map(|n| {
            let words = format!("Paragraph {n}. {}", "Some words that fill a few lines. ".repeat(10 + n * 7 % 40));
            json!({"id": format!("t{n}"), "items": [{"type": "userMessage", "id": format!("u{n}"), "content": [{"type": "text", "text": "question"}]}, {"type": "agentMessage", "id": format!("a{n}"), "text": words}]})
        }).collect()
    };
    w.app.open("c0");
    w.frame(vec![]);
    w.say(json!({"type": "thread", "busy": false, "earlier": "80", "thread": {"id": "c0", "name": "Chat", "cwd": "C:\\x", "turns": turns(100)}}));
    w.settle();
    w.sent();
    let up = |w: &Window| w.app.entries.iter().map(|e| e.height).sum::<f32>() - w.app.offset;
    let (mut pages, mut worst, mut at) = (0, 0f32, up(&w));
    for step in 0..1500 {
        let roll = if step % 60 < 45 { 80. } else { 0. }; // and rests in between
        w.frame(vec![Event::PointerMoved(pos2(700., 400.)), Event::MouseWheel { unit: egui::MouseWheelUnit::Point, delta: vec2(0., roll), phase: egui::TouchPhase::Move, modifiers: Modifiers::NONE, source: egui::MouseWheelSource::Wheel }]);
        let now = up(&w);
        if step >= 25 {
            worst = worst.max((now - at).abs()); // the wheel gathers speed at first, long before anything older comes in
        }
        at = now;
        for ask in w.sent_op("earlier") {
            assert!(step >= 25);
            pages += 1;
            let from: usize = ask["cursor"].as_str().unwrap().parse().unwrap();
            w.say(json!({"type": "earlier", "threadId": "c0", "turns": turns(from), "earlier": if from == 0 { Value::Null } else { json!((from - 20).to_string()) }}));
        }
    }
    println!("pages {pages}, longest way in one picture {worst}, offset {}", w.app.offset);
    assert_eq!(pages, 5);
    assert!(worst < 200., "jumped {worst}");
    assert!(w.app.offset < 1., "it gets to the first message");
}

/// Going to the older version of a message and back, and then scrolling a little: the chat moves a little, not to its beginning.
#[test]
fn versions_keep_their_place() {
    let mut w = Window::new();
    w.chats(1);
    let turns = |tag: &str| -> Vec<Value> {
        (0..30).map(|n| {
            let id = if n < 25 { format!("same{n}") } else { format!("{tag}{n}") };
            let words = format!("Paragraph {n}. {}", "Some words that fill a few lines. ".repeat(10 + n * 7 % 40));
            json!({"id": id, "items": [{"type": "userMessage", "id": format!("u-{id}"), "content": [{"type": "text", "text": "question"}]}, {"type": "agentMessage", "id": format!("a-{id}"), "text": words}]})
        }).collect()
    };
    let show = |w: &mut Window, id: &str| {
        w.app.open(id);
        w.frame(vec![]);
        w.say(json!({"type": "thread", "busy": false, "earlier": "more", "thread": {"id": id, "name": "Chat", "cwd": "C:\\x", "turns": turns(id)}}));
        for _ in 0..6 {
            w.settle(); // on a busy PC the older messages take longer to be measured
        }
    };
    let wheel = |w: &mut Window, y: f32| {
        let at = w.app.offset;
        w.frame(vec![Event::PointerMoved(pos2(700., 400.))]);
        w.frame(vec![Event::MouseWheel { unit: egui::MouseWheelUnit::Point, delta: vec2(0., y), phase: egui::TouchPhase::Move, modifiers: Modifiers::NONE, source: egui::MouseWheelSource::Wheel }]);
        w.settle();
        w.settle();
        w.app.offset - at
    };
    show(&mut w, "two");
    let plain = wheel(&mut w, 120.);
    for round in 0..3 {
        for id in ["one", "two"] {
            wheel(&mut w, 900. * round as f32);
            show(&mut w, id);
            assert!(w.app.following, "{id} opens at its end, round {round}");
            let moved = wheel(&mut w, 120.);
            assert!((plain * 1.6..-60.).contains(&moved), "{id} round {round}: moved {moved}, usually {plain}");
        }
    }
}

#[test]
fn escape_gives_the_earlier_words_back() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    w.pins();
    w.app.draft = "before".into();
    let item = w.app.entries[0].item.clone();
    w.app.edit(item.clone());
    assert_eq!(w.app.draft, "question 0");
    w.settle();
    w.key(Key::Escape);
    assert_eq!(w.app.draft, "before");
    // while a reply runs, stopping is offered first
    w.app.working = true;
    w.app.edit(item);
    assert!(matches!(w.app.panel, Some(Panel::StopToEdit(_))) && w.app.editing.is_none());
}

#[test]
fn a_temporary_chat_says_so_and_ends_quietly() {
    let mut w = Window::new();
    w.chats(2);
    w.open_chat(1);
    w.sent();
    assert!(w.app.run_command("/temporary"));
    let asked = w.sent_op("new");
    assert!(asked.len() == 1 && asked[0]["temporary"] == true && w.app.temporary);
    w.say(json!({"type": "thread", "temporary": true, "thread": {"id": "t1", "name": "Temporary chat", "cwd": "C:\\x", "turns": []}}));
    w.settle();
    assert!(w.app.temporary && w.app.title == "Temporary chat" && w.app.chats.iter().all(|c| c.id != "t1"));
    // it ended on the PC: an ordinary new chat takes its place
    w.sent();
    w.say(json!({"type": "deleted", "threadId": "t1"}));
    let asked = w.sent_op("new");
    assert!(asked.len() == 1 && asked[0].get("temporary").is_none() && !w.app.temporary);
}

#[test]
fn a_deleted_chat_is_gone_everywhere() {
    let mut w = Window::new();
    w.chats(3);
    w.open_chat(1);
    w.say(json!({"type": "pins", "chats": ["c0", "c2"], "folders": [], "files": []}));
    w.sent();
    w.say(json!({"type": "deleted", "threadId": "c0"}));
    assert!(w.app.chats.iter().all(|c| c.id != "c0"));
    assert_eq!(w.app.pins.as_ref().unwrap().chats, ["c2"]);
    assert_eq!(w.app.thread, None);
    assert_eq!(w.sent_op("new").len(), 1);
}

/// Everything a model may come up with in one reply.
const ODD: &str = r#"# Everything at once
Some **bold**, *slanted*, __also bold__, _also slanted_, ~~gone~~, ==marked== and snake_case_name with `code` and ``a ` b``.
The area is \(A = \pi r^2\) and $x_1 \neq \sqrt{n}$, but it costs $5 or $10.

$$
\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}
$$

> [!WARNING]
> Mind the gap
> - first
> - second

- [x] done
- [ ] open
  goes on here
    - deeper <b>HTML</b> &amp; more
3. third

Name | Size
--- | ---:
`a|b` | 1
[link](https://example.com) | 2 \| 3

~~~~python
print("```")
~~~~

<details><summary>More</summary>Hidden H<sub>2</sub>O<br>next line</details>

<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>
A fact【4†source】 with a note[^1].

[^1]: The note itself, see https://example.com/a_b_c."#;

#[test]
fn any_reply_is_readable() {
    let mut w = Window::new();
    w.chats(3);
    w.app.pending_opens = 1;
    w.say(json!({"type": "thread", "thread": {"id": "c0", "name": "Hi 0", "cwd": "C:\\x", "turns": [{"id": "t", "items": [{"type": "agentMessage", "id": "a", "text": ODD}]}]}, "busy": false, "earlier": null}));
    w.settle();
    w.shot("odd-bottom");
    w.hover(700., 300.);
    for _ in 0..10 {
        w.frame(vec![Event::MouseWheel { unit: egui::MouseWheelUnit::Point, delta: vec2(0., 900.), phase: egui::TouchPhase::Move, source: egui::MouseWheelSource::Unknown, modifiers: Modifiers::NONE }]);
    }
    w.settle();
    w.shot("odd-top");
    use crate::markdown::Block::*;
    let blocks = crate::markdown::parse(ODD);
    let count = |f: fn(&crate::markdown::Block) -> bool| blocks.iter().filter(|b| f(b)).count();
    assert_eq!((count(|b| matches!(b, Table(_))), count(|b| matches!(b, Code { .. })), count(|b| matches!(b, Quote(_))), count(|b| matches!(b, Bullet { .. }))), (2, 2, 1, 4));
    assert!(blocks.iter().any(|b| matches!(b, Table(rows) if rows.len() == 3 && rows[1] == ["`a|b`", "1"] && rows[2][1] == "2 | 3")));
    assert!(blocks.iter().any(|b| matches!(b, Code { text, .. } if text == "print(\"```\")")));
}

/// Buttons say what they do when the mouse rests on them.
#[test]
fn tips() {
    let mut w = Window::new();
    w.chats(3);
    w.open_chat(1);
    for (name, x, y) in [("access", 1025., 24.), ("model", 342., 24.), ("chat", 60., FIRST + 20.)] {
        w.hover(x, y);
        for _ in 0..20 {
            w.frame(vec![]);
        }
        w.shot(&format!("tip-{name}"));
    }
}

/// Every sheet of the new abilities with made-up news of the PC.
#[test]
fn sheets() {
    use crate::more::Sheet;
    let mut w = Window::new();
    w.chats(3);
    w.open_chat(2);
    w.say(json!({"type": "skills", "skills": [
        {"name": "deep-research", "about": "Searches many sources and writes a report", "on": true, "from": "onyx"},
        {"name": "weekly", "about": "My weekly report", "on": false, "from": "you"}]}));
    w.say(json!({"type": "connectors", "connected": [
        {"id": "n", "name": "Notion", "url": "https://n/mcp", "on": true, "ask": "changes", "state": "ready", "tools": 2, "kind": "web", "source": "https://n/mcp", "by": "AI", "needs": [], "list": [{"name": "search", "about": "Looks through all pages", "reads": true}, {"name": "write_page", "about": "Writes a page", "reads": false}]},
        {"id": "g", "name": "GitHub", "url": "", "on": true, "ask": "changes", "state": "keys", "tools": 0, "kind": "program", "source": "npx -y server-github", "needs": ["GITHUB_TOKEN"], "list": []},
        {"id": "l", "name": "Linear", "url": "https://l/mcp", "on": true, "ask": "never", "state": "signIn", "tools": 0}],
        "known": [{"name": "Gmail", "url": "https://g/mcp", "about": "Read and send mail", "signIn": "own"}, {"name": "Canva", "url": "https://c/mcp", "about": "Designs", "signIn": "account"}]}));
    w.say(json!({"type": "schedule", "tasks": [{"id": "t", "name": "Morning news", "prompt": "Look up the news", "when": {"kind": "daily", "time": "08:00", "days": [0, 4]}, "words": "Mon, Fri at 08:00", "model": "chat", "mode": "safe", "research": true, "on": true, "running": false, "waits": true, "thread": "c1"}]}));
    w.say(json!({"type": "skill", "name": "weekly", "on": false, "from": "you", "text": "---\nname: weekly\n---\n# Report\n\n1. Look at the week\n2. Write it", "files": ["SKILL.md", "form.md"]}));
    for (name, sheet) in [("skills", Sheet::Skills), ("skill", Sheet::Skill("weekly".into())), ("add-skill", Sheet::AddSkill), ("write-skill", Sheet::WriteSkill), ("apps", Sheet::Apps), ("app", Sheet::App("l".into())), ("app-ready", Sheet::App("n".into())), ("app-keys", Sheet::App("g".into())), ("own-app", Sheet::OwnApp), ("tasks", Sheet::Tasks)] {
        w.app.panel = Some(Panel::More(sheet));
        w.settle();
        w.shot(&format!("more-{name}"));
        assert!(w.app.panel.is_some(), "{name} stays open");
    }
    // the first task of the list
    let at = w.find("Morning news").expect("the task is listed");
    w.click_seen(at);
    w.settle();
    assert!(w.app.panel == Some(Panel::More(Sheet::Task)));
    w.shot("more-task");
    w.hover(550., 500.);
    for _ in 0..12 {
        w.frame(vec![Event::MouseWheel { unit: egui::MouseWheelUnit::Point, delta: vec2(0., -120.), phase: egui::TouchPhase::Move, source: egui::MouseWheelSource::Wheel, modifiers: Modifiers::NONE }]);
    }
    w.settle();
    w.shot("more-task-end");
    w.sent();
    let at = w.find("Save").expect("a button to save");
    w.click_seen(at);
    let m = w.sent_op("scheduleSet").pop().expect("it is saved");
    assert_eq!((&m["id"], &m["when"]["days"]), (&json!("t"), &json!([0, 4])));
    w.say(json!({"type": "schedule", "tasks": []}));
    assert!(w.app.panel == Some(Panel::More(Sheet::Tasks)));
}

#[test]
fn changed_files_can_be_seen_and_taken_back() {
    use crate::more::Sheet;
    let mut w = Window::new();
    w.chats(2);
    w.open_chat(2);
    w.say(json!({"type": "undoPoints", "threadId": "c0", "turns": {"t0": {"files": 1, "show": []}}}));
    w.say(json!({"type": "changed", "threadId": "c0", "turnId": "t1", "files": 2, "show": ["index.html"], "list": [{"name": "site/index.html", "how": "edited", "plus": 1200, "minus": 3}, {"name": "new.js", "how": "new", "plus": 40, "minus": 0}]}));
    w.say(json!({"type": "changed", "threadId": "c1", "turnId": "t1", "files": 9, "show": []}));
    w.settle();
    w.shot("changed");
    let ids = |w: &Window| w.app.entries.iter().map(|e| e.item.id.clone()).collect::<Vec<_>>();
    assert_eq!(ids(&w), ["u0", "a0", "changed-t0", "u1", "a1", "changed-t1"]);
    w.sent();
    let at = w.find("Preview").expect("a page can be looked at");
    w.click_seen(at);
    assert_eq!(w.sent_op("preview")[0]["file"], "index.html");
    let at = w.find_last("Undo").expect("undo");
    w.click_seen(at);
    assert_eq!(w.sent_op("undoLook")[0]["turnId"], "t1");
    w.say(json!({"type": "undoPlan", "threadId": "c0", "turnId": "t1", "files": [{"name": "index.html", "how": "restored"}, {"name": "new.js", "how": "deleted"}, {"name": "mine.txt", "how": "kept"}]}));
    w.settle();
    w.shot("undo");
    let at = w.find("Undo 2 files").expect("says how many");
    w.click_seen(at);
    w.settle();
    assert_eq!(w.sent_op("undo")[0]["turnId"], "t1");
    assert!(w.app.panel == None);
    w.say(json!({"type": "undone", "threadId": "c0", "files": ["index.html", "new.js"], "failed": [], "back": false}));
    w.say(json!({"type": "undoPoints", "threadId": "c0", "turns": {"t0": {"files": 1, "show": []}}}));
    w.settle();
    w.shot("undone");
    assert_eq!(ids(&w), ["u0", "a0", "changed-t0", "u1", "a1"]);
    assert!(w.find("Put back again").is_some());
    w.app.see_changes("t0");
    w.say(json!({"type": "changes", "threadId": "c0", "turnId": "t0", "diff": "diff --git a/x b/x\n@@ -1 +1 @@\n-old\n+new", "cut": false}));
    w.settle();
    w.shot("diff");
    assert!(w.app.panel == Some(Panel::More(Sheet::Changes)));
}

#[test]
fn a_message_takes_its_skills_along() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    (w.app.more.research, w.app.more.picked) = (true, vec!["weekly".into()]);
    w.app.draft = "Compare the two".into();
    w.settle();
    w.shot("chips");
    w.sent();
    w.app.submit();
    let m = w.sent_op("send").pop().expect("sent");
    assert_eq!((&m["skills"], &m["think"]), (&json!(["weekly", "deep-research"]), &json!("deep")));
    assert!(!w.app.more.research && w.app.more.picked.is_empty(), "only for one message");
    let m = model::parse(&json!({"type": "event", "method": "item/started", "params": {"threadId": "c0", "turnId": "x", "item": {"type": "userMessage", "id": "u", "content": [{"type": "text", "text": "a"}, {"type": "skill", "name": "weekly"}]}}}));
    if let Some(model::Incoming::Item(_, i)) = m {
        assert!(matches!(i.kind, model::Kind::User { pictures: 0, .. }));
    }
}

/// The plan of a deep research stands at the end of the chat and waits for Start.
#[test]
fn a_research_waits_for_start() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(6);
    let say = |plan: Value| json!({"type": "research", "threadId": "c0", "plan": plan});
    w.say(say(json!({"state": "planning", "steps": null})));
    w.settle();
    w.shot("research-planning");
    assert!(w.find("Making a plan…").is_some());
    let steps = ["Look up how much caffeine a cup has", "Compare studies on sleep from the last ten years, also those that found nothing, and say how large they were", "Find out what sleep doctors advise"];
    w.say(say(json!({"state": "ready", "title": "Green tea and sleep", "steps": steps})));
    w.settle();
    w.shot("research-ready");
    assert!(w.app.following && w.find("Green tea and sleep").is_some());
    w.sent();
    let at = w.find("Start research").expect("the button is on the screen");
    w.click_seen(at);
    assert_eq!(w.sent_op("researchStart")[0]["threadId"], "c0");
    w.say(say(json!({"state": "running", "title": "Green tea and sleep", "steps": steps, "searches": 3, "pages": 1, "now": "caffeine in green tea"})));
    w.settle();
    w.shot("research-running");
    assert!(w.find("3 searches  ·  1 page read").is_some() && w.find("Start research").is_none());
    w.say(json!({"type": "research", "threadId": "other", "plan": null}));
    assert!(!w.app.more.study.is_null(), "another chat's box is not this one's");
    w.say(say(Value::Null));
    w.settle();
    assert!(w.find("Green tea and sleep").is_none());
}

/// What was saved to memory stands below the message it came from, and moves up with the chat.
#[test]
fn saved_to_memory() {
    let mut w = Window::new();
    w.chats(2);
    let turn = |n: usize| json!({"id": format!("t{n}"), "items": [{"type": "userMessage", "id": format!("u{n}"), "content": [{"type": "text", "text": format!("Message {n}")}]}, {"type": "agentMessage", "id": format!("a{n}"), "text": "An answer."}]});
    let open = json!({"type": "thread", "thread": {"id": "c0", "name": "Hi 0", "cwd": "C:\\x", "turns": [turn(1), turn(2)]}, "busy": false, "earlier": null});
    let note = |thread: &str, turn: Option<&str>, id: &str| json!({"type": "remembered", "threadId": thread, "turnId": turn, "id": id, "text": format!("Fact {id}")});
    let order = |w: &Window| w.app.above.iter().chain(&w.app.entries).map(|e| e.item.id.clone()).collect::<Vec<_>>();
    w.app.open("c0");
    w.say(open.clone());
    w.say(note("c0", Some("t1"), "m1")); // before the first picture of the chat
    w.settle();
    w.say(note("c0", None, "m2")); // an older server
    w.say(note("c0", Some("t2"), "m3"));
    w.say(note("c0", Some("t2"), "m3")); // told twice
    w.say(note("c1", Some("t2"), "m4")); // another chat
    w.say(note("c0", Some("t0"), "m5")); // not loaded
    w.settle();
    assert_eq!(order(&w), ["u1", "note-m1", "a1", "u2", "note-m2", "note-m3", "a2"]);
    w.shot("m1-saved");
    let e = w.app.entries.iter().find(|e| e.item.id == "note-m1").unwrap();
    assert!((e.height - 42.).abs() < 1., "{}", e.height);
    w.say(open); // after a reconnect the server tells them again
    w.say(note("c0", Some("t1"), "m1"));
    w.settle();
    assert_eq!(order(&w), ["u1", "note-m1", "a1", "u2", "a2"]);
}

#[test]
fn pictures_of_the_list() {
    let mut w = Window::new();
    w.chats(9);
    w.open_chat(2);
    w.hover(600., 400.);
    w.shot("s1-older-server");
    w.say(json!({"type": "pins", "chats": ["c4", "c2"], "folders": ["C:\\Projects\\lamp"], "files": ["k3"]}));
    w.settle();
    w.shot("s1-chat");
    w.click(60., 67.);
    w.hover(600., 400.);
    w.shot("s1-images");
    w.click(60., 107.);
    w.say(json!({"type": "library", "items": (0..5).map(|n| json!({"id": format!("k{n}"), "kind": "file", "name": format!("notes {n}.txt"), "size": 900, "at": 1_798_000_000})).collect::<Vec<_>>()}));
    w.settle();
    w.hover(600., 700.);
    w.shot("s1-library");
    w.click_with(pos2(60., FIRST + 60.), PointerButton::Secondary);
    w.settle();
    w.shot("s1-menu");
    w.key(Key::Escape);
    w.app.panel = Some(Panel::Delete { id: "c1".into(), name: "Hi 1".into() });
    w.settle();
    w.shot("s1-delete");
    w.app.choose_folder();
    w.say(json!({"type": "dirs", "path": "", "parent": null, "folders": ["C:\\", "D:\\"], "shortcuts": ["C:\\Projects\\lamp", "C:\\Users\\me"]}));
    w.settle();
    w.shot("s1-folders");
    w.app.panel = None;
    w.app.page = Page::Chat;
    w.app.settings.sidebar = false;
    w.settle();
    w.settle();
    w.shot("s1-closed");
}

/// Whatever happens in a chat and to the window: some of its messages are always on the screen, without anyone having to scroll.
#[test]
fn a_chat_is_never_an_empty_page() {
    let runs = std::env::var("ONYX_RUNS").ok().and_then(|n| n.parse().ok()).unwrap_or(6u64);
    let mut lost = Vec::new();
    let first = std::env::var("ONYX_FIRST").ok().and_then(|n| n.parse().ok()).unwrap_or(1u64);
    for seed in first..first + runs {
        let mut x = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15);
        let mut dice = move |n: u64| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x % n
        };
        let mut w = Window::new();
        w.app.settings.sidebar = false; // in a narrow window it lies over the chat
        w.chats(3);
        let words = |n: u64, id: &str| (0..n).map(|i| format!("{id} line {i} with some words that fill a line or two of the window")).collect::<Vec<_>>().join("\n\n");
        let page = |from: u64, to: u64, busy: bool, earlier: Value| {
            let turns: Vec<Value> = (from..to).map(|t| json!({"id": format!("t{t}"), "items": [
                {"type": "userMessage", "id": format!("u{t}"), "content": [{"type": "text", "text": format!("question {t}")}]},
                {"type": "agentMessage", "id": format!("a{t}"), "text": words(1 + t * 7 % 40, "answer")}]})).collect();
            json!({"type": "thread", "thread": {"id": "c0", "name": "Hi 0", "cwd": "C:\\x", "turns": turns}, "busy": busy, "earlier": earlier})
        };
        let mut turn = 60;
        w.app.pending_opens = 1;
        w.say(page(20, turn, false, json!("more")));
        w.settle();
        w.dark = (0, 0);
        let (mut item, mut log) = (0, Vec::new());
        for step in 0..60 {
            let event = |method: &str, params: Value| {
                let mut params = params;
                params["threadId"] = "c0".into();
                json!({"type": "event", "method": method, "params": params})
            };
            let what = dice(16);
            log.push(what);
            match what {
                0 => {
                    turn += 1;
                    w.say(event("turn/started", json!({})));
                    w.say(event("item/completed", json!({"turnId": format!("t{turn}"), "item": {"type": "userMessage", "id": format!("u{turn}"), "content": [{"type": "text", "text": "go on"}]}})));
                }
                1 | 2 => {
                    item += 1;
                    let id = format!("s{item}");
                    w.say(event("item/agentMessage/delta", json!({"itemId": id, "delta": words(dice(60), "part")})));
                    for _ in 0..dice(6) {
                        w.frame(vec![]);
                    }
                    w.say(event("item/completed", json!({"turnId": format!("t{turn}"), "item": {"type": "agentMessage", "id": id, "text": words(dice(60), "whole")}})));
                }
                3 | 4 => {
                    item += 1;
                    let tool = |status: &str, out: String| json!({"turnId": format!("t{turn}"), "item": {"type": "commandExecution", "id": format!("s{item}"), "command": "dir", "status": status, "aggregatedOutput": out}});
                    w.say(event("item/started", tool("inProgress", String::new())));
                    w.say(event("item/commandExecution/outputDelta", json!({"itemId": format!("s{item}"), "delta": words(dice(90), "out")})));
                    for _ in 0..dice(8) {
                        w.frame(vec![]);
                    }
                    w.say(event("item/completed", tool("completed", words(3, "out"))));
                }
                5 => w.say(event("turn/completed", json!({"turn": {"status": "completed"}}))),
                6 => w.size = vec2(500. + dice(1400) as f32, 420. + dice(900) as f32),
                7 => {
                    // minimized and back
                    let size = std::mem::replace(&mut w.size, [vec2(0., 0.), vec2(160., 28.), vec2(1., 1.)][dice(3) as usize]);
                    for _ in 0..1 + dice(12) {
                        w.frame(vec![]);
                    }
                    w.size = size;
                }
                8 | 9 => {
                    let at = pos2(w.size.x * 0.65, w.size.y * 0.4);
                    let far = [60., 700., 4000., -500., -9000.][dice(5) as usize];
                    for _ in 0..4 {
                        w.frame(vec![Event::PointerMoved(at), Event::MouseWheel { unit: egui::MouseWheelUnit::Point, delta: vec2(0., far), modifiers: Modifiers::NONE, phase: egui::TouchPhase::Move, source: egui::MouseWheelSource::Wheel }]);
                    }
                }
                10 => {
                    // the connection came back
                    w.app.pending_opens = 1;
                    let from = [20, 40, turn - 1][dice(3) as usize];
                    let busy = dice(2) == 0;
                    w.say(page(from, turn + 1, busy, json!("more")));
                }
                11 => {
                    let turns: Vec<Value> = page(0, 20, false, Value::Null)["thread"]["turns"].as_array().unwrap().clone();
                    w.say(json!({"type": "earlier", "threadId": "c0", "turns": turns, "earlier": null}));
                }
                12 => {
                    // back to an earlier message, which is then sent again
                    let to = turn - dice(8).min(turn - 45);
                    w.say(json!({"type": "reverted", "threadId": "c0", "turnId": format!("t{to}")}));
                }
                13 => w.app.glide = Some((std::time::Instant::now(), w.app.offset)),
                14 => {
                    // the other version of a message, and back
                    for busy in [false, dice(2) == 0] {
                        w.app.open("c0");
                        w.app.pending_opens = 1;
                        w.say(page(20 + dice(30), turn + 1, busy, json!("more")));
                        w.frame(vec![]);
                    }
                    w.dark = (0, 0);
                }
                _ => w.app.to_bottom = true,
            }
            for _ in 0..1 + dice(5) {
                w.frame(vec![]);
            }
            // a window only draws again when it asked for it
            let mut calm = 0;
            while calm < 40 && w.ctx.has_requested_repaint() {
                w.frame(vec![]);
                calm += 1;
            }
            let dark = std::mem::take(&mut w.dark);
            if dark.1 > 1 || !w.chat_seen() {
                w.shot(&format!("empty-{seed}-{step}"));
                lost.push(format!("run {seed} step {step} dark {dark:?} size {:?} offset {} of {} after {:?}", w.size, w.app.offset, w.app.entries.iter().map(|e| e.height).sum::<f32>(), &log[log.len().saturating_sub(5)..]));
                break;
            }
        }
    }
    assert!(lost.is_empty(), "{} of {runs}:\n{}", lost.len(), lost.join("\n"));
}

/// Draws what the window would show, without a window.
mod paint {
    use eframe::egui::{self, Color32, epaint::{ImageData, Primitive, Vertex}};
    use std::collections::HashMap;

    #[derive(Default)]
    pub struct Paper {
        textures: HashMap<egui::TextureId, egui::ColorImage>,
        shapes: Vec<egui::epaint::ClippedShape>,
        pub words: Vec<(String, egui::Pos2)>,
    }

    impl Paper {
        pub fn take(&mut self, _: &egui::Context, mut out: egui::FullOutput) {
            for (id, delta) in std::mem::take(&mut out.textures_delta.set).into_iter().flat_map(|(id, all)| all.into_iter().map(move |d| (id, d))) {
                let ImageData::Color(new) = delta.image;
                match delta.pos {
                    None => drop(self.textures.insert(id, (*new).clone())),
                    Some([x, y]) => {
                        let old = self.textures.get_mut(&id).expect("a texture to change");
                        let [w, h] = new.resolution();
                        for row in 0..h {
                            for col in 0..w {
                                old[(x + col, y + row)] = new[(col, row)];
                            }
                        }
                    }
                }
            }
            self.shapes = out.shapes;
            self.words.clear();
            for s in &self.shapes {
                read(&s.shape, s.clip_rect, &mut self.words);
            }
        }

        pub fn save(&self, ctx: &egui::Context, size: egui::Vec2, to: &std::path::Path) {
            let (w, h) = (size.x as usize, size.y as usize);
            let mut page = vec![[0f32; 3]; w * h];
            for part in ctx.tessellate(self.shapes.clone(), 1.) {
                let Primitive::Mesh(mesh) = part.primitive else { continue };
                let Some(texture) = self.textures.get(&mesh.texture_id) else { continue };
                let clip = part.clip_rect;
                for three in mesh.indices.chunks_exact(3) {
                    triangle(&mut page, w, h, clip, texture, [0, 1, 2].map(|n| &mesh.vertices[three[n] as usize]));
                }
            }
            let bytes = page.into_iter().flatten().map(|v| v.clamp(0., 255.) as u8).collect();
            image::RgbImage::from_raw(w as u32, h as u32, bytes).unwrap().save(to).unwrap();
        }
    }

    fn read(shape: &egui::Shape, clip: egui::Rect, out: &mut Vec<(String, egui::Pos2)>) {
        match shape {
            egui::Shape::Vec(all) => all.iter().for_each(|s| read(s, clip, out)),
            egui::Shape::Text(t) => {
                let (all, seen) = (t.visual_bounding_rect(), t.visual_bounding_rect().intersect(clip));
                if clip.contains(all.center()) || (seen.height() > 40. && seen.width() > 0.) {
                    out.push((t.galley.job.text.clone(), if clip.contains(all.center()) { all.center() } else { seen.center() }));
                }
            }
            _ => {}
        }
    }

    fn triangle(page: &mut [[f32; 3]], w: usize, h: usize, clip: egui::Rect, texture: &egui::ColorImage, [a, b, c]: [&Vertex; 3]) {
        let area = (b.pos - a.pos).rot90().dot(c.pos - a.pos);
        if area == 0. {
            return;
        }
        let bounds = egui::Rect::from_points(&[a.pos, b.pos, c.pos]).intersect(clip);
        let range = |from: f32, to: f32, most: usize| (from - 0.5).ceil().max(0.) as usize..((to - 0.5).ceil().max(0.) as usize).min(most);
        for y in range(bounds.top(), bounds.bottom(), h) {
            for x in range(bounds.left(), bounds.right(), w) {
                let p = egui::pos2(x as f32 + 0.5, y as f32 + 0.5);
                let part = |from: egui::Pos2, to: egui::Pos2| (to - from).rot90().dot(p - from) / area;
                let (u, v) = (part(c.pos, a.pos), part(a.pos, b.pos));
                let t = 1. - u - v;
                if u < 0. || v < 0. || t < 0. || (u == 0. && area < 0.) || (v == 0. && area < 0.) || (t == 0. && area < 0.) {
                    continue;
                }
                let mix = |f: fn(&Vertex) -> f32| f(a) * t + f(b) * u + f(c) * v;
                let texel = sample(texture, mix(|v| v.uv.x), mix(|v| v.uv.y));
                let color = [mix(|v| v.color.r() as f32), mix(|v| v.color.g() as f32), mix(|v| v.color.b() as f32), mix(|v| v.color.a() as f32)];
                let over = std::array::from_fn::<f32, 4, _>(|n| color[n] * texel[n] / 255.);
                let under = &mut page[y * w + x];
                for n in 0..3 {
                    under[n] = over[n] + under[n] * (1. - over[3] / 255.);
                }
            }
        }
    }

    fn sample(t: &egui::ColorImage, u: f32, v: f32) -> [f32; 4] {
        let [w, h] = t.resolution();
        let (x, y) = ((u * w as f32 - 0.5).max(0.), (v * h as f32 - 0.5).max(0.));
        let (x0, y0) = ((x as usize).min(w - 1), (y as usize).min(h - 1));
        let (x1, y1) = ((x0 + 1).min(w - 1), (y0 + 1).min(h - 1));
        let (fx, fy) = (x - x0 as f32, y - y0 as f32);
        let get = |x: usize, y: usize| { let c: Color32 = t[(x, y)]; c.to_array().map(f32::from) };
        let (a, b, c, d) = (get(x0, y0), get(x1, y0), get(x0, y1), get(x1, y1));
        std::array::from_fn(|n| (a[n] * (1. - fx) + b[n] * fx) * (1. - fy) + (c[n] * (1. - fx) + d[n] * fx) * fy)
    }
}

#[test]
fn only_what_was_pasted_becomes_a_card() {
    use crate::paste::{Part::*, Pastes, parts, plain};
    let typed = "word ".repeat(900); // long, but typed
    assert_eq!(parts(&typed), [Typed(typed.trim())]);
    let mut p = Pastes::default();
    let (a, b) = ("first ".repeat(80), "second\n".repeat(9));
    let (x, y) = (p.add(a.clone()), p.add(b.clone()));
    let draft = format!("Compare {x} with {y} please");
    let sent = p.unfold(&draft);
    assert_eq!(parts(&sent), [Typed("Compare"), Pasted(&a), Typed("with"), Pasted(&b), Typed("please")]);
    assert_eq!(plain(&sent), format!("Compare {a} with {b} please"));
    assert_eq!(parts(&p.unfold(&x)), [Pasted(&a)]);
    let mut again = Pastes::default();
    let folded = again.fold(&sent);
    assert!(folded.starts_with("Compare [Pasted text #1") && folded.ends_with("please"));
    assert_eq!(again.unfold(&folded), sent);
    // one Backspace behind a sign takes all of it
    assert_eq!(p.mend(&draft), None);
    let less = draft.replacen("characters] with", "characters with", 1);
    assert_eq!(p.mend(&less), Some((format!("Compare  with {y} please"), 8)));
    let typed = format!("Compare  with {y} please!");
    assert_eq!(p.mend(&typed), None);
}


#[test]
fn a_plan_ticks_itself_off_with_helpers() {
    let mut w = Window::new();
    w.chats(2);
    w.open_chat(2);
    w.say(json!({"type": "projects", "usual": "C:\\p", "projects": [{"id": "p1", "name": "Tea shop", "folder": "C:\\p\\Tea shop", "about": "", "chats": ["c1"], "there": true}]}));
    let helper = json!({"id": "h1", "name": "Ada", "role": "coder", "task": "Write the style sheet", "state": "working", "doing": "Running a command", "steps": 3, "since": 1, "until": null, "result": ""});
    let plan = json!([{"text": "Read the notes", "state": "done"}, {"text": "Write the page", "state": "now"}, {"text": "Check it in the browser", "state": "open"}]);
    w.say(json!({"type": "work", "threadId": "c0", "part": true, "turns": {"t1": {"plan": plan, "helpers": [helper]}}}));
    w.settle();
    w.app.working = true;
    w.app.thought = "The page needs a heading first".into();
    w.settle();
    w.shot("work-live");
    assert!(w.find("The page needs a heading first").unwrap().y > w.find("Check it in the browser").unwrap().y, "the thinking line is the last one");
    assert!(w.find("Write the page").is_some() && w.find("Ada").is_some());
    w.app.working = false;
    w.settle();
    w.shot("work-done");
    assert!(w.find("1 of 3 steps done").is_some());
    let long = "A line that was pasted from somewhere.\\n".repeat(12);
    let sign = w.app.pastes.add(long);
    w.app.draft = format!("Look at {sign} and tell me what is wrong with it");
    w.settle();
    w.shot("paste-box");
    let sent = w.app.pastes.unfold(&w.app.draft);
    w.app.draft.clear();
    w.say(json!({"type": "event", "method": "item/completed", "params": {"threadId": "c0", "turnId": "t9", "item": {"type": "userMessage", "id": "u9", "content": [{"type": "text", "text": sent}]}}}));
    w.settle();
    w.shot("paste-sent");
    let at = w.find("Tea shop").expect("the project is in the list");
    w.click_seen(at);
    assert_eq!(w.sent_op("projectOpen")[0]["id"], "p1");
    w.settle();
    w.shot("project-open");
    w.app.make_project(None);
    w.settle();
    w.shot("project-new");
}

/// A click on a note opens the whole of it in a roomy box; Enter saves, Escape goes back to the list.
#[test]
fn note_editor() {
    let mut w = Window::new();
    w.chats(1);
    let long = "I run a small tea shop by the harbour, open from Tuesday to Saturday, and I like short answers with prices in dollars. My suppliers write in German.";
    w.say(json!({"type": "memory", "on": true, "notes": [{"id": "n1", "text": long, "at": 1_798_000_000, "by": "you", "chat": ""}]}));
    w.app.panel = Some(Panel::Memory);
    w.settle();
    let at = w.find(long).expect("the note is in the list");
    w.click_seen(at);
    w.settle();
    w.shot("n1-note");
    assert!(w.find("Edit note").is_some());
    w.frame(vec![Event::Text(" Thanks.".into())]);
    w.key(Key::Enter);
    w.settle();
    let sent = w.sent_op("memorySet");
    assert_eq!(sent.len(), 1);
    assert_eq!((sent[0]["id"].as_str(), sent[0]["text"].as_str().map(|t| t.contains(" Thanks.") && !t.contains('\n'))), (Some("n1"), Some(true)));
    assert!(w.find("Edit note").is_none());
    let at = w.find(long).unwrap();
    w.click_seen(at);
    w.settle();
    w.key(Key::Escape);
    w.settle();
    assert!(w.find("Edit note").is_none() && w.app.panel == Some(Panel::Memory));
    assert!(w.sent_op("memorySet").is_empty());
}

/// Beside a chat: the tabs of the browser, the code while it is written, and files.
#[test]
fn desk_tabs_code_and_files() {
    let mut w = Window::new();
    w.chats(1);
    w.pins();
    w.open_chat(1);
    let pages = json!([{"id": 1, "url": "https://example.com/", "title": "Example", "on": true}, {"id": 2, "url": "https://iana.org/", "title": "", "on": false}]);
    w.say(json!({"type": "browser", "threadId": "c0", "open": true, "url": "https://accounts.google.com/", "title": "Example", "doing": "", "problem": "", "control": "ai", "tabs": pages, "signin": "google"}));
    w.app.settings.browser = true;
    w.settle();
    w.sent();
    w.shot("desk-page");
    let at = w.find("Sign in in a window").expect("Google gets an ordinary window");
    w.click_seen(at);
    assert_eq!(w.sent_op("signin")[0]["id"], "google");
    let at = w.find("iana.org").expect("the second page has a tab");
    w.click_seen(at);
    assert!(w.sent().iter().any(|m| m["do"] == "pickTab" && m["id"] == 2));
    let at = w.find("Live code").unwrap();
    w.click_seen(at);
    assert_eq!(w.sent_op("watchCode")[0]["on"], true);
    w.app.working = true;
    w.say(json!({"type": "coding", "threadId": "c0", "id": 7, "title": "Editing main.rs", "path": "C:\\x\\main.rs", "what": "code", "done": false, "keep": 0, "first": true, "lines": ["fn main() {", "    let old = 1;"], "marks": " -"}));
    w.say(json!({"type": "coding", "threadId": "c0", "id": 7, "title": "Editing main.rs", "path": "C:\\x\\main.rs", "what": "code", "done": false, "keep": 1, "first": false, "lines": ["    let new = \"two\"; // better", "}"], "marks": "+ "}));
    w.settle();
    w.shot("desk-code");
    w.app.working = false;
    let at = w.find("Editing main.rs").expect("the code is there");
    w.click_seen(at);
    assert_eq!(w.sent_op("look").last().unwrap()["path"], "C:\\x\\main.rs");
    w.say(json!({"type": "look", "threadId": "c0", "path": "C:\\x\\main.rs", "name": "main.rs", "folder": false, "kind": "text", "size": 20, "text": "fn main() {\n    println!(\"hi\");\n}\n", "cut": false}));
    w.settle();
    w.shot("desk-file");
    assert!(w.find("main.rs").is_some(), "its tab has come into view");
    let at = w.find("Files").unwrap();
    w.click_seen(at);
    w.say(json!({"type": "look", "threadId": "c0", "path": "C:\\x", "name": "x", "folder": true, "up": null, "recent": ["C:\\x\\main.rs"], "items": [{"name": "src", "folder": true, "size": 0, "kind": "folder"}, {"name": "film.mp4", "folder": false, "size": 4200000, "kind": "video"}]}));
    w.settle();
    w.shot("desk-files");
    assert!(w.find("film.mp4").is_some() && w.find("Written by Onyx").is_some());
    let at = w.find("Sub-agents").expect("sub-agents have a tab");
    w.click_seen(at);
    assert!(w.find("No sub-agents yet").is_some());
    let done = json!({"id": "h1", "name": "Cicero", "role": "reader", "brief": "Look up the makers", "state": "done", "steps": 3, "since": 100, "until": 225, "result": "Found four makers.", "report": "1. **Axon** has its own number.\n2. Others share one.", "log": [{"text": "Searching the web", "state": "done"}, {"text": "Using web fetch", "state": "bad"}]});
    let busy = json!({"id": "h2", "name": "Ada", "role": "coder", "brief": "Write the test for Detector.h and run it.", "state": "working", "doing": "Writing detector_test.cpp", "steps": 2, "since": 300, "log": [{"text": "Reading Detector.h", "state": "done"}, {"text": "Writing detector_test.cpp", "state": "now"}]});
    w.say(json!({"type": "work", "threadId": "c0", "part": true, "turns": {"t1": {"helpers": [done, busy]}}}));
    w.app.working = true;
    w.settle();
    w.shot("desk-agents");
    assert!(w.find("Sub-agents · 1").is_some() && w.find("Reading Detector.h").is_some() && w.find("Found four makers.").is_some());
    let at = w.find("Cicero").unwrap();
    w.click_seen(at);
    w.settle();
    w.shot("desk-agents-open");
    assert!(w.find("Look up the makers").is_some(), "a click unfolds what it did");
    w.app.working = false;
    w.app.settings.browser = false;
    w.settle();
}

/// The project folder opens from the folder button, and only a folder of this computer can.
#[test]
fn only_folders_here_can_be_opened() {
    let here = std::env::temp_dir();
    assert!(crate::host::is_folder(here.to_str().unwrap()));
    let file = std::env::current_exe().unwrap();
    for no in [file.to_str().unwrap(), "\\\\server\\share", "", "C:\\not there at all", "/Users/anna/boat", "https://example.com"] {
        assert!(!crate::host::is_folder(no), "{no}");
        assert!(crate::host::show_folder(no).is_err(), "{no}");
    }
    let mut w = Window::new();
    let folder = here.to_str().unwrap();
    w.say(json!({"type": "threads", "threads": [{"id": "c0", "name": "Hi 0", "cwd": folder, "updatedAt": 1}, {"id": "c1", "name": "Mac", "cwd": folder, "updatedAt": 2, "home": {"id": "mac", "name": "Mac", "online": true}}], "busy": [], "waiting": [], "unread": []}));
    for (id, can) in [("c0", true), ("c1", false)] {
        w.say(json!({"type": "thread", "busy": false, "thread": {"id": id, "name": "x", "cwd": folder, "turns": []}}));
        assert_eq!(w.app.folder_is_here(), can, "{id}");
    }
}

#[test]
fn stop_asks_when_held_and_continues_a_paused_chat() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    w.app.working = true;
    w.settle();
    w.sent();
    // the round button is the last thing in the row of the message box
    let button = w.ctx.data(|d| d.get_temp::<Pos2>(egui::Id::unique("send-place"))).expect("the button was drawn");
    let press = |pressed| Event::PointerButton { pos: button, button: PointerButton::Primary, pressed, modifiers: Modifiers::NONE };
    w.frame(vec![Event::PointerMoved(button)]);
    w.frame(vec![Event::PointerMoved(button)]);
    w.frame(vec![press(true)]);
    w.settle();
    w.shot("pause-menu");
    w.frame(vec![press(false)]);
    w.settle();
    assert!(w.sent().is_empty(), "holding only asks");
    let pause = w.find_last("Pause").expect("the question");
    w.click_seen(pause);
    w.settle();
    let sent = w.sent();
    assert_eq!((sent.len(), &sent[0]["op"], &sent[0]["on"]), (1, &json!("pause"), &json!(true)));
    assert!(w.find("Pause").is_none(), "the question is gone");

    w.say(json!({"type": "paused", "chats": ["c0"]}));
    w.settle();
    w.shot("paused");
    assert_eq!(w.app.doing().as_deref(), Some("Paused"));
    w.click_seen(button);
    let sent = w.sent();
    assert_eq!((sent.len(), &sent[0]["op"], &sent[0]["on"]), (1, &json!("pause"), &json!(false)));

    w.say(json!({"type": "paused", "chats": []}));
    w.settle();
    w.click_seen(button);
    let sent = w.sent();
    assert_eq!((sent.len(), &sent[0]["op"]), (1, &json!("stop")));
}

#[test]
fn a_card_asks_one_question_after_the_other() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    let options = json!([{"label": "Python (Recommended)", "description": "Runs almost everywhere"}, {"label": "Rust", "description": "Fast, one program file"}, {"label": "Go", "description": "Simple and quick to build"}]);
    let places = json!([{"label": "Desktop", "description": "Easy to find"}, {"label": "This folder", "description": ""}]);
    let questions = json!([{"id": "lang", "header": "Language", "question": "Which language should the script be in?", "options": options}, {"id": "where", "header": "Place", "question": "Where should it go?", "options": places}]);
    w.say(json!({"type": "ask", "key": "7", "method": "item/tool/requestUserInput", "params": {"threadId": "c0", "itemId": "i", "questions": questions}}));
    w.settle();
    w.shot("card");
    w.sent();
    let rust = w.find("Rust").expect("an option");
    w.click_seen(rust);
    w.settle();
    assert!(w.sent().is_empty(), "one is still open");
    w.shot("card-second");
    let field = w.find("Other: write your own answer").expect("the own answer");
    w.click_seen(field);
    w.frame(vec![Event::Text("On the server".into())]);
    w.settle();
    let submit = w.find("Submit").expect("the button");
    w.click_seen(submit);
    let sent = w.sent();
    assert_eq!((sent.len(), &sent[0]["op"], &sent[0]["ok"], &sent[0]["answers"]), (1, &json!("answer"), &json!(true), &json!({"lang": ["Rust"], "where": ["On the server"]})));
    w.settle();
    assert!(w.find("Submit").is_none(), "the card is gone");
}

#[test]
fn quick_answers_are_sent_with_one_click() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    w.say(json!({"type": "quick", "threadId": "c0", "answers": ["Yes, add tests", "No, leave it"]}));
    w.settle();
    w.shot("quick");
    w.sent();
    let yes = w.find("Yes, add tests").expect("the button");
    w.click_seen(yes);
    let sent = w.sent();
    assert!(sent.iter().any(|m| m["op"] == "send" && m["text"] == "Yes, add tests"), "{sent:?}");
    w.settle();
    assert!(w.find("No, leave it").is_none(), "they go with the answer");
}

#[test]
fn animations_do_not_depend_on_windows() {
    assert!(!crate::win::calm());
}

#[test]
fn a_search_shows_where_it_was_said() {
    let mut w = Window::new();
    w.chats(2);
    w.pins();
    w.app.search = "crackers".into();
    w.app.search_chats(&w.ctx);
    std::thread::sleep(std::time::Duration::from_millis(270));
    w.app.search_chats(&w.ctx);
    w.say(json!({"type": "threads", "search": "crackers", "threads": [{"id": "old", "name": "Snacks for the party", "cwd": "C:\\x", "updatedAt": 5, "found": "…which crackers go with brie…"},
        {"id": "c1", "name": "Hi 1", "cwd": "C:\\x", "updatedAt": 9, "found": "I like crackers"}]}));
    w.settle();
    w.shot("found");
    assert!(w.find("Snacks for the party").is_some() && w.find("…which crackers go with brie…").is_some());
    assert!(w.find("I like crackers").is_some(), "also for a chat that was loaded");
    assert!(w.find("Hi 0").is_none());
}

#[test]
fn a_new_title_is_written_letter_by_letter() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    w.say(json!({"type": "renamed", "threadId": "c0", "name": "Saving money on groceries", "made": true}));
    std::thread::sleep(std::time::Duration::from_millis(200));
    w.frame(vec![]);
    let half = w.paper.words.iter().find(|t| t.0.ends_with(" ●")).map(|t| t.0.clone()).expect("it is being written");
    assert!(half.starts_with("Savi") && half.chars().count() < 25, "{half}");
    w.shot("title-half");
    std::thread::sleep(std::time::Duration::from_millis(800));
    assert_eq!(w.spots("Saving money on groceries").len(), 2, "in the list and on top");
    w.say(json!({"type": "renamed", "threadId": "c0", "name": "Mine"}));
    assert_eq!(w.spots("Mine").len(), 1, "a name you give is there at once");
}

#[test]
fn a_picture_is_made_small_before_it_is_sent() {
    let big = image::RgbImage::from_fn(4000, 3000, |x, y| image::Rgb([(x % 256) as u8, (y % 256) as u8, 90]));
    let mut data = Vec::new();
    image::codecs::jpeg::JpegEncoder::new(&mut data).encode_image(&big).unwrap();
    let (small, look) = crate::net::shrink(&data).expect("a picture");
    let back = image::load_from_memory(&small).unwrap();
    assert_eq!((back.width(), back.height(), look.resolution()), (1600, 1200, [120, 90]));
    assert!(small.len() * 2 < data.len());
    let mut clear = Vec::new();
    image::DynamicImage::ImageRgba8(image::RgbaImage::new(50, 40)).write_to(&mut std::io::Cursor::new(&mut clear), image::ImageFormat::Png).unwrap();
    let back = image::load_from_memory(&crate::net::shrink(&clear).unwrap().0).unwrap().to_rgb8();
    assert!(back.get_pixel(20, 20).0.iter().all(|c| *c > 250), "clear parts turn white");
    assert!(crate::net::shrink(b"RIFF....WEBP").is_none(), "the PC reads the others");
}

#[test]
fn a_message_leaves_before_its_picture_is_there() {
    let mut w = Window::new();
    w.chats(2);
    w.open_chat(1);
    let tell = |w: &mut Window, e| { let ctx = w.ctx.clone(); w.app.handle(e, &ctx); };
    let going = |ticket| crate::app::Attachment { ticket, ..Default::default() };
    w.app.attachments.push(going(900));
    w.app.draft = "What is this?".into();
    w.app.submit();
    assert!(w.sent_op("send").is_empty() && w.app.draft.is_empty() && w.app.attachments.is_empty(), "it has left the box");
    w.app.draft = "And this comes after it".into();
    w.app.submit();
    tell(&mut w, crate::net::Event::Preview { ticket: 900, image: egui::ColorImage::filled([90, 60], egui::Color32::LIGHT_BLUE) });
    tell(&mut w, crate::net::Event::Progress { ticket: 900, share: 0.42 });
    w.settle();
    w.shot("picture-going");
    tell(&mut w, crate::net::Event::Uploaded { ticket: 900, name: Err("The upload did not go through.".into()) });
    w.settle();
    w.shot("picture-failed");
    assert!(w.sent_op("send").is_empty(), "nothing overtakes it");
    let again = w.find("Try again").expect("another try");
    w.click_seen(again);
    assert!(w.app.outgoing[0].trouble().is_none());
    let chat = w.app.outgoing[0].thread.clone();
    w.app.open("c0"); // another chat is looked at meanwhile
    tell(&mut w, crate::net::Event::Uploaded { ticket: 900, name: Ok("a.jpg".into()) });
    let sent = w.sent_op("send");
    assert_eq!(sent.len(), 2);
    assert_eq!((&sent[0]["images"], &sent[0]["threadId"], &sent[1]["text"]), (&json!(["a.jpg"]), &json!(chat), &json!("And this comes after it")));
    w.say(json!({"type": "event", "method": "item/completed", "params": {"threadId": chat, "item": {"type": "userMessage", "id": "u9", "content": [{"type": "text", "text": "What is this?"}]}}}));
    assert!(w.app.outgoing.is_empty(), "the chat shows it now");
}

#[test]
fn administrator_rights_need_a_yes() {
    let mut w = Window::new();
    w.size = vec2(1100., 2600.);
    w.say(json!({"type": "settings", "defaultModel": "coding", "rights": {"browser": "folder", "web": true, "helpers": true, "delete": true, "install": false, "system": true, "close": true, "control": true, "admin": "off"}}));
    w.app.panel = Some(Panel::Settings);
    w.settle();
    w.sent();
    let row = w.find("Delete files").expect("the choice");
    w.click_seen(row);
    let m = w.sent_op("settings").pop().expect("it is told");
    assert_eq!((&m["rights"]["delete"], &m["rights"]["install"], m["rights"].get("admin")), (&json!(false), &json!(false), None));
    let free = w.find_last("Without asking").expect("the choice");
    w.click_seen(free);
    w.settle();
    w.shot("admin");
    assert!(w.sent_op("settings").is_empty(), "first it asks");
    let yes = w.find("Allow without asking").expect("the question");
    w.click_seen(yes);
    assert_eq!(w.sent_op("settings").pop().expect("then it is told")["rights"], json!({"admin": "free"}));
}

#[test]
fn a_start_shows_how_far_it_is() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(1);
    let ctx = w.ctx.clone();
    w.app.handle(crate::net::Event::Power { state: "starting".into(), problem: String::new(), percent: Some(62), restart: false }, &ctx);
    w.settle();
    w.shot("starting");
    assert!(w.find("Starting Onyx… 62%").is_some());
    w.app.handle(crate::net::Event::Power { state: "closing".into(), problem: String::new(), percent: None, restart: true }, &ctx);
    assert!(w.find("Restarting…").is_some());
    w.app.handle(crate::net::Event::Connected, &ctx);
    w.size = vec2(1100., 2600.);
    w.app.panel = Some(Panel::Settings);
    w.settle();
    let again = w.find("Restart Onyx").expect("the button");
    w.click_seen(again);
    w.app.handle(crate::net::Event::AtWork(vec!["Hi 0".into()]), &ctx);
    w.settle();
    w.shot("restart-ask");
    assert!(w.find("Stop them and restart").is_some() && w.find("When they finish").is_some());
}

#[test]
fn many_chats_at_once() {
    let mut w = Window::new();
    w.chats(5);
    w.say(json!({"type": "projects", "usual": "C:\\p", "projects": [{"id": "p1", "name": "Lamp", "folder": "C:\\p\\Lamp", "about": "", "chats": ["c3", "c4"], "there": true}]}));
    w.settle();
    let at = w.find("Select").unwrap();
    w.click_seen(at);
    w.settle();
    for name in ["Hi 2", "Hi 0"] {
        let at = w.find(name).unwrap();
        w.click_seen(at);
    }
    let lamp = w.find("Lamp").unwrap();
    w.click_seen(lamp); // the name still opens it
    w.settle();
    let inside = w.find("Hi 3").unwrap();
    w.click_seen(inside);
    w.settle();
    assert!(w.find("3 chats").is_some());
    assert!(w.app.thread.is_none(), "selecting opens no chat");
    w.shot("sel-three");
    let _ = w.sent();
    let at = w.find("Rename").unwrap();
    w.click_seen(at);
    w.settle();
    w.frame(vec![Event::Text("Trip".into())]);
    w.settle();
    w.shot("sel-rename");
    let at = w.find_last("Rename").unwrap();
    w.click_seen(at);
    w.settle();
    assert_eq!(w.sent_op("many"), [json!({"op": "many", "do": "rename", "chats": ["c3", "c0", "c2"], "projects": [], "name": "Trip"})]); // from top to bottom
    assert!(!w.app.selecting.on);

    w.app.selecting.start(Some("c1"));
    w.settle();
    let lamp = w.find("Lamp").unwrap();
    w.click_seen(pos2(28., lamp.y)); // its tick
    w.settle();
    assert!(w.find("1 chat and 1 project").is_some());
    let at = w.find_last("Delete").unwrap();
    w.click_seen(at);
    w.settle();
    w.shot("sel-delete");
    let at = w.find("Delete, with all 3 chats").unwrap();
    w.click_seen(at);
    w.settle();
    assert_eq!(w.sent_op("many"), [json!({"op": "many", "do": "delete", "chats": ["c1"], "projects": ["p1"], "inside": true})]);
    w.say(json!({"type": "many", "do": "delete", "chats": 1, "projects": 0, "failed": [{"id": "c1", "why": "Stop the reply first."}]}));
    w.settle();
    assert!(w.find("Stop the reply first.").is_some());
    w.shot("sel-failed");
    w.key(Key::Escape);
    w.app.selecting.start(None);
    w.key(Key::Escape);
    assert!(!w.app.selecting.on);
}

#[test]
fn the_tour_goes_through_all_pages() {
    let mut w = Window::new();
    w.chats(1);
    w.app.panel = Some(Panel::Tour(0));
    w.settle();
    w.shot("tour-1");
    for page in 1..7 {
        w.key(egui::Key::Enter);
        w.settle();
        assert!(w.app.panel == Some(Panel::Tour(page)), "page {page}");
    }
    w.shot("tour-7");
    w.key(egui::Key::ArrowLeft);
    assert!(w.app.panel == Some(Panel::Tour(5)));
    w.key(egui::Key::Enter);
    w.key(egui::Key::Enter);
    assert!(w.app.panel.is_none(), "Start ends it");
}

#[test]
fn the_viewer_goes_to_the_next_picture() {
    let mut w = Window::new();
    w.chats(1);
    w.open_chat(0);
    for n in 0..3 {
        w.say(json!({"type": "event", "method": "item/completed", "params": {"threadId": "c0", "item": {"type": "userMessage", "id": format!("p{n}"), "content": [
            {"type": "text", "text": format!("picture {n}")}, {"type": "localImage", "media": format!("m{n}"), "width": 900, "height": 600}]}}}));
    }
    w.settle();
    let kept = crate::model::Kept::in_chat(&crate::model::Media { id: "m1".into(), picture: true, name: String::new(), size: 1, width: 900., height: 600. });
    let all = egui::Rect::from_min_size(egui::pos2(300., 300.), egui::vec2(100., 100.));
    w.app.viewer = Some(crate::pictures::Viewer::new(crate::model::Picture::plain("m1", 900., 600.), Some(kept), all));
    w.settle();
    std::thread::sleep(std::time::Duration::from_millis(300));
    w.settle();
    w.shot("viewer-row");
    let shown = |w: &Window| w.app.viewer.as_ref().map(|v| v.picture.id.clone()).unwrap_or_default();
    assert_eq!(shown(&w), "m1");
    w.key(egui::Key::ArrowRight);
    w.settle();
    assert_eq!(shown(&w), "m2");
    w.key(egui::Key::ArrowRight);
    w.settle();
    assert_eq!(shown(&w), "m2", "the last one");
    let back = w.find("\u{E76B}").expect("a button to go back");
    w.click_seen(back);
    w.settle();
    assert_eq!(shown(&w), "m1");
    w.key(egui::Key::Escape);
    std::thread::sleep(std::time::Duration::from_millis(260));
    w.settle();
    assert_eq!(shown(&w), "");
}

/// Another model with one click: for both kinds at once, for one of them, and for pictures. One that does not fit cannot be pressed.
#[test]
fn choose_a_model() {
    let mut w = Window::new();
    w.chats(1);
    w.app.open_models();
    let model = |name: &str, why: Value| json!({"name": name, "file": format!("G:\\m\\{name}.gguf"), "size": 5.7e9, "normal": false, "how": "good", "why": why});
    w.say(json!({"type": "models", "now": {"chat": {"name": "Alpha", "file": "G:\\m\\Alpha.gguf"}, "coding": {"name": "Alpha", "file": "g:\\m\\alpha.gguf"}},
        "models": [model("Alpha", Value::Null), model("Beta", Value::Null), model("Huge", json!("Too large for the memory of this computer."))],
        "images": [model("Klein", Value::Null)], "looking": false, "loading": null, "problem": "Gamma did not start, so Onyx went back to Alpha."}));
    w.settle();
    w.shot("p1-models");
    for name in ["Alpha", "Huge"] {
        let at = w.find(name).expect(name);
        w.click_seen(at);
    }
    let uses = |w: &Window| w.sent_op("models").into_iter().filter(|m| m["do"] == "use").collect::<Vec<_>>();
    assert!(uses(&w).is_empty(), "the one in use and the one that is too large do nothing");
    let at = w.find("Beta").unwrap();
    w.click_seen(at);
    let sent = uses(&w);
    assert_eq!((sent.len(), &sent[0]["kinds"], sent[0]["file"].as_str()), (1, &json!(["chat", "coding"]), Some("G:\\m\\Beta.gguf")));
    let at = w.find_last("Images").unwrap(); // the first one is in the sidebar
    w.click_seen(at);
    w.settle();
    let at = w.find("Klein").expect("the picture model");
    w.click_seen(at);
    assert_eq!(uses(&w).last().unwrap()["kinds"], json!(["image"]));
}
