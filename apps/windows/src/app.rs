//! The app's state: what the PC says goes in, what the person does goes out.
use crate::{
    more::Sheet,
    alerts::{Alert, Alerts, Sound},
    frame, look, markdown,
    model::{self, Ask, Chat, Home, Incoming, Item, Kept, Kind, Mark, Personal, Picture, Pins, Undo, Usage},
    net::{Event, Net},
    pictures::Shots,
    speech::Session,
    win,
};
use eframe::egui::{self, Color32, Rect, UiBuilder, pos2, vec2};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    path::PathBuf,
    sync::mpsc,
    time::{Duration, Instant},
};

pub const COMMANDS: [(&str, &str); 30] = [
    ("new", "Start a new chat"),
    ("temporary", "A chat that is not saved"),
    ("resume", "Search your earlier chats"),
    ("permissions full", "Whole PC, never asks"),
    ("permissions folder", "Edits stay in the chat folder"),
    ("fork", "Copy this chat and go on in the copy"),
    ("transfer coding", "Go on in a fresh chat with the coding model"),
    ("transfer chat", "Go on in a fresh chat with the chat model"),
    ("instructions", "Your name and how it should answer"),
    ("model", "Switch between the models"),
    ("reflex", "Speak, and simple things happen at once, until you end it"),
    ("image", "Make pictures"),
    ("library", "Your files and pictures"),
    ("pictures", "Look up pictures on the web"),
    ("memory", "What Onyx remembers about you"),
    ("skills", "Instructions for special jobs"),
    ("mcp", "MCP servers: more tools and your other apps"),
    ("scheduled", "Tasks that run by themselves"),
    ("research", "Search many sources and write a report"),
    ("talk", "Speak with it, hands-free"),
    ("export", "Save this chat as a file"),
    ("settings", "Alerts, access and colors"),
    ("stats", "Tokens, speed and PC load"),
    ("context", "What fills this chat's memory"),
    ("compact", "Summarize the chat to free context"),
    ("rename", "Type a new name after it"),
    ("copy", "Copy the last reply"),
    ("status", "Folder, model and access"),
    ("stop", "Stop the current reply"),
    ("theme", "Change the colors"),
];

#[derive(PartialEq)]
pub enum Phase {
    Starting,
    SignIn { setup: bool },
    Ready,
}

/// What the window shows. There is only one, so only one entry of the sidebar can be marked.
#[derive(PartialEq, Clone, Copy, Debug)]
pub enum Page {
    Chat,
    Images,
    Library,
}

#[derive(PartialEq, Clone)]
pub enum Panel {
    Settings,
    Vault,
    Personal,
    Folders,
    Rename { id: String, name: String },
    Archive { id: String, name: String },
    Delete { id: String, name: String },
    StopToEdit(Item),
    Memory,
    MemoryClear,
    Models,
    Pictures,
    SignOut,
    More(crate::more::Sheet),
    Many(crate::selecting::Many),
    Tour(usize),
}

#[derive(Clone)]
pub enum Attached {
    Picture(String),
    File(String),
    Library(String),
    Media(String), // already in a chat
}

/// A sent message that is back in the message box.
pub struct Editing {
    pub turn: String,
    before: (String, Vec<Attachment>), // what the box held
    pub sent: bool,
    changed: (String, Vec<Attachment>), // what was sent, until the PC agrees
}

impl Editing {
    /// The PC did not take it: the words go back into the box, unless something new is in it.
    fn refused(&mut self, draft: &mut String, attachments: &mut Vec<Attachment>) {
        self.sent = false;
        if draft.is_empty() && attachments.is_empty() {
            (*draft, *attachments) = std::mem::take(&mut self.changed);
        }
    }
}

#[derive(Default)]
pub struct Attachment {
    pub kind: Option<Attached>, // none while it uploads
    pub ticket: u64,
    pub label: String,
    pub look: Option<egui::TextureHandle>, // the preview of a picture
    pub from: Option<From>,                // until it is on the PC, for another try
    pub share: f32,                        // how much of it is there
    pub failed: Option<String>,            // its message has left the box, but it did not get there
}

#[derive(Clone)]
pub enum From {
    Data(std::sync::Arc<Vec<u8>>),
    File(PathBuf),
}

/// A message that was sent before its pictures were on the PC. It stands at the end of its chat and goes out by itself.
pub struct Outgoing {
    pub thread: String,
    pub text: String,
    message: Value,
    pub attachments: Vec<Attachment>,
    pub sent: Option<Instant>,
}

impl Outgoing {
    pub fn going(&self) -> bool {
        self.attachments.iter().any(|a| a.kind.is_none())
    }
    pub fn share(&self) -> f32 {
        self.attachments.iter().map(|a| if a.kind.is_some() { 1. } else { a.share }).sum::<f32>() / self.attachments.len().max(1) as f32
    }
    pub fn trouble(&self) -> Option<&str> {
        self.attachments.iter().find_map(|a| a.failed.as_deref())
    }
}

/// The parts of a message that are on the PC already: pictures, files, from the library, from chats.
fn parts(attachments: &[Attachment]) -> [Vec<String>; 4] {
    let mut out: [Vec<String>; 4] = Default::default();
    for a in attachments {
        match a.kind.clone() {
            Some(Attached::Picture(name)) => out[0].push(name),
            Some(Attached::File(name)) => out[1].push(name),
            Some(Attached::Library(id)) => out[2].push(id),
            Some(Attached::Media(id)) => out[3].push(id),
            None => {}
        }
    }
    out
}

fn add_parts(message: &mut Value, attachments: &[Attachment]) {
    let [pictures, files, library, media] = parts(attachments);
    (message["images"], message["files"], message["library"]) = (json!(pictures), json!(files), json!(library));
    if !media.is_empty() {
        message["media"] = json!(media);
    }
}

/// One message with its parsed form and measured height, so that only what is on screen costs time.
pub struct Entry {
    pub item: Item,
    pub blocks: Vec<markdown::Block>, // empty while it is far from the screen
    pub tall: Vec<f32>,               // their heights
    pub tall_for: f32,                // at this width
    pub height: f32,
    pub width: f32,
    pub first: bool, // the message that started its turn: only that one can be changed
    pub end: bool, // whether it was drawn as the end of an answer
    pub born: Instant,
    pub open: bool,
    pub auto: bool, // opened by itself while its command runs
}

impl Entry {
    pub fn new(item: Item, born: Instant) -> Self {
        Entry { item, blocks: Vec::new(), tall: Vec::new(), tall_for: 0., height: 0., width: 0., first: false, end: false, born, open: false, auto: false }
    }
    fn refresh(&mut self) {
        self.blocks.clear();
        self.width = 0.; // measure again
    }
}

pub struct Settings {
    pub theme: usize,
    pub sidebar: bool,
    pub approvals: bool,
    pub replies: bool,
    pub details: bool,
    pub new_full: bool,
    pub location: bool, // the AI may ask where this PC is
    pub sounds: bool,
    pub each: [bool; 4], // in the order of `Sound`
    pub in_app: bool,
    pub thread: Option<String>,
    pub zoom: f32,
    fork_told: bool,
    pub edit_told: bool,
    pub spelling: bool,
    pub browser: bool, // the pane beside the chat is open
    pub browser_share: f32,
    pub motion: bool, // animations; Windows has a switch of its own that also slims down everything else
    pub voice_off: bool, // the voice mode answers in writing
    pub voice_sounds: bool, // the microphone can be heard opening and closing
}

impl Settings {
    fn load() -> Self {
        let v: Value = std::fs::read(win::data_dir().join("settings.json")).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or(Value::Null);
        let flag = |k: &str, or: bool| v[k].as_bool().unwrap_or(or);
        let out = Settings {
            theme: look::THEMES.iter().position(|t| v["theme"] == t.0).unwrap_or(0),
            sidebar: flag("sidebar", true),
            approvals: flag("approvals", true),
            replies: flag("replies", true),
            details: flag("details", true),
            new_full: flag("newFull", false),
            location: flag("location", false),
            sounds: flag("sounds", true),
            each: std::array::from_fn(|n| v["soundEach"][n].as_bool().unwrap_or(true)),
            in_app: flag("soundsInApp", true),
            thread: v["thread"].as_str().map(str::to_owned),
            zoom: v["zoom"].as_f64().unwrap_or(1.).clamp(0.8, 1.6) as f32,
            fork_told: flag("forkTold", false),
            edit_told: flag("editTold", false),
            spelling: flag("spelling", true),
            browser: false,
            browser_share: v["browserShare"].as_f64().unwrap_or(0.5).clamp(0.3, 0.7) as f32,
            motion: flag("animations", true),
            voice_off: flag("voiceOff", false),
            voice_sounds: flag("voiceSounds", true),
        };
        win::set_calm(!out.motion);
        out
    }
    pub fn save(&self) {
        let v = json!({"theme": look::THEMES[self.theme].0, "sidebar": self.sidebar, "approvals": self.approvals, "replies": self.replies,
            "details": self.details, "newFull": self.new_full, "location": self.location, "sounds": self.sounds, "soundEach": self.each, "soundsInApp": self.in_app, "thread": self.thread, "zoom": self.zoom, "forkTold": self.fork_told, "editTold": self.edit_told, "spelling": self.spelling, "browserShare": self.browser_share, "animations": self.motion, "voiceOff": self.voice_off, "voiceSounds": self.voice_sounds});
        let _ = std::fs::write(win::data_dir().join("settings.json"), v.to_string());
    }
}

fn long_ago() -> Instant {
    Instant::now().checked_sub(Duration::from_secs(9)).unwrap_or_else(Instant::now)
}

/// What happened outside the main thread: file dialogs and alert buttons.
pub enum Local {
    Files(Vec<PathBuf>, bool),
    Project(String, Vec<PathBuf>),
    Show(String),
    Answer(String, bool),
}

#[derive(Default)]
pub struct Folders {
    pub path: String,
    pub parent: Option<String>,
    pub folders: Vec<String>,
    pub shortcuts: Vec<String>,
    pub home: Option<String>,
}

