//! Skills, connected apps, scheduled tasks, taking back what a message changed, and hands-free talking.
use crate::{
    app::{App, Entry, Page, Panel},
    icons,
    look::*,
    markdown,
    memory::field,
    model::{Item, Kind, list, strings, text},
    panels::modal,
    voice::{Voice, noise, only_stop, own_words, patience, plain, says_end, sentences},
};
use eframe::egui::{self, Align2, Color32, Rect, RichText, Sense, Stroke, Ui, UiBuilder, pos2, vec2};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

#[derive(PartialEq, Clone, Debug)]
pub enum Sheet {
    Skills,
    Skill(String),
    AddSkill,
    WriteSkill,
    Apps,
    App(String),
    OwnApp,
    Tasks,
    Task,
    Changes,
    Undo,
    Remove(Value, String), // what is sent, and what it means
    NewProject,
    Project(String),
    Move(String), // a chat
}

/// The fields of the sheets. A secret stays only until it is sent.
#[derive(Default)]
struct Draft {
    name: String,
    about: String,
    text: String,
    url: String,
    client: String,
    secret: String,
    fixed: bool, // it has its name already
    keys: std::collections::BTreeMap<String, String>, // for an MCP server
}

#[derive(Default)]
pub struct More {
    pub skills: Option<Vec<Value>>,
    skill: Value,
    blocks: Vec<markdown::Block>,
    tall: Vec<f32>,
    pub apps: Option<Vec<Value>>,
    known: Vec<Value>,
    pub tasks: Option<Vec<Value>>,
    task: Value,
    saving: bool,
    note: String,
    draft: Draft,
    pub picked: Vec<String>, // for the next message
    pub research: bool,
    diff: Option<(Vec<String>, bool)>,
    plan: Value,
    undone: Option<String>,
    pub points: HashMap<String, (u64, Vec<String>, Vec<Value>)>, // what each turn did to files
    pub talk: Option<Talk>,
    pub study: Value, // the box of a deep research: null, planning, ready or running
    pub study_height: f32,
}

impl More {
    pub fn chat_changed(&mut self) {
        (self.picked, self.research, self.diff, self.plan, self.undone, self.talk) = (vec![], false, None, Value::Null, None, None);
        self.points.clear();
        (self.study, self.study_height) = (Value::Null, 0.);
    }
    /// The skills of the next message; they are used up by it.
    pub fn take(&mut self) -> Vec<String> {
        let mut out = std::mem::take(&mut self.picked);
        if std::mem::take(&mut self.research) {
            out.push("deep-research".into());
        }
        out
    }
}

#[derive(PartialEq, Clone, Copy)]
enum Step {
    Listening,
    Thinking,
    Speaking,
}

pub struct Talk {
    step: Step,
    thread: String,
    known: HashSet<String>,
    told: HashMap<String, usize>,
    words: String,
    voice: Voice,
    orb: crate::orb::Orb,
    since: Instant,
    mic_off: bool,
    acts: bool,                 // Reflex: what is said is done at once, and answers are written
    answer: String,             // what a voice that is off would have said
    spoken: String,             // what the microphone may hear of the voice
    lines: Vec<(String, bool)>, // what Reflex did, the newest last
    retry: Instant,             // when the microphone may be tried again
}

const DAYS: [&str; 7] = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

fn new_session(tickets: &mut u64) -> String {
    *tickets += 1;
    format!("{}-{tickets}", std::process::id())
}

pub fn files(n: u64) -> String {
    format!("{n} file{}", if n == 1 { "" } else { "s" })
}

pub fn head(ui: &mut Ui, words: &str, back: bool) -> (bool, bool) {
    ui.horizontal(|ui| {
        let back = back && icon_button(ui, icons::LEFT, "Back").clicked();
        ui.label(RichText::new(words).font(bold(19.)));
        let shut = ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| icon_button(ui, icons::CLOSE, "Close").clicked()).inner;
        (back, shut)
    })
    .inner
}

pub fn note(ui: &mut Ui, words: &str) {
    ui.add(egui::Label::new(RichText::new(words).size(12.5).color(DIM)).wrap());
}

pub fn label(ui: &mut Ui, words: &str) {
    ui.add_space(8.);
    ui.label(RichText::new(words).font(bold(12.5)).color(DIM));
}

fn tools(server: &Value) -> String {
    let n = server["tools"].as_u64().unwrap_or(0);
    format!("{n} tool{}", if n == 1 { "" } else { "s" })
}

/// Two lines and a word at the end.
fn entry(ui: &mut Ui, words: &str, about: &str, state: &str, warn: bool) -> bool {
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 50.), Sense::click());
    ui.painter().rect_filled(rect.shrink2(vec2(0., 1.)), ROUND, tint(Color32::WHITE, 0.06 * hover(ui, &r)));
    let end = line(ui, state, font(12.5), if warn { WARN } else { DIM }, 200.);
    let room = rect.width() - 36. - end.size().x;
    let g = line(ui, words, font(14.), TEXT, room);
    ui.painter().galley(pos2(rect.left() + 10., rect.top() + 7.), g, TEXT);
    let g = line(ui, about, font(12.), DIM, room);
    ui.painter().galley(pos2(rect.left() + 10., rect.top() + 27.), g, DIM);
    ui.painter().galley(pos2(rect.right() - 12. - end.size().x, rect.center().y - end.size().y / 2.), end, DIM);
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked()
}

/// One of a few, side by side.
pub fn choose(ui: &mut Ui, now: &str, all: &[(&str, &str)], accent: Color32) -> Option<String> {
    let mut out = None;
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 6.;
        for (id, name) in all {
            let on = now == *id;
            if button(ui, name, if on { accent } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, None).clicked() && !on {
                out = Some((*id).to_owned());
            }
        }
    });
    out
}

/// A text field over a value inside JSON.
fn value_field(ui: &mut Ui, value: &mut Value, hint: &str, width: f32) {
    let mut words = text(value);
    if ui.add(field(&mut words, hint).desired_width(width)).changed() {
        *value = json!(words);
    }
}

fn source(from: &str) -> &'static str {
    match from {
        "you" => "Added by you",
        "claude" => "From Claude",
        "onyx" => "Comes with Onyx",
        _ => "Built in",
    }
}

fn body(skill: &str) -> &str {
    let bare = skill.trim_start_matches('\u{feff}');
    bare.strip_prefix("---").and_then(|r| r.split_once("\n---")).map_or(bare, |r| r.1.trim_start())
}

pub fn can_show(language: &str, code: &str) -> bool {
    let start = code.trim_start().get(..14).unwrap_or(code.trim_start()).to_lowercase();
    ["html", "htm", "svg", "css", "js", "javascript", "md", "markdown"].contains(&language.to_lowercase().as_str()) || ["<!doctype html", "<html", "<svg"].iter().any(|s| start.starts_with(s))
}

pub fn can_preview() -> egui::Id {
    egui::Id::unique("previews work here")
}

pub fn wanted_preview() -> egui::Id {
    egui::Id::unique("preview this code")
}