pub struct App {
    pub net: Net,
    inbox: mpsc::Receiver<Event>,
    local: mpsc::Receiver<Local>,
    pub tell: mpsc::Sender<Local>,
    pub hwnd: isize,
    front: bool,
    pub phase: Phase,
    pub online: bool,
    lost_at: Option<Instant>,
    pub power: Option<(String, String)>, // Onyx on the PC: off, starting, closing or waiting, and what went wrong
    pub power_percent: Option<u8>,       // how far the start is
    pub picking: crate::picking::Models,
    pub release: Option<crate::update::Release>, // a newer Onyx that can be installed
    pub updating: Option<Result<f32, String>>,
    pub restarting: bool,                // it comes back by itself
    pub at_work: Option<Vec<String>>,    // asked before a shutdown
    pub settings: Settings,
    pub notice: String,
    // sign in
    pub code: String,
    pub passcode: String,
    pub server: String,  // the address of another computer, while it is typed
    pub elsewhere: bool, // the sign-in page asks for that address
    pub signing: bool,
    pub problem: String,
    // chats
    pub chats: Vec<Chat>,
    pub leaving: HashMap<String, Instant>, // chats that are being deleted
    pub surfing: HashMap<String, String>,  // chats with a page open in the browser on the PC
    pub busy: HashSet<String>,
    pub waiting: HashSet<String>,
    pub unread: HashSet<String>,
    pub search: String,
    pub focus_search: bool,
    searched: (String, Option<Instant>), // what the PC is asked to look for, after a short pause
    pub found_chats: Option<(String, Vec<Chat>, Option<String>)>, // for which words, and what leads to more
    found_asked: Option<Instant>,
    pub pins: Option<Pins>, // none until the PC says it knows pinning, editing and deleting
    pub editing: Option<Editing>,
    pub go_to: Option<String>, // another version was clicked
    pub more: crate::more::More,
    pub undone: Option<(String, Undo)>,
    next_chats: Option<String>, // leads to older chats
    next_asked: Option<Instant>,
    pub personal: Option<Personal>, // none until the PC says it knows this
    pub personal_draft: Personal,
    // the open chat
    pub thread: Option<String>,
    pub title: String,
    pub cwd: String,
    pub entries: Vec<Entry>,
    pub above: Vec<Entry>,       // comes before them, not measured yet
    pub earlier: Option<String>, // leads to older turns on the PC
    pub earlier_asked: Option<Instant>,
    pub paged: bool, // the PC sends chats in parts
    pub trimming: bool,
    pub opened_with: usize,
    pub offset: f32, // how far down it is scrolled
    pub opening: u64, // each time a chat is opened its list starts anew: a wheel that was still turning at the last visit would go on
    pub shift: f32,  // to add to that, because something above changed its height
    pub lead: f32,
    pub compacting: bool,
    pub working: bool,
    pub loading: bool,
    pub orb: crate::orb::Orb, // the sign while a chat is loading
    pub usage: Option<Usage>,
    pub asks: Vec<Ask>,
    pub open_asks: Vec<Ask>, // the same of all chats, for the card that drops down
    pub laid_by: std::collections::HashSet<String>, // of these, the ones that were put away
    pub card: crate::cards::Card,
    pub quick: Option<(String, Vec<String>)>, // a chat and short answers to its last reply
    pub first: Vec<String>, // chats that the model serves before all others
    pub full: bool,
    pub pending_opens: usize,
    pub typing: HashMap<String, VecDeque<char>>, // text that arrived but is not on screen yet
    typed_at: Instant,
    pub to_bottom: bool,
    pub following: bool, // keeps showing the newest words until the person scrolls up
    pub glide: Option<(Instant, f32)>, // on the way down after the button: since when, and from where
    // models
    pub models: Vec<(String, String)>,
    pub model: Option<String>,
    pub switching: Option<String>,
    fresh_for: Option<String>,
    // message box
    pub draft: String,
    pub attachments: Vec<Attachment>,
    pub outgoing: Vec<Outgoing>,
    pub outgoing_height: f32,
    pub focus_draft: bool,
    pub suggestion: usize,
    pub hint: String,                 // what you may want to write next
    pub hint_from: Option<Instant>,   // since when you are in the empty message box
    pub speech: Option<Session>,
    pub reflex: Option<String>,              // the session, while speaking runs commands
    pub reflex_ask: Option<(String, String)>, // the session, and what only a Yes starts
    pub full_control: bool,                  // Full was clicked and is being explained
    pub voice: Option<String>, // "female" or "male", for all devices; nothing until the PC says it can do both
    pub thought: String, // what the model is thinking right now
    pub tickets: u64,
    // pictures
    pub page: Page,
    pub library_from: Page, // where the Library was opened to pick something
    pub library: Option<Vec<Kept>>,
    pub shelf: crate::library::Shelf,
    pub images_ready: bool,
    pub pictures: Vec<Picture>,
    pub shape: &'static str,
    pub shots: Shots,
    pub viewer: Option<crate::pictures::Viewer>,
    pub removing: Option<String>,
    // panels
    pub panel: Option<Panel>,
    pub folders: Option<Folders>,
    pub stats_open: bool,
    pub stats: Value,
    pub speed: Option<f64>,
    stats_before: Option<(Value, f64, Instant)>,
    stats_asked: Option<Instant>,
    pub context: Value,           // what fills the open chat's memory
    context_for: Option<String>, // the chat it was asked for
    // the empty page and the working line
    pub welcome: Option<crate::mark::Welcome>,
    pub ideas_asked: Instant,
    pub words: Vec<String>,
    pub mark: crate::mark::Mark,
    pub was_working: bool,
    pub model_waits: HashMap<String, String>,
    pub paused: Vec<String>, // chats held back by hand
    pub queued: HashMap<String, (bool, Vec<crate::model::Queued>)>, // chat -> on hold, messages
    pub reading: Option<(String, String)>, // the chat the model reads or sums up, and the line that says how far it is
    passing: bool, // the notice is about a hiccup and goes once the reply goes on
    pub admin_wanted: Option<String>, // administrator rights that still need a yes
    titles: HashMap<String, Instant>, // chats whose new title is being written, and since when
    pub send_ready: Option<(Option<String>, bool)>, // goes out when its pictures are on the PC: the chat, and whether it waits for the reply
    pub rights: Value, // what every chat may do; null when the PC does not know these settings
    pub work: crate::work::Work,
    pub projects: crate::work::Projects,
    pub selecting: crate::selecting::Selecting,
    pub pastes: crate::paste::Pastes,
    pub default_model: Option<String>, // none until the PC says it knows this setting
    pub think: Option<String>, // of the open chat, when it has one of its own
    pub think_default: Option<String>, // none until the PC says it knows this
    pub memory: Option<crate::memory::Notes>,
    pub lookup: crate::memory::Lookup,
    pub browser: crate::browser::Pane,
    browser_take: Option<(Instant, String)>, // take the controls once the page has had time to open
    pub browser_away: std::collections::HashSet<String>, // chats in which the user closed the pane
    pub spell: crate::spell::Spell,
    // other computers
    pub homes: Vec<Home>,
    pub home: Option<Home>, // of the open chat, unless it is the PC
    pub update: win::Update,
    pub temporary: bool,    // the open chat is not saved anywhere
    pub frozen: bool,       // the open chat can only be read
    pub vault: crate::vault::Vault,
    shielded: bool, // left out of screenshots right now
    // alerts
    alerts: Alerts,
    alerted: HashSet<String>,
    last_reply: HashMap<String, String>,
    #[cfg(feature = "drive")]
    drive: crate::drive::Drive,
}

impl App {
    pub fn new(cc: &eframe::CreationContext<'_>) -> Self {
        look::setup(&cc.egui_ctx);
        let settings = Settings::load();
        cc.egui_ctx.set_zoom_factor(settings.zoom);
        let hwnd = match cc.window_handle().map(|h| h.as_raw()) {
            Ok(RawWindowHandle::Win32(h)) => h.hwnd.get(),
            _ => 0,
        };
        win::style_window(hwnd);
        let (net, inbox) = Net::start(cc.egui_ctx.clone());
        if crate::update::possible() && std::env::var_os("ONYX_URL").is_none() {
            net.watch_updates();
        }
        let (tell, local) = mpsc::channel();
        let (post, wake) = (net.clone(), cc.egui_ctx.clone());
        let computer = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "PC".into());
        let vault = crate::vault::Vault::new(win::data_dir(), computer, move |m| post.send(m), move || wake.request_repaint());
        App {
            net,
            inbox,
            local,
            tell,
            hwnd,
            front: true,
            phase: Phase::Starting,
            online: false,
            lost_at: None,
            power: None,
            power_percent: None,
            picking: Default::default(),
            release: None,
            updating: None,
            restarting: false,
            at_work: None,
            settings,
            notice: String::new(),
            code: String::new(),
            passcode: String::new(),
            server: String::new(),
            elsewhere: false,
            signing: false,
            problem: String::new(),
            chats: vec![],
            leaving: HashMap::new(),
            surfing: HashMap::new(),
            busy: HashSet::new(),
            waiting: HashSet::new(),
            unread: HashSet::new(),
            search: String::new(),
            focus_search: false,
            searched: Default::default(),
            found_chats: None,
            found_asked: None,
            pins: None,
            editing: None,
            go_to: None,
            more: Default::default(),
            undone: None,
            next_chats: None,
            next_asked: None,
            personal: None,
            personal_draft: Default::default(),
            thread: None,
            title: "New chat".into(),
            cwd: String::new(),
            entries: vec![],
            above: vec![],
            opening: 0,
            earlier: None,
            earlier_asked: None,
            paged: false,
            trimming: false,
            opened_with: 0,
            offset: 0.,
            shift: 0.,
            lead: 14.,
            compacting: false,
            working: false,
            loading: false,
            orb: Default::default(),
            usage: None,
            asks: vec![],
            open_asks: vec![],
            laid_by: Default::default(),
            card: Default::default(),
            quick: None,
            first: Vec::new(),
            full: false,
            pending_opens: 0,
            typing: HashMap::new(),
            typed_at: Instant::now(),
            to_bottom: false,
            following: true,
            glide: None,
            models: vec![],
            model: None,
            switching: None,
            fresh_for: None,
            draft: String::new(),
            attachments: vec![],
            outgoing: vec![],
            outgoing_height: 0.,
            focus_draft: true,
            suggestion: 0,
            hint: String::new(),
            hint_from: None,
            speech: None,
            reflex: None,
            reflex_ask: None,
            full_control: false,
            voice: None,
            thought: String::new(),
            tickets: 0,
            page: Page::Chat,
            library_from: Page::Chat,
            library: None,
            shelf: Default::default(),
            images_ready: true,
            pictures: vec![],
            shape: "square",
            shots: Shots::default(),
            viewer: None,
            vault,
            shielded: false,
            removing: None,
            panel: None,
            folders: None,
            stats_open: false,
            stats: Value::Null,
            speed: None,
            stats_before: None,
            stats_asked: None,
            context: Value::Null,
            context_for: None,
            welcome: None,
            ideas_asked: Instant::now(),
            words: vec![],
            mark: Default::default(),
            was_working: false,
            model_waits: HashMap::new(),
            paused: Vec::new(),
            queued: HashMap::new(),
            reading: None,
            passing: false,
            admin_wanted: None,
            titles: HashMap::new(),
            send_ready: None,
            rights: Value::Null,
            work: Default::default(),
            projects: Default::default(),
            selecting: Default::default(),
            pastes: Default::default(),
            default_model: None,
            think: None,
            think_default: None,
            memory: None,
            lookup: Default::default(),
            browser: Default::default(),
            browser_take: None,
            browser_away: Default::default(),
            spell: {
                let ctx = cc.egui_ctx.clone();
                crate::spell::Spell::start(move || ctx.request_repaint())
            },
            homes: vec![],
            home: None,
            update: win::Update::new(),
            temporary: false,
            frozen: false,
            alerts: Alerts::new(),
            alerted: HashSet::new(),
            last_reply: HashMap::new(),
            #[cfg(feature = "drive")]
            drive: crate::drive::Drive::start(&cc.egui_ctx),
        }
    }

    pub fn accent(&self) -> Color32 {
        look::THEMES[self.settings.theme].1
    }
    pub fn bubble(&self) -> Color32 {
        look::THEMES[self.settings.theme].2
    }
    pub fn send(&self, message: Value) {
        self.net.send(message);
    }
    pub fn label(&self, id: &str) -> String {
        self.models.iter().find(|m| m.0 == id).map(|m| m.1.clone()).unwrap_or_else(|| "Onyx".into())
    }
    pub fn model_label(&self) -> String {
        self.label(self.switching.as_deref().or(self.model.as_deref()).unwrap_or_default())
    }
    /// Short drops are not shown; the connection comes back by itself.
    pub fn lost_for(&self, seconds: f32) -> bool {
        self.lost_at.is_some_and(|t| t.elapsed().as_secs_f32() > seconds)
    }
    pub fn unreachable(&self) -> bool {
        self.lost_at.is_some_and(|t| t.elapsed() > Duration::from_millis(1500))
    }

    // Messages from the PC

    pub(crate) fn handle(&mut self, event: Event, ctx: &egui::Context) {
        match event {
            Event::SignIn { setup } => {
                self.phase = Phase::SignIn { setup };
                (self.online, self.lost_at, self.signing) = (false, None, false);
            }
            Event::Update(release) => {
                if release.is_none() {
                    self.notice = format!("Onyx {} is the newest version.", crate::update::HERE);
                }
                self.release = release;
            }
            Event::Updating(state) => self.updating = Some(state),
            Event::Updated(version) => {
                (self.release, self.updating) = (None, None);
                self.notice = format!("Onyx {version} is installed.");
            }
            Event::AddressTaken => {
                self.signing = false;
                self.problem.clear();
                self.elsewhere = false;
            }
            Event::SignInFailed(problem) => {
                self.signing = false;
                self.problem = problem;
            }
            Event::Power { state, problem, percent, restart } => {
                (self.power_percent, self.restarting) = (percent, restart);
                (self.phase, self.online) = (Phase::Ready, false);
                self.power = Some((state, problem));
                ctx.request_repaint();
            }
            Event::AtWork(names) => self.at_work = Some(names),
            Event::PowerSet(Ok(state)) => self.power = (state != "on").then_some((state, String::new())),
            Event::PowerSet(Err(problem)) => self.notice = problem,
            Event::Connected => {
                if matches!(self.phase, Phase::SignIn { setup: true }) {
                    self.panel = Some(Panel::Tour(0)); // the first time
                }
                (self.power, self.power_percent, self.restarting) = (None, None, false);
                self.searched = Default::default();
                self.found_asked = None;
                (self.phase, self.online, self.lost_at, self.signing) = (Phase::Ready, true, None, false);
                self.flush();
                self.passcode.clear();
                self.code.clear();
                self.problem.clear();
                (self.pending_opens, self.pins) = (0, None);
                self.send(json!({"op": "visible", "on": self.front}));
                self.send(json!({"op": "list"}));
                self.send(json!({"op": "images"}));
                self.send(json!({"op": "personal"}));
                self.send(json!({"op": "memory"}));
                self.vault.connected();
                self.send(crate::place::share(self.settings.location));
                match self.thread.clone().or(self.settings.thread.clone()) {
                    Some(id) => {
                        self.pending_opens = 1;
                        self.loading = self.is_blank();
                        self.ask_open(&id);
                    }
                    None => self.new_chat(None),
                }
            }
            Event::Lost => {
                self.online = false;
                if let Some(e) = &mut self.editing {
                    e.refused(&mut self.draft, &mut self.attachments);
                }
                self.lost_at.get_or_insert_with(Instant::now);
                ctx.request_repaint_after(Duration::from_millis(1600));
            }
            Event::Message(m) => self.receive(m),
            Event::Uploaded { ticket, name } if self.projects.uploads.contains_key(&ticket) => {
                let id = self.projects.uploads.remove(&ticket).unwrap_or_default();
                match name {
                    Ok(name) => {
                        self.send(json!({"op": "projectAdd", "id": id, "files": [name]}));
                        self.send(json!({"op": "projectOpen", "id": id}));
                    }
                    Err(problem) => self.notice = problem,
                }
            }
            Event::Preview { ticket, image } => {
                if let Some(a) = self.attached(ticket) {
                    a.look = Some(ctx.load_texture("attached", image, egui::TextureOptions::LINEAR));
                }
            }
            Event::Progress { ticket, share } => {
                if let Some(a) = self.attached(ticket) {
                    a.share = share;
                }
            }
            Event::Uploaded { ticket, name } if self.outgoing.iter().any(|o| o.attachments.iter().any(|a| a.ticket == ticket)) => {
                if let Some(a) = self.attached(ticket) {
                    match name {
                        Ok(name) if !name.is_empty() => {
                            a.kind = Some(if a.label.is_empty() { Attached::Picture(name) } else { Attached::File(name) });
                            a.from = None;
                        }
                        other => a.failed = Some(other.err().filter(|e| e.len() < 60).unwrap_or_else(|| "The upload did not go through.".into())),
                    }
                }
                self.flush();
            }
            Event::Uploaded { ticket, name } => {
                let Some(place) = self.attachments.iter().position(|a| a.ticket == ticket) else { return };
                match name {
                    Ok(name) if !name.is_empty() => {
                        let picture = self.attachments[place].label.is_empty();
                        self.attachments[place].from = None;
                        self.attachments[place].kind = Some(if picture { Attached::Picture(name) } else { Attached::File(name) });
                    }
                    other => {
                        self.attachments.remove(place);
                        self.send_ready = None;
                        self.notice = other.err().unwrap_or_else(|| "The upload did not go through.".into());
                    }
                }
                if !self.uploading() && let Some((thread, later)) = self.send_ready.take() && thread == self.thread {
                    self.notice.clear();
                    self.submit_when(later);
                }
            }
            Event::Image { name, image, gone } => self.shots.arrived(ctx, name, image, gone),
            Event::Saved(Ok(path)) => self.notice = format!("Saved to {path}"),
            Event::Saved(Err(problem)) => self.notice = format!("Could not save the picture: {problem}"),
            Event::Heard(heard) if self.more.talk.is_some() => self.talk_heard(heard),
            Event::Heard(Ok(text)) => {
                self.speech = None;
                self.notice.clear();
                if !self.draft.is_empty() && !text.is_empty() {
                    self.draft.push(' ');
                }
                self.draft += &text;
                ctx.data_mut(|d| d.insert_temp(crate::chat::draft_id().with("end"), true));
                self.focus_draft = true;
            }
            Event::Heard(Err(problem)) => {
                self.speech = None;
                self.focus_draft = true;
                self.notice = problem;
            }
            Event::Context(thread, parts) => {
                if self.thread.as_ref() == Some(&thread) {
                    self.context = parts;
                }
            }
            Event::Stats(now) => {
                let (generated, at) = (now["generated"].as_f64().unwrap_or(0.), Instant::now());
                self.speed = match &self.stats_before {
                    Some((task, before, then)) if *task == now["task"] && generated > *before => Some((generated - before) / (at - *then).as_secs_f64()),
                    _ => None,
                };
                self.stats_before = Some((now["task"].clone(), generated, at));
                if !now.is_null() {
                    self.stats = now;
                }
            }
        }
    }

    pub fn receive(&mut self, message: Incoming) {
        let list = |app: &App| app.send(json!({"op": "list"}));
        let here = |app: &App, id: &str| app.thread.as_deref() == Some(id);
        if self.passing
            && let Incoming::Item(id, _)
            | Incoming::Delta { thread: id, .. }
            | Incoming::Thought { thread: id, .. }
            | Incoming::Output { thread: id, .. }
            | Incoming::TurnCompleted { thread: id, .. } = &message
            && here(self, id)
        {
            self.passing = false;
            self.notice.clear();
        }
        match message {
            Incoming::Chats { chats, search: Some(words), cursor, next, .. } => {
                if words == self.searched.0 {
                    self.found_asked = None;
                    found_more(&mut self.found_chats, words, chats, cursor, next);
                }
            }
            Incoming::Chats { chats, cursor: Some(_), next, .. } => {
                (self.next_chats, self.next_asked) = (next, None);
                let known: HashSet<String> = self.chats.iter().map(|c| c.id.clone()).collect();
                self.chats.extend(chats.into_iter().filter(|c| !known.contains(&c.id)));
                self.chats.sort_by_key(|c| std::cmp::Reverse(c.updated));
            }
            Incoming::Chats { chats, busy, waiting, unread, next, .. } => {
                let pinned = self.pins.as_ref().map_or(&[][..], |p| &p.chats);
                let (chats, whole) = first_page(std::mem::take(&mut self.chats), chats, next.is_some(), pinned);
                if whole {
                    self.next_chats = next;
                }
                if self.title == "New chat" && let Some(c) = chats.iter().find(|c| here(self, &c.id)) {
                    self.title = c.name.clone();
                }
                (self.chats, self.busy, self.waiting, self.unread) = (chats, busy, waiting, unread);
            }
            Incoming::Model { current, available, switching } => {
                let other = self.model != current;
                (self.model, self.models, self.switching) = (current, available, switching);
                if self.fresh_for.is_some() && self.switching.is_none() && self.model == self.fresh_for {
                    self.fresh_for = None;
                    if self.is_blank() && self.page == Page::Chat {
                        self.new_chat(None);
                    }
                }
                if other {
                    self.want_ideas();
                }
            }
            Incoming::Suggestion { thread, text } => {
                if here(self, &thread) {
                    self.hint = text;
                }
            }
            Incoming::Ideas { mode, greetings, ideas, words } => {
                if !words.is_empty() {
                    self.words = words;
                }
                if self.welcome.is_none() && self.ideas_mode() == Some(mode.as_str()) {
                    self.welcome = crate::mark::Welcome::new(&greetings, &ideas, self.personal.as_ref().map_or("", |p| &p.name));
                }
            }
            Incoming::Settings { model, think, voice, rights } => {
                self.voice = voice.or(self.voice.take());
                if rights.is_object() {
                    self.rights = rights;
                }
                self.default_model = model.or(self.default_model.take());
                if think.is_some() && self.thread.is_none() && !self.temporary {
                    self.think = None; // a new chat takes the choice made on any device
                }
                self.think_default = think.or(self.think_default.take());
            }
            Incoming::Think(id, think) => {
                if here(self, &id) {
                    self.think = Some(think);
                }
            }
            Incoming::Memory { on, notes } => {
                let m = self.memory.get_or_insert_default();
                (m.on, m.all) = (on, notes);
            }
            // saved to memory: under the message it belongs to, so it moves up with the chat
            Incoming::Said { thread, turn, id, text, undo: undo @ Some(_) } => {
                if here(self, &thread) {
                    let id = format!("note-{id}");
                    for list in [&mut self.above, &mut self.entries] {
                        list.retain(|e| e.item.id != id);
                    }
                    let note = |turn: &str| Entry::new(Item { id: id.clone(), turn: turn.into(), kind: Kind::Note { text: text.clone(), undo: undo.clone() }, media: vec![], versions: None, found: vec![] }, Instant::now());
                    if let Some((at, turn)) = under(&self.entries, turn.as_deref()) {
                        let mut e = note(&turn);
                        e.height = 42.;
                        if self.entries[..at].iter().map(|e| e.height).sum::<f32>() < self.offset {
                            self.shift += e.height; // what is being read stays where it is
                        }
                        self.entries.insert(at, e);
                    } else if let Some((at, turn)) = under(&self.above, turn.as_deref()) {
                        self.above.insert(at, note(&turn));
                    }
                }
            }
            Incoming::Said { thread, id, text, .. } => {
                if here(self, &thread) && !self.is_blank() {
                    self.settle();
                    let turn = self.entries.last().map(|e| e.item.turn.clone()).unwrap_or_default();
                    self.tickets += 1;
                    let id = format!("note-{id}-{}", self.tickets);
                    self.entries.push(Entry::new(Item { id, turn, kind: Kind::Note { text, undo: None }, media: vec![], versions: None, found: vec![] }, Instant::now()));
                }
            }
            Incoming::WebPictures { seq, found, message } => self.lookup.found(seq, found, message),
            Incoming::LibrarySaved => self.notice = "Saved to the Library".into(),
            Incoming::Browser(m) if m["type"] != "browser" => self.browser.desk.receive(&m),
            Incoming::Browser(m) => {
                // of the chat on screen only; the others tell again when they are opened
                if let Some(thread) = self.thread.clone().filter(|t| m["threadId"].as_str() == Some(t)) {
                    let before = self.browser.open(&thread);
                    self.browser.receive(&m);
                    if before && !self.browser.open(&thread) && self.browser.desk.shown == crate::desk::Tab::Page {
                        self.settings.browser = false; // the AI is done with it
                    }
                    if !before && self.browser.open(&thread) && !self.browser_away.contains(&thread) {
                        self.settings.browser = true; // a page came up: show it, unless it was put away in this chat
                    }
                }
            }
            Incoming::Devices(homes) => {
                if let Some(h) = &mut self.home
                    && let Some(now) = homes.iter().find(|n| n.id == h.id)
                {
                    *h = now.clone();
                }
                self.homes = homes;
            }
            Incoming::Queued { thread, held, items } => {
                if !items.is_empty() {
                    self.arrived(&thread);
                }
                if thread.is_empty() {
                    self.queued.clear(); // just connected: what still waits comes next
                } else if items.is_empty() {
                    self.queued.remove(&thread);
                } else {
                    self.queued.insert(thread, (held, items));
                }
            }
            Incoming::Priority(chats) => self.first = chats,
            Incoming::Quick(chat, answers) => {
                if !answers.is_empty() {
                    self.quick = Some((chat, answers));
                } else if self.quick.as_ref().is_some_and(|q| q.0 == chat) {
                    self.quick = None;
                }
            }
            Incoming::Paused(chats) => self.paused = chats,
            Incoming::OpenAsks(keys) => self.open_asks.retain(|a| keys.contains(&a.key)),
            Incoming::Reading(id, percent, words) => match words {
                Some(w) => self.reading = Some((id, percent.map_or(w.clone(), |p| format!("{w}, {p}%")))),
                None if self.reading.as_ref().is_some_and(|r| r.0 == id) => self.reading = None,
                None => {}
            },
            Incoming::ModelWait(id, why) => {
                match why {
                    Some(why) => self.model_waits.insert(id, why),
                    None => self.model_waits.remove(&id),
                };
            }
            Incoming::Found { seq, items, indexing } => self.shelf.found(seq, items, indexing),
            Incoming::Folders { path, parent, folders, shortcuts, home } => self.folders = Some(Folders { path, parent, folders, shortcuts, home }),
            Incoming::Conversation { id, title, cwd, items, busy, usage, mode, think, home, frozen, temporary, earlier } => {
                self.pending_opens = self.pending_opens.saturating_sub(1);
                if self.pending_opens > 0 {
                    return;
                }
                // what the chat has in it by now needs no second place
                let said = |words: &str| words.is_empty() || items.iter().rev().take(40).any(|i| matches!(&i.kind, Kind::User { text, .. } if text.contains(words)));
                self.outgoing.retain(|o| o.sent.is_none() || o.thread != id || !said(&o.text));
                let same = here(self, &id) && !self.is_blank();
                let fresh = items.is_empty();
                // after a reconnect only the end is new: what was already here stays, with its measured heights
                let trimming = std::mem::take(&mut self.trimming);
                let mut kept = std::mem::take(&mut self.entries);
                let first = items.first().map(|i| i.turn.clone()).filter(|t| !t.is_empty() && same && !trimming);
                let from = first.and_then(|t| kept.iter().position(|e| e.item.turn == t));
                let old = kept.split_off(from.unwrap_or(0));
                let mut old: HashMap<String, Entry> = old.into_iter().map(|e| (e.item.id.clone(), e)).collect();
                let born = long_ago(); // nothing slides in when a whole chat is opened
                let new = items.into_iter().map(|i| match old.remove(&i.id) {
                    Some(e) if e.item == i => e,
                    Some(e) => Entry { open: e.open, ..Entry::new(i, born) },
                    None => Entry::new(i, born),
                });
                if from.is_some() {
                    kept.extend(new);
                    self.entries = kept;
                } else {
                    self.above = new.collect();
                }
                if from.unwrap_or(0) == 0 {
                    self.earlier = earlier.clone().flatten();
                }
                (self.paged, self.earlier_asked) = (earlier.is_some(), None);
                self.place_changes();
                self.opened_with = self.entries.len() + self.above.len();
                self.typing.clear();
                self.asks.clear();
                self.to_bottom = from.is_none();
                (self.title, self.cwd, self.working, self.usage, self.loading) = (title, cwd, busy, usage, false);
                self.think = think;
                self.full = mode.as_deref() == Some("full");
                self.home = home.or_else(|| self.chats.iter().find(|c| c.id == id).and_then(|c| c.home.clone()));
                self.frozen = frozen;
                self.temporary = temporary;
                self.thread = Some(id.clone());
                if self.settings.thread.as_ref() != Some(&id) {
                    self.settings.thread = Some(id);
                    self.settings.save();
                }
                if mode.is_none() && fresh && self.settings.new_full {
                    self.set_access(true);
                }
                list(self);
            }
            Incoming::Ask(ask) => {
                if here(self, &ask.thread) && !self.asks.iter().any(|a| a.key == ask.key) {
                    self.asks.push(ask.clone());
                }
                if !self.open_asks.iter().any(|a| a.key == ask.key) {
                    self.open_asks.push(ask.clone());
                }
                // the PC sends open requests again after a reconnect
                if self.settings.approvals && self.alerted.insert(ask.key.clone()) {
                    let sound = if ask.question { Sound::Question } else { Sound::Approval };
                    self.alert(sound, ask.headline, &ask.brief, &ask.thread, Some(&ask));
                }
                list(self);
            }
            Incoming::Answered(key) => {
                self.alerts.remove(&key);
                self.asks.retain(|a| a.key != key);
                self.open_asks.retain(|a| a.key != key);
            }
            Incoming::Renamed(id, name, made) => {
                if made {
                    self.titles.insert(id.clone(), Instant::now());
                    if let Some(c) = self.chats.iter_mut().find(|c| c.id == id) {
                        c.name = name.clone();
                    }
                }
                if here(self, &id) {
                    self.title = name;
                }
                list(self);
            }
            Incoming::Archived(id) => {
                self.forget(&id);
                list(self);
            }
            Incoming::Deleted(id) => {
                self.leaving.remove(&id);
                self.forget(&id);
            }
            Incoming::Deleting(id, on) => {
                if on {
                    self.leaving.insert(id, Instant::now());
                } else {
                    self.leaving.remove(&id);
                }
            }
            Incoming::Browsing(open) => self.surfing = open.into_iter().collect(),
            Incoming::Pins(pins) => self.pins = Some(pins),
            Incoming::Models(said) => self.models_said(said),
            Incoming::Reverted { thread, turn } => {
                let mine = self.editing.as_ref().is_some_and(|e| e.sent && e.turn == turn);
                self.last_reply.remove(&thread);
                if !here(self, &thread) {
                    return;
                }
                if mine {
                    self.end_edit();
                    self.working = true; // the new reply starts right away
                } else if self.editing.is_some() {
                    self.end_edit(); // it was changed on another device
                }
                self.typing.clear();
                self.thought.clear();
                self.asks.clear();
                (self.compacting, self.to_bottom) = (false, true);
                if cut(&mut self.entries, &mut self.above, &turn) {
                    self.settle();
                    self.loading = self.is_blank();
                } else {
                    self.pending_opens += 1;
                    self.ask_open(&thread);
                }
            }
            Incoming::Relist => list(self),
            Incoming::TurnStarted(id) => {
                if here(self, &id) {
                    self.working = true;
                }
                list(self);
            }
            Incoming::TurnCompleted { thread, error, interrupted } => {
                if here(self, &thread) {
                    self.type_out(true);
                    self.thought.clear();
                    (self.working, self.compacting) = (false, false);
                    self.context_for = None; // count again
                    self.asks.clear();
                    if let Some(e) = &error {
                        self.notice.clone_from(e);
                    }
                    if self.front {
                        self.send(json!({"op": "seen", "threadId": thread}));
                    }
                }
                if !interrupted && self.settings.replies {
                    let words = error.clone().or_else(|| self.last_reply.get(&thread).cloned()).unwrap_or_else(|| "Your chat finished.".into());
                    let (sound, headline) = if error.is_some() { (Sound::Error, "Stopped with an error") } else { (Sound::Complete, "Reply ready") };
                    self.alert(sound, headline, &words, &thread, None);
                }
                self.last_reply.remove(&thread);
                list(self);
            }
            Incoming::Item(thread, item) => {
                if let Kind::Agent(text) = &item.kind && !text.is_empty() {
                    self.last_reply.insert(thread.clone(), model::clip(text.replace(['#', '*', '`', '>'], "").trim(), 200));
                }
                if matches!(item.kind, Kind::User { .. }) {
                    self.arrived(&thread);
                }
                if !here(self, &thread) {
                    return;
                }
                if !self.chats.iter().any(|c| c.id == thread) {
                    list(self); // a new chat is listed once its first message is in
                }
                (self.compacting, self.loading) = (false, false);
                self.settle();
                let place = self.entries.iter().rposition(|e| e.item.id == item.id);
                // the finished text replaces the streamed one once it has been typed out
                if let Kind::Agent(done) = &item.kind && let Some(place) = place && let Kind::Agent(shown) = &self.entries[place].item.kind {
                    if let Some(rest) = done.strip_prefix(shown.as_str()) {
                        self.typing.insert(item.id.clone(), rest.chars().collect());
                        return;
                    }
                }
                self.typing.remove(&item.id);
                self.thought.clear();
                match place {
                    Some(at) => {
                        if self.entries[at].auto {
                            (self.entries[at].open, self.entries[at].auto) = (false, false);
                        }
                        self.entries[at].item = item;
                        self.entries[at].refresh();
                    }
                    None => {
                        self.to_bottom |= matches!(item.kind, Kind::User { .. });
                        self.entries.push(Entry::new(item, Instant::now()));
                    }
                }
            }
            Incoming::Output { thread, item, text } => {
                if here(self, &thread) && let Some(e) = self.entries.iter_mut().rev().find(|e| e.item.id == item) && let Kind::Tool { detail, running, .. } = &mut e.item.kind {
                    *detail += &text;
                    let extra = detail.len().saturating_sub(12_000);
                    if extra > 0 {
                        let cut = (extra..=detail.len()).find(|&n| detail.is_char_boundary(n)).unwrap_or(0);
                        *detail = format!("…{}", &detail[cut..]);
                    }
                    if *running && !e.open && !e.auto {
                        (e.open, e.auto) = (true, true);
                    }
                    e.width = 0.;
                }
            }
            Incoming::Thought { thread, text, fresh } => {
                if here(self, &thread) {
                    if fresh {
                        self.thought.clear();
                    }
                    self.thought += &text;
                }
            }
            Incoming::Delta { thread, item, text } => {
                if here(self, &thread) {
                    self.compacting = false;
                    self.settle();
                    self.thought.clear();
                    self.typing.entry(item).or_default().extend(text.chars());
                }
            }
            Incoming::Compacting(id) => self.compacting |= here(self, &id),
            Incoming::Vault(m) => {
                let (before, boxed, knocks) = (self.vault.asking(), self.vault.boxed().is_some(), self.vault.knocks());
                self.vault.receive(&m);
                if self.vault.asking() && !before || self.vault.knocks() > knocks && self.panel.is_none() {
                    self.panel = Some(Panel::Vault);
                }
                if let Some((thread, words)) = self.vault.boxed().filter(|_| !boxed) {
                    self.panel = None; // the box in the chat must not hide behind something
                    self.page = Page::Chat;
                    self.alert(Sound::Question, "Onyx needs you", &words, &thread, None);
                }
            }
            Incoming::Personal(p) => self.personal = Some(p),
            Incoming::Earlier { thread, items, earlier } => {
                if here(self, &thread) {
                    (self.earlier, self.earlier_asked) = (earlier, None);
                    let known: HashSet<&str> = self.entries.iter().map(|e| e.item.id.as_str()).collect();
                    let born = long_ago();
                    self.above = items.into_iter().filter(|i| !known.contains(i.id.as_str())).map(|i| Entry::new(i, born)).collect();
                    self.place_changes();
                }
            }
            Incoming::More(m) => {
                if m["type"] == "changed" && m["threadId"].as_str() == self.thread.as_deref() && self.browser_open() {
                    let again = self.browser.desk.changed();
                    again.into_iter().for_each(|m| self.send(m));
                }
                self.more_news(m)
            }
            Incoming::Whole { thread, item, text } => {
                if here(self, &thread) && let Some(e) = self.entries.iter_mut().find(|e| e.item.id == item) {
                    if let Kind::Tool { detail, cut, .. } = &mut e.item.kind && let Some(from) = cut.take() {
                        detail.truncate(from.min(detail.len()));
                        *detail += &model::clip(&text, 2_000_000);
                    }
                    e.width = 0.;
                }
            }
            Incoming::Forked(id) => {
                self.open(&id);
                if self.model.as_deref() != Some("chat") && !self.settings.fork_told {
                    self.settings.fork_told = true;
                    self.settings.save();
                    self.notice = "This is the copy. Both chats work in the same folder.".into();
                }
            }
            Incoming::Usage(id, value) => {
                if here(self, &id) {
                    self.usage = Some(value);
                }
            }
            Incoming::Failure(id, text) => {
                if id.is_some() && id != self.thread {
                    return;
                }
                // nothing was changed then, and the words are still in the box
                if id.is_none() && let Some(e) = self.editing.as_mut().filter(|e| e.sent) && (self.pending_opens == 0 || text.contains("Stop the reply first")) {
                    e.refused(&mut self.draft, &mut self.attachments);
                    self.notice = text;
                    return;
                }
                if id.is_none() && self.pending_opens > 0 {
                    self.pending_opens -= 1;
                    self.loading = self.pending_opens > 0;
                    // a chat that was never used is not saved, so it cannot be reopened
                    let low = text.to_lowercase();
                    if ["not found", "no rollout", "is archived"].iter().any(|w| low.contains(w)) {
                        self.new_chat(None);
                        return;
                    }
                }
                if id.is_none() && self.page == Page::Library && self.library.is_none() {
                    self.library = Some(vec![]); // a server from before the Library
                    return;
                }
                self.passing = id.is_some();
                self.notice = text;
            }
            Incoming::Mode(id, mode) => {
                if here(self, &id) {
                    self.full = mode == "full";
                }
            }
            Incoming::Transfer { from, stage, to, problem } => match (to, problem) {
                (Some(to), _) => {
                    self.notice.clear();
                    if self.settings.replies {
                        self.toast(Sound::Complete, "Chat handed over", "The other model can go on with it.", &to, None);
                    }
                    if here(self, &from) && self.page == Page::Chat {
                        self.open(&to);
                    }
                }
                (None, Some(problem)) => self.notice = problem,
                (None, None) => self.notice = format!("{stage}…"),
            },
            Incoming::Images { ready, pictures } => {
                self.images_ready = ready;
                self.pictures = pictures;
            }
            Incoming::Library(items) => self.library = Some(items),
            Incoming::ImageJob { id, percent, stage, preview } => {
                if let Some(p) = self.pictures.iter_mut().find(|p| p.id == id) {
                    (p.percent, p.stage, p.preview) = (Some(percent), stage, preview);
                }
            }
            Incoming::ImageDone(id) => {
                let words = self.pictures.iter().find(|p| p.id == id).map(|p| p.prompt.clone()).filter(|p| !p.is_empty());
                if self.settings.replies {
                    self.toast(Sound::Complete, "Picture ready", &words.unwrap_or_else(|| "Your changes are done.".into()), &format!("image:{id}"), None);
                }
            }
            Incoming::ImageFailed(text) => {
                if self.settings.replies {
                    self.toast(Sound::Error, "Picture failed", &text, "image:", None);
                }
                self.notice = text;
            }
        }
    }

    /// Moves waiting text onto the screen, faster the more there is, so it flows instead of jumping.
    fn type_out(&mut self, all: bool) -> bool {
        if self.typing.is_empty() {
            return false;
        }
        let passed = self.typed_at.elapsed().as_secs_f32().min(0.1);
        if !all && passed < 0.03 {
            return true;
        }
        self.typed_at = Instant::now();
        for (id, waiting) in &mut self.typing {
            let share = (waiting.len() as f32 * passed * 7.).ceil() as usize;
            let now: String = waiting.drain(..if all { waiting.len() } else { share.max(1).min(waiting.len()) }).collect();
            match self.entries.iter().rposition(|e| e.item.id == *id) {
                Some(at) => {
                    if let Kind::Agent(text) = &mut self.entries[at].item.kind {
                        *text += &now;
                        self.entries[at].refresh();
                    }
                }
                None => self.entries.push(Entry::new(Item { id: id.clone(), turn: String::new(), kind: Kind::Agent(now), media: vec![], versions: None, found: vec![] }, Instant::now())),
            }
        }
        self.typing.retain(|_, waiting| !waiting.is_empty());
        !self.typing.is_empty()
    }

    /// How long the chat model takes. The PC hears it at once, so every device shows the same; before a chat has begun it is the choice for new chats.
    pub fn choose_think(&mut self, id: &str) {
        self.think = Some(id.to_owned());
        if let Some(thread) = self.thread.clone() {
            self.send(json!({"op": "think", "threadId": thread, "think": id}));
        } else if !self.temporary {
            self.think_default = Some(id.to_owned());
            self.send(json!({"op": "settings", "think": id}));
        }
    }

    // Alerts

    fn alert(&mut self, sound: Sound, headline: &str, words: &str, chat: &str, ask: Option<&Ask>) {
        // helper agents are not in the list, so they stay quiet
        if self.chats.iter().any(|c| c.id == chat) || self.thread.as_deref() == Some(chat) {
            self.toast(sound, headline, words, chat, ask);
        }
    }

    fn toast(&mut self, sound: Sound, headline: &str, words: &str, target: &str, ask: Option<&Ask>) {
        let on_screen = if target.starts_with("image:") { self.page == Page::Images } else { self.page == Page::Chat && self.thread.as_deref() == Some(target) };
        let seen = on_screen && win::is_front(self.hwnd);
        let ctx = self.net.context();
        if self.settings.sounds && self.settings.each[sound as usize] && (!seen || self.settings.in_app) {
            self.alerts.ring(sound, seen, &ctx);
        }
        if seen || ask.is_some_and(|a| win::is_front(self.hwnd) && self.open_asks.iter().any(|o| o.key == a.key)) {
            return; // the card in the app is enough
        }
        let name = self.chats.iter().find(|c| c.id == target).map(|c| c.name.clone()).unwrap_or_default();
        let alert = Alert {
            id: ask.map_or(target, |a| &a.key).to_owned(),
            headline,
            words: if self.settings.details { words } else { "" },
            chat: &name,
            target,
            answer: ask.filter(|a| !a.question).map(|a| a.key.clone()),
        };
        self.alerts.show(alert, self.hwnd, self.tell.clone(), ctx);
    }

    /// Greetings, ideas and words are made up by the PC for the mode in use.
    fn ideas_mode(&self) -> Option<&str> {
        if self.page == Page::Images { Some("images") } else if self.temporary { Some("chat") } else { self.model.as_deref() }
    }

    pub fn want_ideas(&mut self) {
        self.welcome = None;
        self.ideas_asked = Instant::now();
        if let Some(mode) = self.ideas_mode() {
            self.send(json!({"op": "ideas", "mode": mode}));
        }
    }

    // Things the person does

    pub fn open(&mut self, id: &str) {
        self.page = Page::Chat;
        self.viewer = None;
        self.focus_draft = true;
        self.alerts.remove(id);
        if self.thread.as_deref() == Some(id) && !self.is_blank() {
            return;
        }
        if let Some(c) = self.chats.iter().find(|c| c.id == id) {
            self.title = c.name.clone();
        }
        self.thread = Some(id.to_owned());
        self.clear_screen();
        self.working = self.busy.contains(id);
        self.loading = true;
        self.pending_opens += 1;
        self.ask_open(id);
    }

    /// Only the newest turns; older ones follow while scrolling up.
    pub fn ask_open(&self, id: &str) {
        self.send(json!({"op": "open", "threadId": id, "limit": 30}));
    }

    /// While the window is hidden nothing gets measured, but what comes in must find its place.
    fn settle(&mut self) {
        if self.entries.is_empty() {
            self.entries = self.above.split_off(self.above.len().saturating_sub(40));
        }
    }

    /// A chat that left the list, here or on another device.
    fn forget(&mut self, id: &str) {
        self.chats.retain(|c| c.id != id);
        if let Some(f) = &mut self.found_chats {
            f.1.retain(|c| c.id != id);
        }
        if let Some(p) = &mut self.pins {
            p.chats.retain(|c| c != id);
        }
        self.alerts.remove(id);
        for set in [&mut self.busy, &mut self.waiting, &mut self.unread] {
            set.remove(id);
        }
        if self.thread.as_deref() == Some(id) {
            let page = self.page;
            self.new_chat(None);
            self.page = page; // whoever looks at pictures goes on doing so
        }
    }

    pub fn pin(&mut self, kind: &str, id: &str, on: bool) {
        self.send(json!({"op": "pin", "kind": kind, "id": id, "on": on}));
    }

    /// How long the chat model thinks, where that can be chosen.
    pub fn thinking(&self) -> Option<&str> {
        let default = self.think_default.as_deref()?;
        (self.model.as_deref() == Some("chat")).then(|| self.think.as_deref().unwrap_or(default))
    }

    pub fn undo(&mut self, item: &str, undo: Undo) {
        self.send(match undo {
            Undo::Forget(id) => json!({"op": "memoryForget", "id": id}),
            Undo::Keep(text) => json!({"op": "memorySet", "text": text}),
        });
        if let Some(e) = self.entries.iter_mut().find(|e| e.item.id == item) {
            e.item.kind = Kind::Note { text: "Undone".into(), undo: None };
            e.width = 0.;
        }
    }

    pub fn browser_open(&self) -> bool {
        self.settings.browser && self.pins.is_some() && self.page == Page::Chat && self.thread.is_some()
    }

    // Changing a sent message

    /// The PC can take this chat back to an earlier message.
    pub fn may_edit(&self) -> bool {
        self.pins.is_some() && self.online && !self.frozen && self.home.is_none()
    }

    pub fn edit(&mut self, item: Item) {
        if self.working {
            self.panel = Some(Panel::StopToEdit(item));
            return;
        }
        self.end_edit();
        let Kind::User { text, .. } = item.kind else { return };
        let attached = item.media.into_iter().map(|m| Attachment { kind: Some(Attached::Media(m.id)), ticket: 0, label: if m.picture { String::new() } else { m.name }, ..Default::default() }).collect();
        let text = self.pastes.fold(&text);
        let before = (std::mem::replace(&mut self.draft, text), std::mem::replace(&mut self.attachments, attached));
        self.editing = Some(Editing { turn: item.turn, before, sent: false, changed: Default::default() });
        self.notice.clear();
        if !self.settings.edit_told {
            self.settings.edit_told = true;
            self.settings.save();
            self.notice = "The chat goes on from the changed message. Files that were changed since then stay as they are.".into();
        }
        self.net.context().data_mut(|d| d.insert_temp(crate::chat::draft_id().with("end"), true));
        self.focus_draft = true;
    }

    /// Puts back what was in the message box before.
    pub fn end_edit(&mut self) {
        if let Some(e) = self.editing.take() {
            if !e.sent || self.draft.is_empty() && self.attachments.is_empty() {
                (self.draft, self.attachments) = e.before; // what was typed after sending stays
            }
        }
    }

    pub fn open_personal(&mut self) {
        self.personal_draft = self.personal.clone().unwrap_or_default();
        self.panel = Some(Panel::Personal);
    }

    pub fn fork(&mut self, id: &str) {
        self.send(json!({"op": "fork", "threadId": id}));
    }

    /// A fresh chat that starts from a handoff of this one. Only when the person asks for it.
    pub fn continue_in_new(&mut self, id: &str) {
        let Some(to) = self.model.clone() else { return };
        let mode = if self.thread.as_deref() == Some(id) { self.mode() } else { "safe" };
        self.send(json!({"op": "transfer", "threadId": id, "to": to, "mode": mode}));
        self.notice = "Writing the handoff…".into();
    }

    /// Older chats, once the end of the list comes near.
    pub fn more_chats(&mut self) {
        let waits = |t: &Option<Instant>| t.is_some_and(|t| t.elapsed() < Duration::from_secs(15));
        if !self.search.trim().is_empty() {
            if let Some((words, _, Some(cursor))) = &self.found_chats && self.online && *words == self.search.trim() && !waits(&self.found_asked) {
                self.found_asked = Some(Instant::now());
                self.send(json!({"op": "list", "search": words, "cursor": cursor}));
            }
            return;
        }
        if let Some(cursor) = &self.next_chats && self.online && !waits(&self.next_asked) {
            self.next_asked = Some(Instant::now());
            self.send(json!({"op": "list", "cursor": cursor}));
        }
    }

    pub fn empty_chat_label(&self) -> &'static str {
        let query = self.search.trim();
        if query.is_empty() { return "Your chats show up here"; }
        if !self.online { return "No matches in loaded chats"; }
        if query != self.searched.0 || self.searched.1.is_some() { return "Searching…"; }
        if let Some(at) = self.found_asked {
            return if at.elapsed() < Duration::from_secs(15) { "Searching…" } else { "Search timed out" };
        }
        "No matching chats"
    }

    pub(crate) fn search_chats(&mut self, ctx: &egui::Context) {
        if self.search.trim() != self.searched.0 {
            self.found_asked = None;
            self.found_chats = None;
            self.searched = (self.search.trim().to_owned(), Some(Instant::now()));
        }
        let Some(at) = self.searched.1 else { return };
        let pause = Duration::from_millis(250);
        if at.elapsed() < pause {
            ctx.request_repaint_after(pause.saturating_sub(at.elapsed()));
            return;
        }
        self.searched.1 = None;
        // a newer PC also looks into first messages, so it is asked even when every chat is here
        if self.online && !self.searched.0.is_empty() && (self.next_chats.is_some() || self.pins.is_some()) {
            self.found_asked = Some(Instant::now());
            ctx.request_repaint_after(Duration::from_secs(15));
            self.send(json!({"op": "list", "search": self.searched.0}));
        }
    }

    pub fn new_chat(&mut self, folder: Option<&str>) {
        self.new_chat_on(folder, None);
    }

    pub fn new_chat_on(&mut self, folder: Option<&str>, home: Option<&str>) {
        self.new_chat_in(folder, home, None);
    }

    pub fn new_chat_in(&mut self, folder: Option<&str>, home: Option<&str>, project: Option<&str>) {
        self.pending_opens += 1;
        self.thread = None;
        self.clear_screen();
        self.title = "New chat".into();
        (self.page, self.focus_draft) = (Page::Chat, true);
        let mut message = json!({"op": "new"});
        if let Some(f) = folder {
            message["cwd"] = json!(f);
        }
        if let Some(h) = home {
            message["home"] = json!(h);
        }
        if let Some(p) = project {
            message["project"] = json!(p);
        }
        self.send(message);
        self.want_ideas();
    }

    /// Only with the chat model; the PC keeps nothing of it and leaves the memory alone.
    /// The row turns grey at once and goes when the PC is done. Without an answer it comes back.
    pub fn delete(&mut self, id: &str) {
        self.leaving.insert(id.to_owned(), Instant::now());
        self.send(json!({"op": "delete", "threadId": id}));
    }

    /// The browser of a chat, with the controls in the person's hands. `url` is opened first.
    fn take_browser(&mut self, thread: Option<String>, url: Option<String>) {
        self.panel = None;
        let Some(id) = thread.or_else(|| self.thread.clone()) else {
            self.notice = "Open a chat first. Its browser is used for signing in.".into();
            return;
        };
        if self.thread.as_ref() != Some(&id) {
            self.open(&id);
        }
        self.page = Page::Chat;
        self.browser_away.remove(&id);
        self.settings.browser = true;
        if let Some(url) = url {
            self.send(json!({"op": "browser", "threadId": id, "do": "open", "url": url}));
            self.browser_take = Some((Instant::now(), id));
        }
    }

    pub fn new_temporary(&mut self) {
        self.fresh_for = None;
        self.pending_opens += 1;
        self.thread = None;
        self.clear_screen();
        (self.title, self.temporary) = ("Temporary chat".into(), true);
        (self.page, self.focus_draft) = (Page::Chat, true);
        self.send(json!({"op": "new", "temporary": true}));
        self.want_ideas();
    }

    fn clear_screen(&mut self) {
        self.end_edit();
        self.more.chat_changed();
        self.work.chat_changed();
        self.entries.clear();
        self.above.clear();
        (self.offset, self.glide, self.following, self.opening) = (0., None, true, self.opening + 1);
        (self.earlier, self.earlier_asked, self.trimming, self.shift, self.compacting) = (None, None, false, 0., false);
        self.asks.clear();
        self.typing.clear();
        self.notice.clear();
        self.usage = None;
        self.thought.clear();
        self.context = Value::Null;
        self.working = false;
        (self.home, self.frozen, self.temporary, self.think) = (None, false, false, None);
    }

    /// Chat mode needs no folder; coding starts by picking one.
    pub fn start_new(&mut self) {
        if self.model.as_deref() == Some("chat") { self.new_chat(None) } else { self.choose_folder() }
    }

    /// Shows a chat's folder in File Explorer.
    pub fn show_folder(&mut self, path: &str) {
        if let Err(why) = crate::host::show_folder(path) {
            self.notice = why;
        }
    }

    /// The open chat works on this computer, not on another one of the user's.
    pub fn folder_is_here(&self) -> bool {
        crate::host::is_folder(&self.cwd) && self.chats.iter().find(|c| Some(&c.id) == self.thread.as_ref()).is_none_or(|c| c.home.is_none())
    }

    pub fn choose_folder(&mut self) {
        self.folders = None;
        self.send(json!({"op": "dirs", "path": ""}));
        self.panel = Some(Panel::Folders);
    }

    /// Images sits next to the models, though the PC loads it only when a picture is asked for.
    pub fn choose_model(&mut self, name: &str) {
        self.end_edit();
        self.page = if name == "images" { Page::Images } else { Page::Chat };
        self.viewer = None;
        self.focus_draft = true;
        if self.page == Page::Images {
            self.send(json!({"op": "images"}));
            self.want_ideas();
        } else if self.model.as_deref() != Some(name) {
            if self.is_blank() {
                self.fresh_for = Some(name.to_owned());
            }
            self.send(json!({"op": "model", "name": name}));
        }
    }

    pub fn set_access(&mut self, full: bool) {
        self.full = full;
        if let Some(id) = &self.thread {
            self.send(json!({"op": "mode", "threadId": id, "mode": self.mode()}));
        }
    }

    fn mode(&self) -> &'static str {
        if self.full { "full" } else { "safe" }
    }

    pub fn uploading(&self) -> bool {
        self.attachments.iter().any(|a| a.kind.is_none())
    }

    /// While the AI works it reads a message at its next step and judges how it belongs to that.
    pub fn submit(&mut self) {
        self.submit_when(false);
    }

    /// With `later` it waits until the reply is done.
    pub fn submit_when(&mut self, later: bool) {
        let text = self.draft.trim().to_owned();
        if self.attachments.is_empty() && self.editing.is_none() && self.run_command(&text) {
            return;
        }
        if self.loading_model().is_some() {
            return; // what was typed stays in the box
        }
        if self.uploading() && (self.page == Page::Images || self.editing.is_some() || self.thread.is_none()) {
            self.send_ready = Some((self.thread.clone(), later));
            self.notice = "Sending when everything is there.".into();
            return;
        }
        if self.editing.as_ref().is_some_and(|e| e.sent) || (text.is_empty() && self.attachments.is_empty()) {
            return;
        }
        if !self.online {
            self.notice = "Not connected to your PC yet.".into();
            return;
        }
        if self.page == Page::Images {
            if text.is_empty() {
                self.notice = "Say what to draw or change.".into();
                return;
            }
            let whole = crate::paste::plain(&self.pastes.unfold(&text));
            let [pictures, _, library, _] = parts(&self.attachments);
            self.imagine(&whole, None, &[], pictures.first().cloned(), library);
        } else {
            let Some(id) = &self.thread else { return };
            let mut message = json!({"op": "send", "threadId": id, "text": self.pastes.unfold(&text), "mode": self.mode()});
            add_parts(&mut message, &self.attachments);
            if let Some(e) = &mut self.editing {
                (message["op"], message["turnId"]) = (json!("edit"), json!(e.turn));
                e.sent = true;
                e.changed = (std::mem::take(&mut self.draft), std::mem::take(&mut self.attachments));
                self.send(message);
                self.notice.clear();
                return;
            }
            if later && self.working {
                message["when"] = json!("next");
            }
            if self.more.research {
                message["think"] = json!("deep");
            }
            let skills = self.more.take();
            if !skills.is_empty() {
                message["skills"] = json!(skills);
            }
            if self.uploading() || self.outgoing.iter().any(|o| o.thread == *id && o.sent.is_none()) {
                self.outgoing.push(Outgoing { thread: id.clone(), text: self.pastes.unfold(&text), message, attachments: std::mem::take(&mut self.attachments), sent: None });
            } else {
                self.send(message);
                self.working = true;
            }
            self.to_bottom = true;
        }
        self.draft.clear();
        self.pastes.clear();
        self.attachments.clear();
        self.notice.clear();
    }

    fn attached(&mut self, ticket: u64) -> Option<&mut Attachment> {
        self.attachments.iter_mut().chain(self.outgoing.iter_mut().flat_map(|o| &mut o.attachments)).find(|a| a.ticket == ticket)
    }

    /// Sends what is complete, in the order it was written.
    pub fn flush(&mut self) {
        if !self.online {
            return;
        }
        let mut held: Vec<String> = Vec::new();
        for n in 0..self.outgoing.len() {
            let o = &mut self.outgoing[n];
            if o.sent.is_some() || held.contains(&o.thread) {
                continue;
            }
            if o.going() {
                held.push(o.thread.clone());
                continue;
            }
            add_parts(&mut o.message, &o.attachments);
            o.sent = Some(Instant::now());
            let (message, here) = (o.message.clone(), self.thread.as_ref() == Some(&o.thread));
            self.send(message);
            self.working |= here;
        }
    }

    /// The chat itself shows it now.
    fn arrived(&mut self, thread: &str) {
        self.outgoing.retain(|o| o.sent.is_none() || o.thread != thread);
    }

    pub fn take_out(&mut self, n: usize) {
        let o = self.outgoing.remove(n);
        if self.draft.is_empty() {
            self.draft = o.text;
        }
        self.flush();
    }

    pub fn try_again(&mut self, n: usize) {
        for a in self.outgoing[n].attachments.iter_mut().filter(|a| a.failed.is_some()) {
            (a.failed, a.share) = (None, 0.);
            bring(&self.net, a);
        }
    }

    pub fn imagine(&mut self, prompt: &str, parent: Option<&str>, marks: &[Mark], source: Option<String>, library: Vec<String>) -> bool {
        if !self.online {
            self.notice = "Not connected to your PC yet.".into();
            return false;
        }
        let marks: Vec<Value> = marks.iter().map(|m| json!({"x": m.x, "y": m.y, "text": m.text})).collect();
        let mut message = json!({"op": "imagine", "prompt": prompt.trim(), "shape": self.shape, "marks": marks});
        if let Some(p) = parent {
            message["parent"] = json!(p);
        }
        if let Some(s) = source {
            message["source"] = json!(s);
        }
        if !library.is_empty() {
            message["library"] = json!(library);
        }
        self.send(message);
        self.to_bottom = true;
        self.notice.clear();
        true
    }

    /// Holds a chat back so that the others get the model, or lets it go on where it was.
    pub fn pause(&mut self, id: &str, on: bool) {
        self.send(json!({"op": "pause", "threadId": id, "on": on}));
    }

    pub fn is_paused(&self) -> bool {
        self.thread.as_ref().is_some_and(|t| self.paused.contains(t))
    }

    pub fn stop(&mut self) {
        if let Some(id) = &self.thread {
            self.send(json!({"op": "stop", "threadId": id}));
        }
    }

    pub fn answer(&mut self, key: &str, ok: bool, text: &str) {
        self.answer_with(key, ok, json!({"text": text}));
    }

    /// `said` is the text, or the answers to the questions of a card.
    pub fn answer_with(&mut self, key: &str, ok: bool, mut said: Value) {
        if !self.online {
            self.notice = "Not connected to your PC yet.".into();
            return;
        }
        (said["op"], said["key"], said["ok"]) = (json!("answer"), json!(key), json!(ok));
        self.send(said);
        self.open_asks.retain(|a| a.key != key);
        self.asks.retain(|a| a.key != key);
        self.alerts.remove(key);
    }

    fn room_for(&mut self, picture: bool) -> bool {
        let room = self.attachments.iter().filter(|a| a.label.is_empty() == picture).count() < 4;
        if !room {
            self.notice = if picture { "Four pictures at most." } else { "Four files at most." }.into();
        }
        room
    }

    pub fn attach_data(&mut self, data: Vec<u8>, name: Option<String>) {
        if !self.room_for(name.is_none()) {
            return;
        }
        if data.len() > 24 << 20 {
            self.notice = format!("{} is over 24 MB.", name.as_deref().unwrap_or("The picture"));
            return;
        }
        self.tickets += 1;
        let a = Attachment { ticket: self.tickets, label: name.unwrap_or_default(), from: Some(From::Data(data.into())), ..Default::default() };
        bring(&self.net, &a);
        self.attachments.push(a);
    }

    pub fn attach_paths(&mut self, paths: Vec<PathBuf>, as_pictures: bool) {
        for path in paths {
            let name = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            let kind = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
            let picture = as_pictures || ["png", "jpg", "jpeg", "webp", "bmp", "gif"].contains(&kind.as_str());
            let size = std::fs::metadata(&path).map_or(0, |m| m.len());
            if size > most(&name) {
                self.notice = format!("{name} is over {}.", if is_film(&name) { "1 GB" } else { "24 MB" });
                continue;
            }
            if is_film(&name) {
                if self.room_for(false) {
                    self.tickets += 1;
                    let a = Attachment { ticket: self.tickets, label: name, from: Some(From::File(path)), ..Default::default() };
                    bring(&self.net, &a);
                    self.attachments.push(a);
                }
                continue;
            }
            match std::fs::read(&path) {
                Ok(data) => self.attach_data(data, (!picture).then_some(name)),
                Err(_) => self.notice = format!("Could not read {name}"),
            }
        }
        self.focus_draft = true;
    }

    /// Windows' own file dialog, on its own thread so the window keeps moving.
    pub fn pick_files(&self, pictures: bool) {
        let (tell, ctx) = (self.tell.clone(), self.net.context());
        std::thread::spawn(move || {
            let mut dialog = rfd::FileDialog::new();
            if pictures {
                dialog = dialog.add_filter("Pictures", &["png", "jpg", "jpeg", "webp", "bmp", "gif"]);
            }
            if let Some(files) = dialog.pick_files() {
                let _ = tell.send(Local::Files(files, pictures));
                ctx.request_repaint();
            }
        });
    }

    pub fn pick_for_project(&self, id: &str) {
        let (tell, ctx, id) = (self.tell.clone(), self.net.context(), id.to_owned());
        std::thread::spawn(move || {
            if let Some(files) = rfd::FileDialog::new().pick_files() {
                let _ = tell.send(Local::Project(id, files));
                ctx.request_repaint();
            }
        });
    }

    pub fn cue(&self, sound: crate::alerts::Sound) {
        if self.settings.voice_sounds {
            crate::alerts::play(sound, false);
        }
    }

    /// A chat's name as it is shown now: a title that the AI has just made is written letter by letter.
    pub fn typed(&mut self, id: &str, name: &str) -> String {
        const PACE: u64 = 32; // ms for a letter
        let Some(began) = self.titles.get(id) else { return name.to_owned() };
        let shown = (began.elapsed().as_millis() as u64 / PACE) as usize;
        if win::calm() || shown >= name.chars().count() {
            self.titles.remove(id);
            return name.to_owned();
        }
        self.net.context().request_repaint_after(Duration::from_millis(PACE));
        name.chars().take(shown).chain(" ●".chars()).collect()
    }

    /// The microphone: the first click listens, the next one takes the words over.
    pub fn talk(&mut self) {
        match &mut self.speech {
            Some(s) => {
                s.finish();
                self.cue(crate::alerts::Sound::Heard);
            }
            None => match self.net.listen() {
                Ok(s) => {
                    self.notice.clear();
                    self.speech = Some(s);
                    self.cue(crate::alerts::Sound::Listen);
                }
                Err(problem) => self.notice = problem,
            },
        }
    }

    /// Shows what came of the words that Reflex got.
    fn run_reflex(&mut self, ctx: &egui::Context) {
        for note in self.net.host.notes() {
            ctx.request_repaint();
            let words = note["words"].as_str().unwrap_or_default().to_owned();
            match note["state"].as_str().unwrap_or_default() {
                "done" | "failed" if self.more.talk.is_some() => self.talk_did(words, note["state"] == "done"),
                "done" | "failed" => self.notice = words,
                "ask" => self.reflex_ask = Some((note["session"].as_str().unwrap_or_default().to_owned(), words)),
                // "stop" and a hand on the mouse only end what it was doing; it goes on listening
                "stopped" if self.more.talk.is_some() && (words == "Stopped that" || words.ends_with("moved the mouse")) => self.talk_paused(words),
                "stopped" => {
                    self.stop_talk();
                    (self.speech, self.reflex, self.reflex_ask) = (None, None, None);
                    self.notice = words;
                }
                "model" => {
                    // what is already done goes to the AI, but not into the chat
                    let extra = json!({"did": note["did"], "careful": note["careful"] == true});
                    if self.more.talk.is_some() {
                        self.talk_asks(words, extra);
                    } else if !self.say_with(&words, extra) {
                        self.draft = words; // nothing that was said gets lost
                    }
                }
                _ => {}
            }
        }
    }

    /// A normal message to the open chat. `reflex` is what Reflex did before it passed the words on.
    pub fn say_with(&mut self, text: &str, reflex: Value) -> bool {
        let Some(id) = self.thread.clone().filter(|_| self.online && !self.frozen) else { return false };
        self.page = Page::Chat;
        let mut message = json!({"op": "send", "threadId": id, "text": text, "mode": self.mode()});
        if !reflex.is_null() {
            message["reflex"] = reflex;
        }
        self.send(message);
        (self.working, self.to_bottom) = (true, true);
        true
    }

    pub fn suggestions(&self) -> Vec<(&'static str, &'static str)> {
        let Some(typed) = self.draft.strip_prefix('/').filter(|t| !t.contains('\n')) else { return vec![] };
        let typed = typed.to_lowercase();
        COMMANDS.iter().filter(|c| c.0.starts_with(&typed)).copied().collect()
    }

    /// True when the text was a command, so it is not sent to the model.
    pub fn run_command(&mut self, text: &str) -> bool {
        let Some(line) = text.strip_prefix('/').filter(|l| !l.contains('\n')) else { return false };
        let (name, rest) = line.split_once(' ').unwrap_or((line, ""));
        let (name, rest) = (name.to_lowercase(), rest.trim());
        if name.is_empty() || name.contains('/') {
            return false;
        }
        self.draft.clear();
        self.notice.clear();
        match name.as_str() {
            "new" => self.start_new(),
            "temporary" => self.new_temporary(),
            "resume" => {
                self.settings.sidebar = true;
                self.focus_search = true;
            }
            "transfer" => {
                let wanted = match rest.to_lowercase() {
                    r if r.is_empty() => if self.model.as_deref() == Some("chat") { "coding".into() } else { "chat".into() },
                    r => r,
                };
                match &self.thread {
                    Some(id) if !self.is_blank() => {
                        if self.models.iter().any(|m| m.0 == wanted) {
                            self.send(json!({"op": "transfer", "threadId": id, "to": wanted, "mode": self.mode()}));
                            self.notice = format!("Handing over to {}…", self.label(&wanted));
                        } else {
                            self.notice = "Use /transfer coding or /transfer chat.".into();
                        }
                    }
                    _ => self.notice = "There is nothing to transfer yet.".into(),
                }
            }
            "fork" => match self.thread.clone() {
                Some(id) if !self.is_blank() => self.fork(&id),
                _ => self.notice = "There is nothing to copy yet.".into(),
            },
            "passwords" => self.panel = Some(Panel::Vault),
            "instructions" => {
                if self.personal.is_some() { self.open_personal() } else { self.notice = "Your PC does not know this yet. It needs the newer Onyx server.".into() }
            }
            "permissions" => match rest.to_lowercase() {
                r if r.contains("full") => {
                    self.set_access(true);
                    self.notice = "Access: Full PC. Nothing will ask first.".into();
                }
                r if r.contains("folder") => {
                    self.set_access(false);
                    self.notice = "Access: Folder".into();
                }
                _ => self.draft = "/permissions ".into(),
            },
            "model" => {
                if let Some(other) = self.models.iter().find(|m| Some(&m.0) != self.model.as_ref()).map(|m| m.0.clone()) {
                    self.choose_model(&other);
                }
            }
            "stats" | "context" => self.stats_open = true,
            "reflex" => self.start_reflex(),
            "settings" | "theme" => self.panel = Some(Panel::Settings),
            "image" => {
                self.choose_model("images");
                if !rest.is_empty() {
                    self.imagine(rest, None, &[], None, vec![]);
                }
            }
            "library" => self.open_library(false),
            "pictures" if self.memory.is_some() => self.look_up(rest),
            "memory" if self.memory.is_some() => self.panel = Some(Panel::Memory),
            "pictures" | "memory" => self.notice = "Your PC does not know this yet. It needs the newer Onyx server.".into(),
            "compact" => {
                if let Some(id) = &self.thread {
                    self.send(json!({"op": "compact", "threadId": id}));
                    (self.compacting, self.to_bottom) = (true, true);
                }
            }
            "rename" => match &self.thread {
                Some(id) if !rest.is_empty() => self.send(json!({"op": "rename", "threadId": id, "name": rest})),
                _ => self.draft = "/rename ".into(),
            },
            "copy" => {
                let last = self.entries.iter().rev().find_map(|e| if let Kind::Agent(t) = &e.item.kind { Some(t.clone()) } else { None });
                match last {
                    Some(text) => {
                        self.net.context().copy_text(text);
                        self.notice = "Copied the last reply.".into();
                    }
                    None => self.notice = "There is no reply yet.".into(),
                }
            }
            "status" => {
                let access = if self.full { "Full PC" } else { "Folder" };
                self.notice = [self.cwd.as_str(), self.model_label().as_str(), access, if self.working { "working" } else { "idle" }].join("  ·  ");
            }
            "stop" => self.stop(),
            "skills" => self.show_more(Sheet::Skills),
            "mcp" | "apps" => self.show_more(Sheet::Apps),
            "scheduled" => self.show_more(Sheet::Tasks),
            "research" => {
                self.page = Page::Chat;
                self.more.research = true;
                if !rest.is_empty() {
                    self.draft = rest.to_owned();
                    self.submit();
                }
            }
            "talk" => self.start_talk(),
            "export" => match self.thread.clone() {
                Some(id) if !self.is_blank() => self.export(&id),
                _ => self.notice = "There is nothing to save yet.".into(),
            },
            _ => self.notice = "Unknown command. Type / to see the list.".into(),
        }
        self.focus_draft = true;
        true
    }

    fn keys(&mut self, ctx: &egui::Context) {
        if ctx.memory(|m| m.focused()) == Some(egui::Id::unique("browser page")) {
            return; // the keys are for the page
        }
        use egui::{Key, Modifiers};
        let press = |key| ctx.input_mut(|i| i.consume_key(Modifiers::COMMAND, key));
        if press(Key::N) {
            self.start_new();
        }
        if press(Key::B) {
            self.settings.sidebar ^= true;
            self.settings.save();
        }
        if press(Key::K) {
            self.settings.sidebar = true;
            self.focus_search = true;
        }
        if press(Key::Comma) {
            self.panel = Some(Panel::Settings);
        }
        if self.panel.is_none() && self.removing.is_none() && self.viewer.is_none() && !egui::Popup::is_any_open(ctx) && ctx.input_mut(|i| i.consume_key(Modifiers::NONE, Key::Escape)) {
            // egui releases keyboard focus before delivering Escape.
            if self.settings.sidebar && ctx.memory(|m| m.had_focus_last_frame(crate::sidebar::search_id())) {
                self.search.clear();
            } else if self.selecting.on { self.selecting.stop() } else if self.more.talk.is_some() { self.stop_talk() } else if self.speech.is_some() { self.speech = None } else if self.stats_open { self.stats_open = false } else if self.editing.is_some() { self.end_edit() } else if self.draft.starts_with('/') { self.draft.clear() } else if self.working { self.stop() }
        }
        let zoom = ctx.zoom_factor();
        if (zoom - self.settings.zoom).abs() > 0.01 {
            self.settings.zoom = zoom; // Ctrl and + or - was used
            self.settings.save();
        }
    }
}