impl App {
    pub fn more_news(&mut self, m: Value) {
        let here = m["threadId"].as_str().is_some_and(|t| self.thread.as_deref() == Some(t));
        let all = |k: &str| list(&m[k]).to_vec();
        let turn = text(&m["turnId"]);
        match m["type"].as_str().unwrap_or_default() {
            "skills" => self.more.skills = Some(all("skills")),
            "skill" => {
                self.more.blocks = markdown::parse(body(m["text"].as_str().unwrap_or_default()));
                self.more.tall.clear();
                self.more.skill = m;
            }
            "skillAdded" => {
                self.more.note = "It is switched off: read it, then switch it on.".into();
                if let Some(name) = strings::<Vec<_>>(&m["names"]).into_iter().next() {
                    self.show_skill(name);
                }
            }
            "connectors" => {
                (self.more.apps, self.more.known) = (Some(all("connected")), all("known"));
                self.more.note.clear();
                if self.panel == Some(Panel::More(Sheet::OwnApp)) && self.more.saving {
                    self.panel = Some(Panel::More(Sheet::Apps));
                }
                self.more.saving = false;
            }
            "connectorOpen" => {
                self.more.note.clear();
                if let Some(url) = m["url"].as_str().filter(|u| u.starts_with("https://")) {
                    self.net.context().open_url(egui::OpenUrl::new_tab(url));
                }
            }
            "schedule" => {
                self.more.tasks = Some(all("tasks"));
                if std::mem::take(&mut self.more.saving) && self.panel == Some(Panel::More(Sheet::Task)) {
                    self.panel = Some(Panel::More(Sheet::Tasks));
                }
            }
            "undoPoints" if here => {
                self.more.points = m["turns"].as_object().into_iter().flatten().map(|(turn, p)| (turn.clone(), (p["files"].as_u64().unwrap_or(0), strings(&p["show"]), list(&p["list"]).to_vec()))).collect();
                self.place_changes();
            }
            "changed" if here => {
                self.more.undone = None;
                self.more.points.insert(turn, (m["files"].as_u64().unwrap_or(0), strings(&m["show"]), list(&m["list"]).to_vec()));
                self.place_changes();
            }
            "work" if here => {
                self.work.receive(&m);
                self.place_changes();
                self.to_bottom |= self.following;
            }
            "projects" | "project" | "projectMade" => self.projects_news(&m),
            "many" => self.many_done(&m),
            "changes" if here => self.more.diff = Some((m["diff"].as_str().unwrap_or_default().lines().map(str::to_owned).collect(), m["cut"] == true)),
            "research" if here => {
                self.more.study = m["plan"].clone();
                self.to_bottom |= self.following;
            }
            "undoPlan" if here => {
                self.more.plan = m;
                self.panel = Some(Panel::More(Sheet::Undo));
            }
            "undone" if here => {
                let failed: Vec<String> = strings(&m["failed"]);
                let words = files(list(&m["files"]).len() as u64) + &if failed.is_empty() { String::new() } else { format!(". Not possible for {}", failed.join(", ")) };
                if m["back"] == true { self.notice = format!("Put back again: {words}") } else { self.more.undone = Some(format!("Undone: {words}")) }
            }
            "preview" if here => {
                if let Some(id) = &self.thread {
                    self.browser_away.remove(id);
                }
                (self.settings.browser, self.panel) = (true, None);
            }
            "exported" => {
                self.notice.clear();
                self.net.save_as(format!("library/{}", text(&m["id"])), text(&m["name"]));
            }
            _ => {}
        }
    }

    /// The reply that is being written.
    pub fn live_turn(&self) -> Option<String> {
        self.entries.last().filter(|_| self.working).map(|e| e.item.turn.clone())
    }

    /// Puts the card with plan, helpers and files under the last item of its turn, or takes it away.
    pub fn place_changes(&mut self) {
        let live = self.live_turn();
        let mut turns: HashSet<String> = self.more.points.iter().filter(|p| p.1.0 > 0).map(|p| p.0.clone()).chain(self.work.turns().cloned()).collect();
        turns.retain(|t| Some(t) != live.as_ref()); // that one is drawn at the end
        for list in [&mut self.entries, &mut self.above] {
            list.retain(|e| !matches!(e.item.kind, Kind::Changed) || turns.contains(&e.item.turn));
        }
        for turn in &turns {
            let id = format!("changed-{turn}");
            let recent = self.entries.iter().any(|e| e.item.turn == *turn && e.item.id != id);
            let list = if recent { &mut self.entries } else { &mut self.above };
            let old = list.iter().position(|e| e.item.id == id);
            let height = old.map(|at| list.remove(at).height);
            let Some(at) = list.iter().rposition(|e| e.item.turn == *turn) else { continue };
            let mut e = Entry::new(Item { id, turn: turn.clone(), kind: Kind::Changed, media: vec![], versions: None, found: vec![] }, Instant::now());
            e.height = height.unwrap_or(56.);
            if recent && height.is_none() && !self.following && list[..=at].iter().map(|e| e.height).sum::<f32>() < self.offset {
                self.shift += e.height; // what is being read stays where it is
            }
            list.insert(at + 1, e);
        }
    }

    pub fn show_more(&mut self, sheet: Sheet) {
        self.more.note.clear();
        self.notice.clear();
        match &sheet {
            Sheet::Skills => self.send(json!({"op": "skills"})),
            Sheet::Apps => self.send(json!({"op": "connectors"})),
            Sheet::Tasks => self.send(json!({"op": "schedule"})),
            _ => {}
        }
        self.panel = Some(Panel::More(sheet));
    }

    fn show_skill(&mut self, name: String) {
        self.more.skill = Value::Null;
        self.send(json!({"op": "skillRead", "name": name}));
        self.panel = Some(Panel::More(Sheet::Skill(name)));
    }

    pub fn see_changes(&mut self, turn: &str) {
        self.more.diff = None;
        self.send(json!({"op": "changes", "threadId": self.thread, "turnId": turn}));
        self.panel = Some(Panel::More(Sheet::Changes));
    }
    pub fn look_undo(&self, turn: &str) {
        self.send(json!({"op": "undoLook", "threadId": self.thread, "turnId": turn}));
    }
    pub fn preview_file(&self, file: &str) {
        self.send(json!({"op": "preview", "threadId": self.thread, "file": file}));
    }
    pub fn export(&mut self, id: &str) {
        self.send(json!({"op": "export", "threadId": id}));
        self.notice = "Saving…".into();
    }

    /// Above the message box: what the next message is sent with, and the way back after an undo.
    pub fn more_line(&mut self, ui: &mut Ui) {
        if let Some(words) = self.more.undone.clone() {
            ui.horizontal(|ui| {
                ui.label(RichText::new(words).size(13.).color(DIM));
                if link(ui, "Put back again") {
                    self.send(json!({"op": "undoBack", "threadId": self.thread}));
                    self.more.undone = None;
                }
                if icon_button_in(ui, icons::CLOSE, "Close", 24., Color32::TRANSPARENT, DIM).clicked() {
                    self.more.undone = None;
                }
            });
        }
        if !self.more.research && self.more.picked.is_empty() {
            return;
        }
        ui.horizontal_wrapped(|ui| {
            ui.spacing_mut().item_spacing.x = 6.;
            if self.more.research && chip(ui, "Deep research") {
                self.more.research = false;
            }
            self.more.picked.retain(|name| !chip(ui, name));
        });
    }