impl eframe::App for App {
    /// Runs before anything is drawn, also while the window is hidden, so alerts keep coming.
    fn logic(&mut self, ctx: &egui::Context, _: &mut eframe::Frame) {
        while let Ok(event) = self.inbox.try_recv() {
            self.handle(event, ctx);
        }
        self.alerts.tick(ctx);
        self.update.look(ctx);
        if !self.browser_open() || win::minimized(self.hwnd) {
            self.browser.hide(); // the PC makes no pictures then
            let rest = self.browser.desk.watch(false);
            rest.into_iter().for_each(|m| self.send(m));
        }
        if self.vault.tick() {
            ctx.request_repaint_after(Duration::from_secs(1));
        }
        if let Some((thread, url)) = self.vault.browse.take() {
            self.take_browser(thread, url);
        }
        if let Some((_, id)) = self.browser_take.take_if(|(at, _)| at.elapsed() > Duration::from_secs(4)) {
            self.send(json!({"op": "browser", "threadId": id, "do": "take"}));
        }
        let before = self.leaving.len();
        self.leaving.retain(|_, at| at.elapsed() < Duration::from_secs(45));
        if self.leaving.len() < before {
            self.notice = "The chat could not be deleted. Try again.".into();
        }
        let hide = self.panel == Some(Panel::Vault) && self.vault.sensitive();
        if hide != self.shielded {
            self.shielded = hide;
            crate::vault::hide_from_capture(self.hwnd, hide);
        }
        self.run_reflex(ctx);
        self.run_talk(ctx);
        ctx.data_mut(|d| d.insert_temp(crate::more::can_preview(), self.home.is_none() && self.page == Page::Chat && self.panel.is_none()));
        if let Some((lang, code)) = ctx.data_mut(|d| d.remove_temp::<(String, String)>(crate::more::wanted_preview())) {
            self.send(json!({"op": "preview", "threadId": self.thread, "code": code, "lang": lang}));
        }
        self.search_library(ctx);
        self.search_chats(ctx);
        while let Ok(event) = self.local.try_recv() {
            match event {
                Local::Files(paths, pictures) => self.attach_paths(paths, pictures),
                Local::Project(id, paths) => self.add_to_project(&id, paths),
                Local::Answer(key, ok) => self.answer(&key, ok, ""),
                Local::Show(target) if target.starts_with("image:") => self.choose_model("images"),
                Local::Show(id) => self.open(&id),
            }
        }
        if self.type_out(false) {
            ctx.request_repaint_after(Duration::from_millis(33));
        }
        let front = win::is_front(self.hwnd);
        if front != self.front {
            self.front = front;
            self.send(json!({"op": "visible", "on": front}));
            if let (true, Some(id)) = (front, &self.thread) {
                self.send(json!({"op": "seen", "threadId": id}));
            }
        }
        if !self.stats_open {
            self.context_for = None;
        } else if self.thread.is_some() && self.context_for != self.thread {
            self.context_for.clone_from(&self.thread);
            self.net.context_parts(self.thread.clone().unwrap_or_default());
        }
        if self.stats_open {
            if self.stats_asked.is_none_or(|t| t.elapsed() > Duration::from_millis(1950)) {
                self.stats_asked = Some(Instant::now());
                self.net.stats();
            }
            ctx.request_repaint_after(Duration::from_secs(2));
        }
    }

    /// Long pastes become a chip and pasted or dropped pictures are attached, before the text box sees them.
    fn raw_input_hook(&mut self, ctx: &egui::Context, raw: &mut egui::RawInput) {
        #[cfg(feature = "drive")]
        self.drive.input(ctx, raw);
        #[cfg(feature = "drive")]
        for fed in std::mem::take(&mut self.drive.fed) {
            if self.phase != Phase::Ready {
                self.handle(Event::Connected, ctx);
            }
            if let Some(m) = serde_json::from_str(&fed).ok().and_then(|v| crate::model::parse(&v)) { self.receive(m); }
        }
        frame::edges(ctx, raw);
        if self.phase != Phase::Ready || self.panel.is_some() || self.viewer.is_some() {
            return;
        }
        // typing or pasting with nothing chosen goes to the message box
        let types = raw.events.iter().any(|e| matches!(e, egui::Event::Text(_) | egui::Event::Paste(_)));
        if types && self.speech.is_none() && ctx.memory(|m| m.focused().is_none()) {
            ctx.memory_mut(|m| m.request_focus(crate::chat::draft_id()));
        }
        let writing = ctx.memory(|m| m.focused()) == Some(crate::chat::draft_id());
        let mut taken = Vec::new();
        raw.events.retain(|e| match e {
            egui::Event::Paste(text) if writing && crate::paste::is_long(text) => {
                taken.push(e.clone());
                false
            }
            egui::Event::PasteImage(_) => {
                taken.push(e.clone());
                false
            }
            _ => true,
        });
        for event in taken {
            match event {
                egui::Event::Paste(text) => {
                    let short = self.pastes.add(text); // stands in the message box for the whole text
                    raw.events.push(egui::Event::Paste(short));
                }
                egui::Event::PasteImage(picture) => {
                    let [w, h] = picture.resolution();
                    let rgba: Vec<u8> = picture.pixels().iter().flat_map(|p| [p.r(), p.g(), p.b()]).collect();
                    let mut png = std::io::Cursor::new(Vec::new());
                    if let Some(i) = image::RgbImage::from_raw(w as u32, h as u32, rgba) && i.write_to(&mut png, image::ImageFormat::Png).is_ok() {
                        self.attach_data(png.into_inner(), None);
                    }
                }
                _ => {}
            }
        }
        let dropped: Vec<PathBuf> = std::mem::take(&mut raw.dropped_files).into_iter().map(|f| f.path().to_owned()).collect();
        if !dropped.is_empty() {
            self.attach_paths(dropped, false);
        }
    }