    pub fn more_panel(&mut self, ctx: &egui::Context, sheet: Sheet) -> bool {
        if matches!(sheet, Sheet::NewProject | Sheet::Project(_) | Sheet::Move(_)) {
            return self.project_panel(ctx, sheet);
        }
        let accent = if self.settings.theme == 0 { THEMES[2].1 } else { self.accent() };
        let mut out: Vec<Value> = vec![];
        let mut go: Option<Sheet> = None;
        let mut read: Option<String> = None;
        let mut leave = false; // back to the chat
        let height = (ctx.content_rect().height() - 210.).clamp(160., 520.);
        let wide = if sheet == Sheet::Changes { 760. } else { 560. };
        let (shut, done) = modal(ctx, "more", wide, |ui| {
            let (title, back) = match &sheet {
                Sheet::Skills => ("Skills".to_owned(), None),
                Sheet::Skill(name) => (name.clone(), Some(Sheet::Skills)),
                Sheet::AddSkill => ("Add a skill".into(), Some(Sheet::Skills)),
                Sheet::WriteSkill => ("Write a skill".into(), Some(Sheet::Skills)),
                Sheet::Apps => ("MCP servers".into(), None),
                Sheet::App(id) => (self.more.apps.iter().flatten().find(|a| a["id"] == **id).map(|a| text(&a["name"])).unwrap_or_default(), Some(Sheet::Apps)),
                Sheet::OwnApp => (if self.more.draft.fixed { self.more.draft.name.clone() } else { "Add an MCP server".into() }, Some(Sheet::Apps)),
                Sheet::Tasks => ("Scheduled".into(), None),
                Sheet::Task => (if self.more.task["id"].is_string() { "Task" } else { "New task" }.into(), Some(Sheet::Tasks)),
                Sheet::Changes => ("Changes".into(), None),
                Sheet::Undo => ("Undo".into(), None),
                Sheet::Remove(..) => ("Are you sure?".into(), None),
                Sheet::NewProject | Sheet::Project(_) | Sheet::Move(_) => Default::default(),
            };
            let (left, shut) = head(ui, &title, back.is_some());
            if left {
                go = back;
            }
            // what went wrong, or what is being waited for
            let words = if self.notice.is_empty() { self.more.note.clone() } else { self.notice.clone() };
            if !words.is_empty() {
                ui.add(egui::Label::new(RichText::new(words).size(13.).color(WARN)).wrap());
            }
            if sheet == Sheet::Changes {
                self.changes_sheet(ui, height);
                return shut;
            }
            egui::ScrollArea::vertical().id_salt(format!("{sheet:?}")).max_height(height).min_scrolled_height(height).auto_shrink([false, true]).show(ui, |ui| {
                ui.set_max_width(ui.available_width() - 14.);
                ui.spacing_mut().item_spacing.y = 6.;
                let more = &mut self.more;
                match &sheet {
                    Sheet::Skills => {
                        note(ui, "Instructions for special jobs, the same kind Claude uses. The AI picks a fitting one by itself, or you choose one with +.");
                        if row(ui, Some(icons::DOWNLOAD), "Add from GitHub", "", false, 38.).clicked() {
                            more.draft = Draft::default();
                            go = Some(Sheet::AddSkill);
                        }
                        if row(ui, Some(icons::EDIT), "Write a skill", "", false, 38.).clicked() {
                            more.draft = Draft::default();
                            go = Some(Sheet::WriteSkill);
                        }
                        match &more.skills {
                            None => waits(ui),
                            Some(all) => {
                                for s in all {
                                    let about = format!("{} · {}", source(s["from"].as_str().unwrap_or_default()), text(&s["about"]));
                                    if entry(ui, &text(&s["name"]), &about, if s["on"] == true { "" } else { "Off" }, false) {
                                        read = Some(text(&s["name"]));
                                    }
                                }
                            }
                        }
                    }
                    Sheet::Skill(name) => {
                        let Some(s) = more.skills.iter().flatten().find(|s| s["name"] == **name).cloned() else { return waits(ui) };
                        let mut on = s["on"] == true;
                        if toggle(ui, &mut on, "On", accent) {
                            out.push(json!({"op": "skillSet", "name": name, "on": on}));
                        }
                        ui.horizontal(|ui| {
                            if on && button(ui, "Use in this chat", RAISED2, TEXT, None).clicked() {
                                if !more.picked.contains(name) {
                                    more.picked.push(name.clone());
                                }
                                leave = true;
                            }
                            if s["from"] == "you" {
                                if button(ui, "Change", RAISED2, TEXT, None).clicked() {
                                    more.draft = Draft { name: name.clone(), about: text(&s["about"]), text: body(more.skill["text"].as_str().unwrap_or_default()).to_owned(), fixed: true, ..Default::default() };
                                    go = Some(Sheet::WriteSkill);
                                }
                                if button(ui, "Remove", RAISED2, WARN, None).clicked() {
                                    go = Some(Sheet::Remove(json!({"op": "skillRemove", "name": name}), format!("\"{name}\" is deleted from the PC, for every device.")));
                                }
                            }
                        });
                        let with: Vec<String> = strings(&more.skill["files"]);
                        note(ui, &format!("{}{}", source(s["from"].as_str().unwrap_or_default()), if with.len() > 1 { format!(" · files: {}", with.join(", ")) } else { String::new() }));
                        ui.separator();
                        if more.skill.is_null() { waits(ui) } else { markdown::show(ui, &more.blocks, &mut more.tall, accent) }
                    }
                    Sheet::AddSkill => {
                        note(ui, "Open the skill's folder on GitHub and paste its address. It arrives switched off, so you can read it first.");
                        ui.add(field(&mut more.draft.url, "https://github.com/…").desired_width(f32::INFINITY));
                        if button(ui, "Add", RAISED2, TEXT, None).clicked() && !more.draft.url.trim().is_empty() {
                            more.note = "Getting it…".into();
                            out.push(json!({"op": "skillAdd", "url": more.draft.url.trim()}));
                        }
                    }
                    Sheet::WriteSkill => {
                        let d = &mut more.draft;
                        label(ui, "Name");
                        ui.add_enabled(!d.fixed, field(&mut d.name, "weekly-report").desired_width(f32::INFINITY));
                        label(ui, "When to use it");
                        ui.add(field(&mut d.about, "When I ask for my weekly report").desired_width(f32::INFINITY));
                        label(ui, "What to do");
                        long_field(ui, &mut d.text, "Step by step", 10);
                        if button(ui, "Save", RAISED2, TEXT, None).clicked() && ![&d.name, &d.about, &d.text].iter().any(|t| t.trim().is_empty()) {
                            out.push(json!({"op": "skillWrite", "name": d.name.trim(), "about": d.about.trim(), "text": d.text}));
                            go = Some(Sheet::Skills);
                        }
                    }
                    Sheet::Apps => {
                        note(ui, "They give the AI more tools and your other apps. Add one here, or ask the AI in a chat to add it. Before it changes anything there, it asks you.");
                        if row(ui, Some(icons::ADD), "Add an MCP server", "", false, 38.).clicked() {
                            more.draft = Draft::default();
                            go = Some(Sheet::OwnApp);
                        }
                        if more.apps.as_ref().is_some_and(|a| !a.is_empty()) {
                            label(ui, "Connected");
                        }
                        for a in more.apps.iter().flatten() {
                            let (state, warn) = match a["state"].as_str().unwrap_or_default() {
                                _ if a["on"] == false => ("Off", false),
                                "ready" => ("Connected", false),
                                "signIn" => ("Sign in", true),
                                "keys" => ("Needs a key", true),
                                "own" => ("Needs an app ID", true),
                                _ => ("Problem", true),
                            };
                            let about = [
                                if a["state"] == "ready" { tools(a) } else { String::new() },
                                if a["kind"] == "program" { "program on the PC" } else { "web" }.into(),
                                if a["by"] == "AI" { "added by the AI" } else { "" }.into(),
                            ];
                            if entry(ui, &text(&a["name"]), &about.into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · "), state, warn) {
                                go = Some(Sheet::App(text(&a["id"])));
                            }
                        }
                        if more.apps.is_none() {
                            waits(ui);
                        }
                        if !more.known.is_empty() {
                            label(ui, "Available");
                        }
                        for k in more.known.clone() {
                            let own = k["signIn"] == "own";
                            let state = if own { "Needs an app ID" } else if k["signIn"] == "open" { "No sign-in" } else if k["signIn"] == "program" { "Runs on the PC" } else { "" };
                            if entry(ui, &text(&k["name"]), &text(&k["about"]), state, false) {
                                if own {
                                    more.draft = Draft { name: text(&k["name"]), url: text(&k["url"]), fixed: true, ..Default::default() };
                                    go = Some(Sheet::OwnApp);
                                } else {
                                    more.note = format!("Connecting {}…", text(&k["name"]));
                                    out.push(json!({"op": "connectorAdd", "name": k["name"], "url": k["url"]}));
                                }
                            }
                        }
                    }
                    Sheet::App(id) => {
                        let Some(a) = more.apps.iter().flatten().find(|a| a["id"] == **id).cloned() else { return };
                        let (name, ask) = (text(&a["name"]), text(&a["ask"]));
                        let problem = text(&a["problem"]);
                        note(ui, &if !problem.is_empty() { problem } else if a["state"] == "ready" { "Connected.".into() } else if a["state"] == "keys" { "It needs a key from you. Only this server gets it, the AI never sees it.".into() } else { "Not signed in.".into() });
                        let needs: Vec<String> = strings(&a["needs"]);
                        for key in &needs {
                            ui.add(field(more.draft.keys.entry(key.clone()).or_default(), key).password(true).desired_width(f32::INFINITY));
                        }
                        let filled = needs.iter().all(|k| more.draft.keys.get(k).is_some_and(|v| !v.trim().is_empty()));
                        if !needs.is_empty() && ui.add_enabled_ui(filled, |ui| button(ui, "Save and connect", accent, Color32::BLACK, None).clicked()).inner {
                            out.push(json!({"op": "connectorKeys", "id": id, "values": std::mem::take(&mut more.draft.keys)}));
                            more.note = "Connecting…".into();
                        }
                        if a["state"] == "own" {
                            if button(ui, "Enter the app ID", accent, Color32::BLACK, None).clicked() {
                                more.draft = Draft { name: name.clone(), url: text(&a["url"]), fixed: true, ..Default::default() };
                                go = Some(Sheet::OwnApp);
                            }
                        } else if a["state"] != "ready" && a["state"] != "keys" && button(ui, if a["kind"] == "program" || a["state"] == "problem" { "Try again" } else { "Sign in" }, accent, Color32::BLACK, None).clicked() {
                            out.push(json!({"op": "connectorSignIn", "id": id}));
                        }
                        let mut on = a["on"] != false;
                        if toggle(ui, &mut on, "On", accent) {
                            out.push(json!({"op": "connectorSet", "id": id, "on": on}));
                        }
                        label(ui, "Asks you");
                        if let Some(to) = choose(ui, &ask, &[("changes", "Before it changes something"), ("always", "Every time"), ("never", "Never")], accent) {
                            out.push(json!({"op": "connectorSet", "id": id, "ask": to}));
                        }
                        if ask == "never" {
                            note(ui, &format!("The AI can send, change and delete things in {name} without asking."));
                        }
                        ui.add_space(8.);
                        if button(ui, "Remove", RAISED2, WARN, None).clicked() {
                            go = Some(Sheet::Remove(json!({"op": "connectorRemove", "id": id}), format!("The AI can no longer use {name}.")));
                        }
                        label(ui, if a["kind"] == "program" { "Runs on the PC" } else { "Address" });
                        ui.add(egui::Label::new(RichText::new(text(&a["source"])).font(mono(12.5))).selectable(true).wrap());
                        if !list(&a["list"]).is_empty() {
                            label(ui, &tools(&a));
                        }
                        for t in list(&a["list"]) {
                            ui.add(egui::Label::new(RichText::new(text(&t["name"])).font(mono(13.))).selectable(true));
                            let (about, change) = (text(&t["about"]), if t["reads"] == true { "" } else { "can change things" });
                            note(ui, &[about.as_str(), change].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · "));
                            ui.add_space(4.);
                        }
                    }
                    Sheet::OwnApp => {
                        let d = &mut more.draft;
                        if d.fixed {
                            note(ui, &format!("{} only lets registered programs in. Create an OAuth client in its developer settings, allow this return address, and enter its ID here:", d.name));
                            let back = "http://127.0.0.1:8787/connect/done";
                            ui.horizontal(|ui| {
                                ui.add(egui::Label::new(RichText::new(back).font(mono(13.))).selectable(true));
                                markdown::copy_button(ui, back, 1);
                            });
                        } else {
                            note(ui, "Paste its web address, its command, or the JSON settings from its page. A command runs as a program on your PC, so add only what you trust.");
                            long_field(ui, &mut d.url, "https://…/mcp, npx -y package, or JSON", 4);
                            ui.add(field(&mut d.name, "Name, optional").desired_width(f32::INFINITY));
                        }
                        ui.add(field(&mut d.client, if d.fixed { "App ID (client ID)" } else { "App ID, only if it needs one" }).desired_width(f32::INFINITY));
                        ui.add(field(&mut d.secret, "App secret, if it gives you one").password(true).desired_width(f32::INFINITY));
                        let ready = !d.url.trim().is_empty() && (!d.fixed || !d.client.trim().is_empty());
                        if ui.add_enabled_ui(ready, |ui| button(ui, "Connect", RAISED2, TEXT, None).clicked()).inner {
                            out.push(json!({"op": "connectorAdd", "name": d.name.trim(), "url": d.url.trim(), "clientId": d.client.trim(), "clientSecret": std::mem::take(&mut d.secret).trim()}));
                            (more.note, more.saving) = ("Connecting…".into(), true);
                        }
                    }
                    Sheet::Tasks => {
                        note(ui, "The AI does these by itself, each time in a new chat, while the PC is on.");
                        if row(ui, Some(icons::ADD), "New task", "", false, 38.).clicked() {
                            more.task = json!({"name": "", "prompt": "", "model": "chat", "mode": "safe", "research": false, "when": {"kind": "daily", "time": "08:00", "date": today(), "days": [], "every": 4}});
                            go = Some(Sheet::Task);
                        }
                        match &more.tasks {
                            None => waits(ui),
                            Some(all) => {
                                for t in all {
                                    let problem = text(&t["problem"]);
                                    let about = if problem.is_empty() { text(&t["words"]) } else { format!("{} · {problem}", text(&t["words"])) };
                                    let state = if t["running"] == true { "Running" } else if t["waits"] == true { "Waiting until the PC is free" } else if t["on"] == false { "Off" } else { "" };
                                    if entry(ui, &text(&t["name"]), &about, state, false) {
                                        more.task = t.clone();
                                        go = Some(Sheet::Task);
                                    }
                                }
                            }
                        }
                    }
                    Sheet::Task => {
                        let t = &mut more.task;
                        label(ui, "Name");
                        value_field(ui, &mut t["name"], "Morning news", f32::INFINITY);
                        label(ui, "What to do");
                        let mut words = text(&t["prompt"]);
                        if long_field(ui, &mut words, "Look up … and give me a short summary.", 4) {
                            t["prompt"] = json!(words);
                        }
                        label(ui, "How often");
                        let kind = text(&t["when"]["kind"]);
                        if let Some(to) = choose(ui, &kind, &[("daily", "On chosen days"), ("once", "Once"), ("hours", "Every few hours")], accent) {
                            t["when"]["kind"] = json!(to);
                        }
                        if kind == "daily" {
                            let mut days: Vec<u64> = list(&t["when"]["days"]).iter().filter_map(Value::as_u64).collect();
                            ui.horizontal(|ui| {
                                ui.spacing_mut().item_spacing.x = 4.;
                                for (n, day) in DAYS.iter().enumerate() {
                                    let on = days.contains(&(n as u64));
                                    if button(ui, day, if on { accent } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, Some(58.)).clicked() {
                                        if on { days.retain(|d| *d != n as u64) } else { days.push(n as u64) }
                                        days.sort();
                                        t["when"]["days"] = json!(days);
                                    }
                                }
                            });
                            if days.is_empty() {
                                note(ui, "No day chosen means every day.");
                            }
                        }
                        ui.horizontal(|ui| {
                            if kind == "hours" {
                                let mut every = t["when"]["every"].as_u64().unwrap_or(4);
                                ui.label("Every");
                                if ui.add(egui::DragValue::new(&mut every).range(1..=168)).changed() {
                                    t["when"]["every"] = json!(every);
                                }
                                ui.label("hours");
                            } else {
                                if kind == "once" {
                                    if !t["when"]["date"].is_string() {
                                        t["when"]["date"] = json!(today());
                                    }
                                    value_field(ui, &mut t["when"]["date"], "2026-12-31", 130.);
                                }
                                if !t["when"]["time"].is_string() {
                                    t["when"]["time"] = json!("08:00");
                                }
                                value_field(ui, &mut t["when"]["time"], "08:00", 80.);
                                note(ui, if kind == "once" { "Year-month-day and 24-hour time" } else { "24-hour time" });
                            }
                        });
                        label(ui, "Model");
                        let names: Vec<(&str, &str)> = self.models.iter().map(|m| (m.0.as_str(), m.1.as_str())).collect();
                        if let Some(to) = choose(ui, &text(&t["model"]), &names, accent) {
                            t["model"] = json!(to);
                        }
                        label(ui, "Access");
                        if let Some(to) = choose(ui, &text(&t["mode"]), &[("safe", "Folder"), ("full", "Full PC")], accent) {
                            t["mode"] = json!(to);
                        }
                        note(ui, if t["mode"] == "full" { "Full PC never asks, also when nobody is there." } else { "Folder asks you before anything outside its folder, and waits for your answer." });
                        let mut deep = t["research"] == true;
                        if toggle(ui, &mut deep, "Deep research, with a report", accent) {
                            t["research"] = json!(deep);
                        }
                        ui.horizontal_wrapped(|ui| {
                            if button(ui, "Save", accent, Color32::BLACK, None).clicked() && !text(&t["prompt"]).trim().is_empty() {
                                let mut m = t.clone();
                                m["op"] = json!("scheduleSet");
                                out.push(m);
                                more.saving = true;
                            }
                            let Some(id) = t["id"].as_str() else { return };
                            let mut act = |op: &str, extra: Value| {
                                out.push(json!({"op": op, "id": id, "on": extra}));
                                more.saving = true;
                            };
                            if button(ui, "Run now", RAISED2, TEXT, None).clicked() {
                                act("scheduleRun", Value::Null);
                            }
                            let on = t["on"] != false;
                            if button(ui, if on { "Pause" } else { "Switch on" }, RAISED2, TEXT, None).clicked() {
                                act("scheduleOn", json!(!on));
                            }
                            if t["thread"].is_string() && button(ui, "Open the last run", RAISED2, TEXT, None).clicked() {
                                read = t["thread"].as_str().map(str::to_owned);
                            }
                            if button(ui, "Delete", RAISED2, WARN, None).clicked() {
                                go = Some(Sheet::Remove(json!({"op": "scheduleRemove", "id": id}), format!("\"{}\" no longer runs. Its chats stay.", text(&t["name"]))));
                            }
                        });
                    }
                    Sheet::Undo => {
                        let all = list(&more.plan["files"]);
                        let does = all.iter().filter(|f| f["how"] != "kept").count() as u64;
                        note(ui, if does == 0 { "Nothing is left to undo." } else { "The files go back to how they were before this message. Later messages of this chat are undone too. The chat itself stays." });
                        for (how, title) in [("restored", "Put back"), ("deleted", "Removed, because they were new"), ("kept", "Left alone, because they were changed afterwards")] {
                            let some: Vec<String> = all.iter().filter(|f| f["how"] == how).map(|f| text(&f["name"])).collect();
                            if !some.is_empty() {
                                label(ui, title);
                                for name in some {
                                    ui.label(RichText::new(name).font(mono(13.)));
                                }
                            }
                        }
                        ui.add_space(8.);
                        if does > 0 && button(ui, &format!("Undo {}", files(does)), RAISED2, WARN, None).clicked() {
                            out.push(json!({"op": "undo", "threadId": self.thread, "turnId": more.plan["turnId"]}));
                            leave = true;
                        }
                    }
                    Sheet::Remove(what, means) => {
                        ui.add(egui::Label::new(RichText::new(means).size(14.)).wrap());
                        ui.add_space(6.);
                        if button(ui, if what["op"] == "scheduleRemove" { "Delete" } else { "Remove" }, RAISED2, WARN, None).clicked() {
                            out.push(what.clone());
                            leave = what["op"] == "projectRemove";
                            go = (!leave).then(|| match what["op"].as_str() {
                                Some("skillRemove") => Sheet::Skills,
                                Some("connectorRemove") => Sheet::Apps,
                                _ => Sheet::Tasks,
                            });
                        }
                    }
                    Sheet::Changes | Sheet::NewProject | Sheet::Project(_) | Sheet::Move(_) => {}
                }
            });
            shut
        });
        for m in out {
            self.notice.clear();
            self.send(m);
        }
        match read {
            Some(id) if sheet == Sheet::Task => {
                self.open(&id);
                return true;
            }
            Some(name) => self.show_skill(name),
            None => {}
        }
        match go {
            Some(to @ (Sheet::Skills | Sheet::Apps | Sheet::Tasks)) => self.show_more(to),
            Some(to) => {
                self.notice.clear();
                self.more.note.clear();
                self.panel = Some(Panel::More(to));
            }
            None => {}
        }
        leave || shut || done
    }

    fn changes_sheet(&self, ui: &mut Ui, height: f32) {
        let Some((lines, cut)) = &self.more.diff else {
            let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), height), Sense::hover());
            return spinner(ui, rect.center(), 10., DIM);
        };
        egui::ScrollArea::both().id_salt("diff").max_height(height).min_scrolled_height(height).auto_shrink([false, false]).show_rows(ui, 17., lines.len(), |ui, rows| {
            ui.spacing_mut().item_spacing.y = 2.;
            for l in &lines[rows] {
                let quiet = ["diff", "index", "---", "+++", "new file", "deleted file", "@@"].iter().any(|s| l.starts_with(s));
                let color = if quiet { DIM } else if l.starts_with('+') { THEMES[2].1 } else if l.starts_with('-') { WARN } else { TEXT };
                ui.add(egui::Label::new(RichText::new(if l.is_empty() { " " } else { l }).font(mono(12.5)).color(color)).extend());
            }
        });
        if *cut {
            note(ui, "Only the beginning is shown.");
        }
    }

    // Hands-free: it listens, sends when you pause, reads the answer out and listens again. The microphone stays open all the time,
    // so you can talk while it thinks or speaks. Reflex is the same without a voice: it acts while you speak, until you end it.

    pub fn start_talk(&mut self) {
        self.begin_talk(false);
    }

    pub fn start_reflex(&mut self) {
        self.begin_talk(true);
    }

    fn begin_talk(&mut self, acts: bool) {
        let open = self.thread.is_some() && self.online && !self.frozen && self.page == Page::Chat;
        if !open && !acts {
            self.notice = "Open a chat first.".into();
            return;
        }
        self.page = Page::Chat;
        (self.reflex, self.reflex_ask, self.speech, self.panel) = (None, None, None, None);
        self.notice.clear();
        let (ctx, net) = (self.net.context(), self.net.clone());
        self.more.talk = Some(Talk {
            step: Step::Listening,
            thread: self.thread.clone().unwrap_or_default(),
            known: HashSet::new(),
            told: HashMap::new(),
            words: String::new(),
            // a voice that is never used does not get the one on the PC ready
            voice: Voice::start(move |words| if acts { None } else { net.voice(words) }, move || ctx.request_repaint()),
            orb: Default::default(),
            since: Instant::now(),
            mic_off: false,
            acts,
            answer: String::new(),
            spoken: String::new(),
            lines: vec![],
            retry: Instant::now(),
        });
        self.open_ear();
        if self.speech.is_some() {
            self.cue(crate::alerts::Sound::Listen);
        }
    }

    pub fn stop_talk(&mut self) {
        if self.more.talk.take().is_some() {
            self.cue(crate::alerts::Sound::Heard);
            if let Some(id) = self.reflex.take() {
                self.net.host.hear(&id, "", true);
            }
            self.speech = None;
            self.focus_draft = true;
        }
    }

    /// Begins to listen anew. What was heard and not sent is forgotten.
    fn open_ear(&mut self) {
        self.speech = None;
        let Some(t) = &mut self.more.talk else { return };
        if t.mic_off || t.retry > Instant::now() {
            return;
        }
        match self.net.listen() {
            Ok(s) => self.speech = Some(s),
            Err(problem) => {
                self.stop_talk();
                self.notice = problem;
            }
        }
    }

    /// It is your turn again. The rest of the answer stays unsaid.
    fn listen_again(&mut self) {
        let Some(t) = &mut self.more.talk else { return };
        t.voice.hush();
        (t.step, t.words, t.spoken) = (Step::Listening, String::new(), String::new());
        self.open_ear();
    }

    fn mute_mic(&mut self) {
        let Some(t) = &mut self.more.talk else { return };
        t.mic_off = !t.mic_off;
        if t.step == Step::Listening {
            t.words.clear();
        }
        if t.mic_off && let Some(id) = self.reflex.take() {
            self.net.host.hear(&id, "", true);
        }
        self.open_ear();
    }

    fn mute_voice(&mut self) {
        self.settings.voice_off = !self.settings.voice_off;
        self.settings.save();
        if self.settings.voice_off && let Some(t) = &mut self.more.talk {
            t.voice.hush();
        }
    }

    /// The words of one turn, or why there are none.
    pub fn talk_heard(&mut self, heard: Result<String, String>) {
        self.speech = None;
        let Some(t) = &mut self.more.talk else { return };
        let words = match heard {
            Ok(words) => own_words(&words, &t.spoken),
            Err(why) if why.starts_with("No speech") => String::new(),
            Err(why) => {
                self.stop_talk();
                self.notice = why;
                return;
            }
        };
        let mine = t.step == Step::Listening; // else it only listened in while the AI was busy
        if noise(&words) || !mine {
            if let Some(id) = self.reflex.take() {
                self.net.host.hear(&id, "", true);
            }
            if mine {
                t.words.clear();
            }
            return self.open_ear();
        }
        if t.acts && says_end(&words) {
            return self.stop_talk();
        }
        if only_stop(&words) {
            if let Some(id) = self.reflex.take() {
                self.net.host.hear(&id, "", true);
            }
            if self.working {
                self.stop();
            }
            return self.listen_again();
        }
        if t.acts {
            let id = self.reflex.take().unwrap_or_else(|| new_session(&mut self.tickets));
            self.net.host.hear(&id, &words, true);
            t.words = words;
            t.spoken.clear();
            return self.open_ear(); // the next command can come at once
        }
        self.talk_asks(words, Value::Null);
    }

    /// To the AI. While it still works on the last message it takes this one in as well.
    pub fn talk_asks(&mut self, words: String, extra: Value) {
        let known = self.entries.iter().chain(&self.above).map(|e| e.item.id.clone()).collect();
        if !self.say_with(&words, extra) {
            if self.more.talk.as_ref().is_some_and(|t| t.acts) {
                return self.talk_did(format!("No chat is open for: {words}"), false);
            }
            self.stop_talk();
            self.notice = if self.online { "Open a chat for that first." } else { "Not connected to your PC yet." }.into();
            self.draft = words;
            return;
        }
        if let Some(t) = &mut self.more.talk {
            (t.step, t.known, t.since, t.words) = (Step::Thinking, known, Instant::now(), words);
            (t.answer, t.spoken) = Default::default();
            t.told.clear();
        }
        self.open_ear();
    }

    /// Reflex did something, or could not.
    pub fn talk_did(&mut self, words: String, good: bool) {
        if let Some(t) = &mut self.more.talk {
            t.lines.push((words, good));
            if t.lines.len() > 3 {
                t.lines.remove(0);
            }
        }
    }

    /// What it was doing is stopped, and it waits for the next command.
    pub fn talk_paused(&mut self, words: String) {
        let ended = words != "Stopped that"; // that sentence is over then; "stop, open Discord" goes on
        self.talk_did(words, false);
        self.reflex_ask = None;
        if ended {
            self.reflex = None;
            if self.more.talk.as_ref().is_some_and(|t| t.step == Step::Listening) {
                self.listen_again();
            }
        }
    }

    pub fn run_talk(&mut self, ctx: &egui::Context) {
        let Some(t) = &mut self.more.talk else { return };
        if t.acts {
            t.thread = self.thread.clone().unwrap_or_default(); // it goes on in whatever chat is open
        }
        if self.thread.as_deref().unwrap_or_default() != t.thread || self.vault.boxed().is_some() {
            return self.stop_talk(); // a password box needs the chat
        }
        ctx.request_repaint_after(Duration::from_millis(80));
        if self.speech.is_none() && !t.mic_off {
            return self.open_ear();
        }
        let mut heard = String::new();
        if let Some(s) = &mut self.speech {
            heard = own_words(&s.text(), &t.spoken);
            if noise(&heard) {
                heard.clear();
            }
            if t.step == Step::Listening && !s.finishing {
                if !heard.is_empty() {
                    t.words.clone_from(&heard);
                    if t.acts {
                        let id = self.reflex.get_or_insert_with(|| new_session(&mut self.tickets));
                        self.net.host.hear(id, &heard, false); // the same words twice are ignored
                    }
                    if s.still(patience(&heard)) {
                        s.finish();
                    }
                } else if s.age() > 20. && s.still(3.) {
                    return self.open_ear(); // nothing but noise so far
                }
            }
        }
        if t.step == Step::Listening {
            return;
        }
        if !heard.is_empty() {
            // you talk while it thinks or speaks: it is quiet at once and listens
            t.voice.hush();
            (t.step, t.words) = (Step::Listening, heard);
            return;
        }
        // it is sent, and the PC says so with the first news of the turn
        let over = !self.working && t.since.elapsed() > Duration::from_millis(600);
        let silent = t.acts || self.settings.voice_off;
        let last = self.entries.last().map(|e| e.item.id.clone());
        for e in &self.entries {
            let Kind::Agent(said) = &e.item.kind else { continue };
            if t.known.contains(&e.item.id) {
                continue;
            }
            let said = plain(said);
            let ready = sentences(&said, over && !self.typing.contains_key(&e.item.id) || last.as_ref() != Some(&e.item.id));
            let told = t.told.entry(e.item.id.clone()).or_default();
            for s in ready.iter().skip(*told) {
                if !silent && s.chars().any(char::is_alphanumeric) {
                    t.voice.say(s);
                }
            }
            *told = ready.len().max(*told);
            if silent {
                t.answer = said;
            }
        }
        match t.voice.words() {
            Some(words) => {
                if !t.spoken.ends_with(&words) {
                    t.spoken += " ";
                    t.spoken += &words;
                    let cut = t.spoken.chars().count().saturating_sub(900);
                    t.spoken = t.spoken.chars().skip(cut).collect();
                }
                (t.step, t.words) = (Step::Speaking, words);
            }
            None if !t.voice.speaks() => t.step = Step::Thinking,
            None => {}
        }
        // the voice itself would make a long recording, and every look at that takes longer
        let long = self.speech.as_ref().is_some_and(|s| s.age() > 9. && s.still(0.3) || s.age() > 25.);
        if over && self.typing.is_empty() && !self.more.talk.as_ref().is_some_and(|t| t.voice.speaks()) {
            self.listen_again();
        } else if long {
            self.open_ear();
        }
    }

    /// What it is doing now: commands and tools of this turn, and the end of what it thinks.
    fn talk_doing(&self) -> (Vec<(char, String, bool)>, String) {
        let Some(t) = &self.more.talk else { return Default::default() };
        let mut tools: Vec<_> = self.entries.iter().filter(|e| !t.known.contains(&e.item.id)).filter_map(|e| match &e.item.kind {
            Kind::Tool { icon, title, running, .. } => Some((*icon, title.lines().next().unwrap_or_default().to_owned(), *running)),
            _ => None,
        }).collect();
        tools.drain(..tools.len().saturating_sub(3));
        let thought = self.thought.trim().lines().rev().map(|l| l.replace(['*', '#', '`'], "")).find(|l| !l.trim().is_empty()).unwrap_or_default();
        let skip = thought.chars().count().saturating_sub(160);
        (tools, thought.chars().skip(skip).collect::<String>().trim().to_owned())
    }

    pub fn talk_view(&mut self, ui: &mut Ui) {
        let all = ui.max_rect();
        ui.painter().rect_filled(all, 0, MAIN);
        let (accent, voice_off) = (self.accent(), self.settings.voice_off);
        let (tools, thought) = self.talk_doing();
        let asks = !self.asks.is_empty() || self.reflex_ask.is_some();
        let person = self.voice.clone();
        let Some(t) = &mut self.more.talk else { return };
        let (step, words, acts, mic_off) = (t.step, t.words.clone(), t.acts, t.mic_off);
        let loud = match (&self.speech, step) {
            (Some(s), Step::Listening) => ((s.levels().iter().rev().take(2).copied().fold(0., f32::max) - 0.3) / 0.6).clamp(0., 1.),
            (_, Step::Speaking) => t.voice.loud(),
            _ => 0.,
        };
        let size = (all.height() * 0.46).clamp(150., 360.);
        let center = pos2(all.center().x, all.top() + all.height() * 0.31);
        let shape = match step {
            Step::Listening => crate::orb::Shape::Listen,
            Step::Thinking => crate::orb::Shape::Think,
            Step::Speaking => crate::orb::Shape::Speak,
        };
        t.orb.show(ui, center, size, accent, Some(shape), loud);
        let (answer, lines) = (t.answer.clone(), t.lines.clone());
        let r = ui.interact(Rect::from_center_size(center, vec2(size * 0.7, size * 0.7)), egui::Id::unique("talk orb"), Sense::click());
        let sendable = step == Step::Listening && !words.is_empty() && self.speech.as_ref().is_some_and(|s| !s.finishing);
        if (step != Step::Listening || sendable) && r.hovered() {
            ui.ctx().set_cursor_icon(egui::CursorIcon::PointingHand);
        }
        let state = match step {
            _ if asks => "Needs your answer",
            Step::Listening if mic_off => "Microphone off",
            Step::Listening if acts => "Reflex is listening",
            Step::Listening => "Listening",
            Step::Thinking => "Thinking",
            Step::Speaking => "Speaking",
        };
        ui.painter().text(center + vec2(0., size * 0.5), Align2::CENTER_CENTER, state, bold(18.), TEXT);
        let width = (all.width() - 60.).min(560.);
        let mut y = center.y + size * 0.5 + 20.;
        let foot = all.bottom() - 100.;
        let mut put = |ui: &Ui, words: &str, most: usize, color: Color32| {
            if words.is_empty() || y > foot - 24. {
                return;
            }
            let mut job = egui::text::LayoutJob::simple(words.to_owned(), font(15.), color, width);
            job.wrap.max_rows = most.min(((foot - y) / 20.) as usize).max(1);
            job.halign = egui::Align::Center;
            let g = ui.fonts_mut(|f| f.layout_job(job));
            let high = g.size().y;
            ui.painter().galley(pos2(center.x, y), g, color);
            y += high + 10.;
        };
        let newest = |words: &str, most: usize| -> String {
            let skip = words.chars().count().saturating_sub(most);
            if skip > 0 { format!("…{}", words.chars().skip(skip).collect::<String>()) } else { words.to_owned() }
        };
        put(ui, &if step == Step::Speaking { crate::model::clip(&words, 400) } else { newest(&words, 220) }, 3, if step == Step::Listening { TEXT } else { DIM });
        if step == Step::Thinking {
            put(ui, &thought, 2, tint(DIM, 0.85));
        }
        if step == Step::Listening && words.is_empty() || step == Step::Thinking {
            put(ui, &newest(&answer, 420), 6, TEXT);
        }
        for (icon, title, running) in tools.iter().filter(|_| step != Step::Listening) {
            if y > foot - 24. {
                break;
            }
            let g = line(ui, title, mono(13.), if *running { TEXT } else { DIM }, width - 60.);
            let left = center.x - (g.size().x + 26.) / 2.;
            if *running {
                crate::mark::spinner(ui, pos2(left + 7., y + 9.), 6., accent);
            } else {
                ui.painter().text(pos2(left + 7., y + 9.), Align2::CENTER_CENTER, icon, icon_font(13.), DIM);
            }
            ui.painter().galley(pos2(left + 26., y + 9. - g.size().y / 2.), g, TEXT);
            y += 24.;
        }
        for (what, good) in lines.iter().rev().filter(|_| acts && step == Step::Listening) {
            if y > foot - 24. {
                break;
            }
            let g = line(ui, what, font(13.5), if *good { DIM } else { WARN }, width - 60.);
            let left = center.x - (g.size().x + 22.) / 2.;
            ui.painter().text(pos2(left + 6., y + 9.), Align2::CENTER_CENTER, if *good { icons::CHECK } else { icons::CLOSE }, icon_font(12.), if *good { accent } else { WARN });
            ui.painter().galley(pos2(left + 22., y + 9. - g.size().y / 2.), g, DIM);
            y += 22.;
        }
        let hint = match step {
            _ if mic_off => "Nothing is heard until you switch the microphone on again",
            Step::Speaking => "Just talk to interrupt, or click the orb",
            Step::Thinking => "Keep talking to add or change something, or say stop",
            Step::Listening if sendable => "Take your time. Click the orb to send now",
            Step::Listening if acts => "Say one thing after the other. It goes on until you end it",
            Step::Listening => "Speak, then pause to send",
        };
        ui.painter().text(pos2(all.center().x, all.bottom() - 82.), Align2::CENTER_CENTER, hint, font(12.), tint(DIM, 0.7));
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, state));
        if r.clicked() {
            if step != Step::Listening {
                self.listen_again();
            } else if sendable && let Some(s) = &mut self.speech {
                s.finish();
            }
        }
        let wide = if acts { 150. + 48. } else { 150. + 48. * 2. + if person.is_some() { 96. } else { 0. } };
        let bar = Rect::from_center_size(pos2(all.center().x, all.bottom() - 46.), vec2(wide, 40.));
        let mut area = ui.new_child(UiBuilder::new().id_salt("talk end").max_rect(bar).layout(egui::Layout::left_to_right(egui::Align::Center)));
        area.spacing_mut().item_spacing.x = 8.;
        let (mic, tip) = if mic_off { (icons::MIC_OFF, "Switch the microphone on") } else { (icons::MIC, "Mute the microphone") };
        if icon_button_in(&mut area, mic, tip, 40., if mic_off { TEXT } else { RAISED2 }, if mic_off { Color32::BLACK } else { TEXT }).clicked() {
            self.mute_mic();
        }
        if !acts {
            let (sound, tip) = if voice_off { (icons::SOUND_OFF, "Read the answers out") } else { (icons::SOUND, "Mute its voice; answers are written") };
            if icon_button_in(&mut area, sound, tip, 40., if voice_off { TEXT } else { RAISED2 }, if voice_off { Color32::BLACK } else { TEXT }).clicked() {
                self.mute_voice();
            }
            if let Some(now) = person {
                let male = now == "male";
                if button(&mut area, if male { "Male" } else { "Female" }, RAISED2, TEXT, Some(88.)).on_hover_text("Its voice. Click for the other one").clicked() {
                    let next = if male { "female" } else { "male" };
                    self.voice = Some(next.into());
                    self.send(json!({"op": "settings", "voice": next}));
                }
            }
        }
        if button(&mut area, "End (Esc)", RAISED2, TEXT, Some(150.)).clicked() {
            self.stop_talk();
        }
        let width = (all.width() - 40.).min(600.);
        let place = Rect::from_min_max(pos2(all.center().x - width / 2., bar.top() - 250.), pos2(all.center().x + width / 2., bar.top() - 12.));
        if let Some(ask) = self.asks.first().cloned() {
            let mut area = ui.new_child(UiBuilder::new().id_salt("talk ask").max_rect(place));
            self.ask_card(&mut area, &ask);
        } else if self.reflex_ask.is_some() {
            let place = Rect::from_min_max(pos2(place.left(), place.bottom() - 116.), place.max);
            let mut area = ui.new_child(UiBuilder::new().id_salt("talk reflex").max_rect(place));
            self.reflex_card(&mut area);
        }
    }

    /// The line under what a message changed.
    /// The plan of a deep research waits here, at the end of the chat, until somebody presses Start.
    pub fn study_box(&mut self, ui: &mut Ui) {
        let study = self.more.study.clone();
        let state = study["state"].as_str().unwrap_or_default();
        egui::Frame::new().fill(SIDE).corner_radius(14).stroke(Stroke::new(1., LINE)).inner_margin(egui::Margin::symmetric(18, 15)).show(ui, |ui| {
            ui.set_width(ui.available_width().min(540.));
            ui.spacing_mut().item_spacing.y = 8.;
            ui.horizontal(|ui| {
                ui.label(RichText::new(icons::SEARCH.to_string()).font(icon_font(13.)).color(DIM));
                ui.label(RichText::new(match state { "planning" => "Making a plan…", "running" => "Researching…", _ => "Deep research" }).size(13.).color(DIM));
                if state != "ready" {
                    let (rect, _) = ui.allocate_exact_size(vec2(18., 18.), Sense::hover());
                    crate::mark::spinner(ui, rect.center(), 6., DIM);
                }
            });
            let steps = list(&study["steps"]);
            if !steps.is_empty() {
                ui.label(RichText::new(text(&study["title"])).font(bold(16.)));
                for (n, step) in steps.iter().enumerate() {
                    ui.horizontal_top(|ui| {
                        ui.add_sized([16., 18.], egui::Label::new(RichText::new((n + 1).to_string()).size(13.).color(DIM)));
                        ui.add(egui::Label::new(RichText::new(text(step)).size(14.)).wrap());
                    });
                }
            }
            if state == "running" {
                let count = |key: &str, one: &str, more: &str| { let n = study[key].as_u64().unwrap_or(0); format!("{n} {}", if n == 1 { one } else { more }) };
                ui.label(RichText::new(format!("{}  ·  {}", count("searches", "search", "searches"), count("pages", "page read", "pages read"))).size(13.).color(DIM));
                if let Some(now) = study["now"].as_str().filter(|n| !n.is_empty()) {
                    ui.add(egui::Label::new(RichText::new(now).size(13.).color(DIM)).truncate());
                }
            }
            if state == "ready" {
                ui.add_space(4.);
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 8.;
                    if button(ui, "Start research", TEXT, Color32::BLACK, None).clicked() {
                        self.send(json!({"op": "researchStart", "threadId": self.thread}));
                    }
                    if button(ui, "Edit", RAISED2, TEXT, None).on_hover_text("Write below what should change").clicked() {
                        (self.focus_draft, self.notice) = (true, "Write what should change in the plan.".into());
                    }
                    if button(ui, "Cancel", RAISED2, TEXT, None).clicked() {
                        self.send(json!({"op": "researchCancel", "threadId": self.thread}));
                    }
                });
            }
        });
    }
}