    fn on_exit(&mut self, _: Option<&eframe::glow::Context>) {
        self.vault.close();
        self.net.host.disconnected();
    }

    fn clear_color(&self, _: &egui::Visuals) -> [f32; 4] {
        [0., 0., 0., 1.]
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        #[cfg(feature = "drive")]
        self.drive.frame(_frame.info().cpu_usage, self.entries.len());
        let ctx = ui.ctx().clone();
        let window = ui.max_rect();
        if window.width() < 300. || window.height() < 200. {
            return; // minimized: laying the chat out for no space at all would forget its place
        }
        let all = Rect::from_min_max(pos2(window.left(), window.top() + frame::BAR), window.max);
        ui.painter().rect_filled(window, 0, look::MAIN);
        if self.phase != Phase::Ready {
            frame::bar(ui, window, 0., &self.update);
            let mut area = ui.new_child(UiBuilder::new().id_salt("sign in").max_rect(all));
            self.sign_in(&mut area);
            look::edit_menu(&ctx, false);
            frame::cursor(&ctx, window);
            return;
        }
        self.keys(&ctx);
        // the list slides and the chat follows it; a narrow window lets the list lie on top
        let wide = 264_f32.min(all.width() * 0.8);
        let t = ctx.animate_bool_with_time_and_easing(egui::Id::unique("sidebar"), self.settings.sidebar, 0.24, look::ease);
        let covers = all.width() < 720.;
        frame::bar(ui, window, wide * t, &self.update);
        let left = if covers { 0. } else { wide * t };
        let main = Rect::from_min_max(pos2(all.left() + left, all.top()), all.max);
        // the browser comes in from the right; a narrow window shows it alone
        let b = ctx.animate_bool_with_time_and_easing(egui::Id::unique("browser in"), self.browser_open(), 0.24, look::ease);
        let whole = main;
        let part = if whole.width() < 720. { whole.width() } else { (whole.width() * self.settings.browser_share).clamp(320., whole.width() - 380.) };
        let pane = (b > 0.).then(|| Rect::from_min_size(pos2(whole.right() - part * b, whole.top()), vec2(part, whole.height())));
        let main = if whole.width() < 720. { whole } else { Rect::from_min_max(whole.min, pos2(whole.right() - part * b, whole.bottom())) };
        let mut area = ui.new_child(UiBuilder::new().id_salt("main").max_rect(main));
        area.set_clip_rect(main);
        self.main_view(&mut area);
        if let Some(rect) = pane {
            let mut area = ui.new_child(UiBuilder::new().id_salt("browser").max_rect(rect));
            area.set_clip_rect(rect.intersect(all));
            self.browser_pane(&mut area, whole);
        }
        if covers && t > 0. {
            let veil = area.interact(main, egui::Id::unique("veil"), egui::Sense::click());
            ui.painter().rect_filled(main, 0, Color32::from_black_alpha((150. * t) as u8));
            if veil.clicked() {
                self.settings.sidebar = false;
            }
        }
        if t > 0. {
            let side = Rect::from_min_size(all.min + vec2(wide * (t - 1.), 0.), vec2(wide, all.height()));
            ui.painter().rect_filled(side, 0, look::SIDE);
            let mut area = ui.new_child(UiBuilder::new().id_salt("side").max_rect(side));
            area.set_clip_rect(side.intersect(all));
            self.sidebar(&mut area);
        }
        self.panels(&ctx);
        self.drop_card(&ctx);
        if ctx.input(|i| !i.raw.hovered_files.is_empty()) {
            ui.painter().rect_filled(all, 0, Color32::from_black_alpha(190));
            ui.painter().text(all.center(), egui::Align2::CENTER_CENTER, "Drop to attach", look::bold(22.), look::TEXT);
        }
        look::edit_menu(&ctx, self.spell.menu.is_some());
        frame::cursor(&ctx, window);
    }
}