fn today() -> String {
    // civil date from days since 1970
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs() as i64 + crate::win::utc_offset();
    let z = now.div_euclid(86400) + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    format!("{:04}-{month:02}-{:02}", yoe + era * 400 + (month <= 2) as i64, doy - (153 * mp + 2) / 5 + 1)
}

pub fn waits(ui: &mut Ui) {
    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 60.), Sense::hover());
    spinner(ui, rect.center(), 9., DIM);
}

pub fn long_field(ui: &mut Ui, words: &mut String, hint: &str, rows: usize) -> bool {
    ui.add(egui::TextEdit::multiline(words).hint_text(RichText::new(hint).color(DIM)).font(font(14.)).background_color(MAIN).margin(vec2(12., 9.)).desired_rows(rows).desired_width(f32::INFINITY)).changed()
}

pub fn link(ui: &mut Ui, words: &str) -> bool {
    let r = ui.add(egui::Label::new(RichText::new(words).size(13.)).selectable(false).sense(Sense::click()));
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked()
}

/// True when it was clicked away.
fn chip(ui: &mut Ui, words: &str) -> bool {
    let g = line(ui, words, font(13.), TEXT, 260.);
    let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 40., 28.), Sense::click());
    ui.painter().rect_filled(rect, 14, RAISED);
    ui.painter().rect_filled(rect, 14, tint(Color32::WHITE, 0.08 * hover(ui, &r)));
    ui.painter().galley(pos2(rect.left() + 12., rect.center().y - g.size().y / 2.), g, TEXT);
    ui.painter().text(pos2(rect.right() - 14., rect.center().y), Align2::CENTER_CENTER, icons::CLOSE, icon_font(9.), DIM);
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, format!("Remove {words}")));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Remove").clicked()
}