impl App {
    fn browser_pane(&mut self, ui: &mut egui::Ui, whole: Rect) {
        let rect = ui.max_rect();
        ui.interact(rect, egui::Id::unique("browser behind"), egui::Sense::click()); // nothing below gets the clicks
        let Some(thread) = self.thread.clone().filter(|_| self.browser_open()) else { return };
        let (net, mut closed) = (self.net.clone(), false);
        let accent = self.accent();
        let agents = self.work.agents();
        for m in self.browser.show(ui, &thread, accent, self.working, &agents, move || net.watch(), &mut closed) {
            self.send(m);
        }
        if closed {
            self.settings.browser = false;
            self.browser_away.insert(thread.clone());
            self.focus_draft = true;
        }
        // the edge can be dragged
        let edge = Rect::from_min_max(rect.min - vec2(3., 0.), pos2(rect.left() + 4., rect.bottom()));
        let r = ui.interact(edge, egui::Id::unique("browser edge"), egui::Sense::drag()).on_hover_and_drag_cursor(egui::CursorIcon::ResizeHorizontal);
        if let Some(p) = r.interact_pointer_pos().filter(|_| r.dragged() && whole.width() >= 720.) {
            self.settings.browser_share = ((whole.right() - p.x) / whole.width()).clamp(0.3, 0.7);
        }
        if r.drag_stopped() {
            self.settings.save();
        }
    }
}

/// Puts the newest chats before the older ones that were fetched already. Also says whether nothing older was here.
fn first_page(old: Vec<Chat>, mut new: Vec<Chat>, more: bool, pinned: &[String]) -> (Vec<Chat>, bool) {
    // pinned ones come along however old they are, so they do not tell how far the page reaches
    let oldest = new.iter().filter(|c| !pinned.contains(&c.id)).map(|c| c.updated).min().unwrap_or(0);
    let before = new.len();
    if more {
        let known: HashSet<String> = new.iter().map(|c| c.id.clone()).collect();
        new.extend(old.into_iter().filter(|c| c.updated <= oldest && !known.contains(&c.id)));
    }
    let whole = new.len() == before;
    new.sort_by_key(|c| std::cmp::Reverse(c.updated));
    (new, whole)
}

/// The first hits of a search, or more of them when they continue the ones that are here.
fn found_more(found: &mut Option<(String, Vec<Chat>, Option<String>)>, words: String, chats: Vec<Chat>, cursor: Option<String>, next: Option<String>) {
    match (found, cursor) {
        (found, None) => *found = Some((words, chats, next)),
        (Some(f), cursor) if f.0 == words && f.2 == cursor => {
            let known: HashSet<String> = f.1.iter().map(|c| c.id.clone()).collect();
            f.1.extend(chats.into_iter().filter(|c| !known.contains(&c.id)));
            f.2 = next;
        }
        _ => {} // too late
    }
}

/// The place right below the message that began this turn, or the newest message, and the turn's id. After other notes there.
fn under(list: &[Entry], turn: Option<&str>) -> Option<(usize, String)> {
    let user = |e: &Entry| matches!(e.item.kind, Kind::User { .. });
    let at = match turn {
        Some(turn) => list.iter().position(|e| user(e) && e.item.turn == turn),
        None => list.iter().rposition(user),
    }?;
    let notes = list[at + 1..].iter().take_while(|e| matches!(e.item.kind, Kind::Note { .. })).count();
    Some((at + 1 + notes, list[at].item.turn.clone()))
}

/// Drops this turn and everything after it. False when it is not loaded.
fn cut(entries: &mut Vec<Entry>, above: &mut Vec<Entry>, turn: &str) -> bool {
    let at = |list: &[Entry]| list.iter().position(|e| e.item.turn == turn);
    if let Some(n) = at(above) {
        above.truncate(n);
        entries.clear();
    } else if let Some(n) = at(entries) {
        entries.truncate(n);
    } else {
        return false;
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chat(id: &str, updated: i64) -> Chat {
        Chat { id: id.into(), name: id.into(), folder: String::new(), path: String::new(), updated, home: None, found: None }
    }
    fn ids(chats: &[Chat]) -> String {
        chats.iter().map(|c| c.id.as_str()).collect::<Vec<_>>().join(" ")
    }
    fn entry(turn: &str) -> Entry {
        Entry::new(Item { id: turn.into(), turn: turn.into(), kind: Kind::Line(String::new()), media: vec![], versions: None, found: vec![] }, Instant::now())
    }

    #[test]
    fn an_old_pinned_chat_does_not_open_a_gap() {
        let old = vec![chat("a", 9), chat("b", 8), chat("c", 7), chat("d", 6), chat("p", 1)];
        let (now, whole) = first_page(old.clone(), vec![chat("b", 10), chat("a", 9), chat("p", 1)], true, &["p".into()]);
        assert_eq!((ids(&now).as_str(), whole), ("b a c d p", false));
        let (now, whole) = first_page(old, vec![chat("b", 10)], false, &[]);
        assert_eq!((ids(&now).as_str(), whole), ("b", true)); // the PC has no others
    }

    #[test]
    fn hits_of_a_search_come_in_pages() {
        let mut f = None;
        found_more(&mut f, "x".into(), vec![chat("a", 1)], None, Some("1".into()));
        found_more(&mut f, "x".into(), vec![chat("a", 1), chat("b", 1)], Some("1".into()), Some("2".into()));
        found_more(&mut f, "x".into(), vec![chat("z", 1)], Some("1".into()), None); // the same page twice
        found_more(&mut f, "y".into(), vec![chat("z", 1)], Some("2".into()), None); // other words
        let (_, chats, next) = f.unwrap();
        assert_eq!((ids(&chats).as_str(), next.as_deref()), ("a b", Some("2")));
    }

    #[test]
    fn an_edit_drops_its_turn_and_what_follows() {
        let (mut e, mut a) = (vec![entry("3"), entry("3"), entry("4")], vec![entry("1"), entry("2")]);
        assert!(!cut(&mut e, &mut a, "9"));
        assert!(cut(&mut e, &mut a, "4"));
        assert_eq!((e.len(), a.len()), (2, 2));
        assert!(cut(&mut e, &mut a, "2"));
        assert_eq!((e.len(), a.len()), (0, 1));
    }
}

/// Videos and recordings may be big: they are sent straight from the disk.
pub fn is_film(name: &str) -> bool {
    let kind = name.rsplit('.').next().unwrap_or_default().to_lowercase();
    ["mp4", "mov", "m4v", "mkv", "webm", "avi", "mpg", "mpeg", "wmv", "3gp", "mp3", "m4a", "wav", "ogg", "flac", "aac", "opus"].contains(&kind.as_str())
}
pub fn most(name: &str) -> u64 {
    if is_film(name) { 1 << 30 } else { 24 << 20 }
}

/// Starts bringing it to the PC, for the first time or again.
fn bring(net: &Net, a: &Attachment) {
    let name = (!a.label.is_empty()).then(|| a.label.clone());
    match (a.from.clone(), name) {
        (Some(From::Data(data)), None) => net.upload_picture(a.ticket, data),
        (Some(From::Data(data)), name) => net.upload(a.ticket, data, name),
        (Some(From::File(path)), name) => net.upload_file(a.ticket, path, name.unwrap_or_default()),
        (None, _) => {}
    }
}
