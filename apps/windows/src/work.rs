//! What a reply is made of: the plan that ticks itself off, the helpers, and the files it changed. And projects: chats around one folder.
use crate::{
    app::{App, Folders, Panel},
    desk,
    icons,
    look::*,
    memory::field,
    model::{Chat, last_part, list, strings, text},
    more::{Sheet, choose, files, head, label, link, long_field, note, waits},
    panels::modal,
};
use eframe::egui::{self, Align2, Color32, Pos2, Rect, RichText, Sense, Stroke, Ui, UiBuilder, pos2, vec2};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
};

const PLUS: Color32 = Color32::from_rgb(0x3F, 0xC1, 0x6B);
const FEW: usize = 6; // files that are shown before "more"

#[derive(Default)]
pub struct Work {
    turns: HashMap<String, Value>, // of the open chat: {"plan": [...], "helpers": [...]}
    open: HashSet<String>,         // parts that were unfolded
    pub height: f32,               // of the card of the reply that is being written
}

impl Work {
    pub fn chat_changed(&mut self) {
        self.turns.clear();
        self.open.clear();
        self.height = 0.;
    }
    pub fn receive(&mut self, m: &Value) {
        if m["part"] != true {
            self.turns.clear();
        }
        self.turns.extend(m["turns"].as_object().into_iter().flatten().map(|(t, w)| (t.clone(), w.clone())));
    }
    pub fn has(&self, turn: &str) -> bool {
        self.turns.get(turn).is_some_and(|w| !list(&w["plan"]).is_empty() || !list(&w["helpers"]).is_empty())
    }
    /// All sub-agents of the open chat, the newest first.
    pub fn agents(&self) -> Vec<Value> {
        let mut all: Vec<Value> = self.turns.values().flat_map(|w| list(&w["helpers"])).cloned().collect();
        all.sort_by(|a, b| b["since"].as_f64().unwrap_or(0.).total_cmp(&a["since"].as_f64().unwrap_or(0.)));
        all
    }
    pub fn turns(&self) -> impl Iterator<Item = &String> {
        self.turns.keys().filter(|t| self.has(t))
    }
}

/// A project as the PC tells it, and what its page shows once it is open.
#[derive(Default)]
pub struct Projects {
    pub all: Vec<Project>,
    pub known: bool, // the PC knows projects
    pub usual: String,
    pub unfolded: HashSet<String>,
    pub chats: HashMap<String, Vec<Chat>>, // also those that are not in the list any more
    files: HashMap<String, Vec<Value>>,
    draft: Draft,
    pub uploads: HashMap<u64, String>, // files on their way into a project
}

#[derive(Clone)]
pub struct Project {
    pub id: String,
    pub name: String,
    pub folder: String,
    pub about: String,
    pub chats: Vec<String>,
    pub there: bool,
}

#[derive(Default)]
struct Draft {
    name: String,
    about: String,
    own: bool,      // a folder that exists already
    place: String,  // that folder, or where the new one goes
    thread: Option<String>,
    looking: bool,  // the list of folders is open
}

impl Projects {
    pub fn of(&self, chat: &str) -> Option<&Project> {
        self.all.iter().find(|p| p.chats.iter().any(|c| c == chat))
    }
    fn get(&self, id: &str) -> Option<&Project> {
        self.all.iter().find(|p| p.id == id)
    }
}

/// The ring in front of a step: empty, turning, or filled with a tick.
fn mark(ui: &Ui, at: Pos2, state: &str, accent: Color32, id: egui::Id) {
    let done = ui.ctx().animate_bool_with_time_and_easing(id, state == "done", 0.25, ease);
    let p = ui.painter();
    if state == "now" {
        spinner(ui, at, 7.5, TEXT);
        return;
    }
    if done < 1. {
        p.circle_stroke(at, 7., Stroke::new(1.4, tint(DIM, 0.75 * (1. - done))));
    }
    if done > 0. {
        p.circle_filled(at, 8. * (0.6 + 0.4 * done), tint(accent, done));
        let c = tint(Color32::BLACK, done);
        p.line(vec![at + vec2(-3.4, 0.2), at + vec2(-1., 2.7), at + vec2(3.6, -2.5)], Stroke::new(1.7, c));
    }
}

/// A title that folds what is under it.
fn fold(ui: &mut Ui, words: &str, open: bool) -> bool {
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 24.), Sense::click());
    let color = DIM.lerp_to_gamma(TEXT, hover(ui, &r));
    let g = line(ui, words, font(13.), color, rect.width() - 30.);
    let x = rect.left() + g.size().x + 13.;
    ui.painter().galley(pos2(rect.left(), rect.center().y - g.size().y / 2.), g, color);
    ui.painter().text(pos2(x, rect.center().y + 1.), Align2::CENTER_CENTER, if open { icons::CHEVRON_DOWN } else { icons::CHEVRON_RIGHT }, icon_font(9.), color);
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked()
}

/// "+12 −3" with its right end at `right`. Returns where it begins.
fn counts(ui: &Ui, right: Pos2, plus: Option<u64>, minus: Option<u64>) -> f32 {
    let mut x = right.x;
    for (n, sign, color) in [(minus, '\u{2212}', WARN), (plus, '+', PLUS)] {
        let Some(n) = n.filter(|n| *n > 0 || sign == '+') else { continue };
        let g = line(ui, &format!("{sign}{}", crate::panels::number(n)), mono(12.), color, 90.);
        x -= g.size().x;
        ui.painter().galley(pos2(x, right.y - g.size().y / 2.), g, color);
        x -= 8.;
    }
    x
}

impl App {
    /// Plan, helpers and files of one reply. `live`: it is still being written.
    pub fn work_card(&mut self, ui: &mut Ui, turn: &str, live: bool) {
        let work = self.work.turns.get(turn).cloned().unwrap_or_default();
        let accent = if self.settings.theme == 0 { THEMES[2].1 } else { self.accent() };
        let (plan, helpers) = (list(&work["plan"]).to_vec(), list(&work["helpers"]).to_vec());
        let changed = self.more.points.get(turn).filter(|p| p.0 > 0).cloned();
        let toggle = |app: &mut App, key: String| if !app.work.open.remove(&key) { app.work.open.insert(key); };
        ui.spacing_mut().item_spacing.y = 10.;
        if !plan.is_empty() {
            let done = plan.iter().filter(|s| s["state"] == "done").count();
            let key = format!("plan {turn}");
            let open = live || self.work.open.contains(&key);
            ui.scope(|ui| {
                ui.spacing_mut().item_spacing.y = 0.;
                if !live && fold(ui, &if done == plan.len() { format!("All {done} steps done") } else { format!("{done} of {} steps done", plan.len()) }, open) {
                    toggle(self, key);
                }
                if open {
                    for (n, step) in plan.iter().enumerate() {
                        let state = step["state"].as_str().unwrap_or("open");
                        // a reply that ended early leaves nothing turning
                        let state = if !live && state == "now" { "open" } else { state };
                        let words = text(&step["text"]);
                        let color = if state == "open" { DIM } else { TEXT };
                        let g = ui.painter().layout(words.clone(), font(14.), color, ui.available_width() - 34.);
                        let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), g.size().y + 12.), Sense::hover());
                        mark(ui, pos2(rect.left() + 10., rect.top() + 15.), state, accent, egui::Id::unique(("step", turn, n)));
                        ui.painter().galley(pos2(rect.left() + 30., rect.top() + 6.), g, color);
                        r.widget_info(|| egui::WidgetInfo::selected(egui::Role::CheckBox, true, state == "done", &words));
                    }
                }
            });
        }
        if !helpers.is_empty() {
            egui::Frame::new().fill(SIDE).corner_radius(10).stroke(Stroke::new(1., LINE)).inner_margin(egui::Margin::symmetric(12, 8)).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.spacing_mut().item_spacing.y = 2.;
                for h in &helpers {
                    let id = text(&h["id"]);
                    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 34.), Sense::click());
                    let mid = rect.center().y;
                    desk::agent_mark(ui, pos2(rect.left() + 9., mid), h["state"].as_str().unwrap_or(""), 1.);
                    let (name, role) = desk::called(h);
                    let g = line(ui, &name, bold(13.5), TEXT, 180.);
                    let x = rect.left() + 28.;
                    let next = x + g.size().x + 10.;
                    ui.painter().galley(pos2(x, mid - g.size().y / 2.), g, TEXT);
                    let words = [role.to_owned(), desk::doing(h), desk::steps(h)].into_iter().filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" · ");
                    let mut right = rect.right();
                    if desk::runs(h) {
                        if desk::agent_stop(ui, pos2(right - 13., mid), &name, r.id.with("stop")) {
                            self.send(json!({"op": "helperStop", "threadId": self.thread, "id": id}));
                        }
                        right -= 34.;
                    }
                    let color = DIM.lerp_to_gamma(TEXT, 0.6 * hover(ui, &r));
                    let g = line(ui, &words, font(13.), color, right - next);
                    ui.painter().galley(pos2(next, mid - g.size().y / 2.), g, color);
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, format!("{role} {name}")));
                    if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("See what it does").clicked() {
                        self.show_agent(&id);
                    }
                }
            });
        }
        if let Some((count, show, all)) = changed {
            self.files_card(ui, turn, count, &show, &all);
        }
    }

    /// Opens the side of the chat with one sub-agent.
    fn show_agent(&mut self, id: &str) {
        let Some(thread) = &self.thread else { return };
        self.browser_away.remove(thread);
        self.settings.browser = true;
        self.browser.desk.chat(thread);
        self.browser.desk.agent(id);
    }

    fn files_card(&mut self, ui: &mut Ui, turn: &str, count: u64, show: &[String], all: &[Value]) {
        egui::Frame::new().fill(SIDE).corner_radius(10).stroke(Stroke::new(1., LINE)).inner_margin(egui::Margin::symmetric(12, 8)).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing.y = 0.;
            ui.horizontal(|ui| {
                ui.set_height(26.);
                ui.label(RichText::new(format!("{} changed", files(count))).font(bold(13.5)));
                let sum = |k: &str| all.iter().filter_map(|f| f[k].as_u64()).sum::<u64>();
                if !all.is_empty() {
                    ui.label(RichText::new(format!("+{}", crate::panels::number(sum("plus")))).font(mono(12.)).color(PLUS));
                    ui.label(RichText::new(format!("\u{2212}{}", crate::panels::number(sum("minus")))).font(mono(12.)).color(WARN));
                }
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    ui.spacing_mut().item_spacing.x = 14.;
                    if link(ui, "Undo") {
                        self.look_undo(turn);
                    }
                    if link(ui, "Changes") {
                        self.see_changes(turn);
                    }
                    if show.len() == 1 && link(ui, "Preview") {
                        self.preview_file(&show[0]);
                    } else if show.len() > 1 {
                        let r = ui.add(egui::Label::new(RichText::new("Preview").size(13.)).selectable(false).sense(Sense::click())).on_hover_cursor(egui::CursorIcon::PointingHand);
                        egui::Popup::menu(&r).width(240.).show(|ui| {
                            for f in show {
                                if row(ui, Some(icons::DOCUMENT), f, "", false, 34.).clicked() {
                                    self.preview_file(f);
                                    ui.close();
                                }
                            }
                        });
                    }
                });
            });
            let key = format!("files {turn}");
            let open = self.work.open.contains(&key);
            for f in all.iter().take(if open { usize::MAX } else { FEW }) {
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 26.), Sense::hover());
                let how = f["how"].as_str().unwrap_or("edited");
                let mid = rect.center().y;
                let left = counts(ui, pos2(rect.right(), mid), f["plus"].as_u64(), f["minus"].as_u64().filter(|_| how != "new"));
                let name = text(&f["name"]);
                let (folder, file) = name.rsplit_once('/').map_or(("", name.as_str()), |(a, b)| (a, b));
                ui.painter().text(pos2(rect.left() + 8., mid), Align2::CENTER_CENTER, icons::DOCUMENT, icon_font(12.), DIM);
                let g = line(ui, file, font(13.), if how == "deleted" { DIM } else { TEXT }, left - rect.left() - 80.);
                let mut x = rect.left() + 24.;
                let wide = g.size().x;
                ui.painter().galley(pos2(x, mid - g.size().y / 2.), g, TEXT);
                if how == "deleted" {
                    ui.painter().hline(x..=x + wide, mid + 1., Stroke::new(1., DIM));
                }
                x += wide + 8.;
                let quiet = match how { "new" => "new", "deleted" => "deleted", _ => "" };
                let quiet = [quiet, folder].into_iter().filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" · ");
                if left - x > 40. {
                    let g = line(ui, &quiet, font(12.), DIM, left - x - 6.);
                    ui.painter().galley(pos2(x, mid - g.size().y / 2.), g, DIM);
                }
            }
            if all.len() > FEW && fold(ui, &if open { "Show less".into() } else { format!("{} more", all.len() - FEW) }, open) && !self.work.open.remove(&key) {
                self.work.open.insert(key);
            }
        });
    }

    // Projects

    pub fn projects_news(&mut self, m: &Value) {
        let id = text(&m["id"]);
        match m["type"].as_str().unwrap_or_default() {
            "projects" => {
                self.projects.known = true;
                self.projects.usual = text(&m["usual"]);
                self.projects.all = list(&m["projects"]).iter().map(|p| Project { id: text(&p["id"]), name: text(&p["name"]), folder: text(&p["folder"]), about: text(&p["about"]), chats: strings(&p["chats"]), there: p["there"] != false }).collect();
            }
            "project" => {
                self.projects.files.insert(id.clone(), list(&m["files"]).to_vec());
                self.projects.chats.insert(id, crate::model::chats(&m["threads"]));
            }
            "projectMade" => {
                self.projects.unfolded.insert(id.clone());
                if self.projects.draft.thread.take().is_none() {
                    self.new_in_project(&id);
                }
                self.panel = None;
            }
            _ => {}
        }
    }

    pub fn new_in_project(&mut self, id: &str) {
        self.projects.unfolded.insert(id.to_owned());
        self.new_chat_in(None, None, Some(id));
    }

    pub fn make_project(&mut self, thread: Option<String>) {
        self.projects.draft = Draft { thread, place: self.projects.usual.clone(), ..Default::default() };
        self.show_more(Sheet::NewProject);
    }

    fn open_project(&mut self, id: &str) {
        self.send(json!({"op": "projectOpen", "id": id}));
        if let Some(p) = self.projects.get(id) {
            self.projects.draft = Draft { name: p.name.clone(), about: p.about.clone(), ..Default::default() };
        }
        self.show_more(Sheet::Project(id.to_owned()));
    }

    /// The rows of the chat list that belong to projects. Returns how high they are.
    pub fn project_rows(&mut self, ui: &mut Ui, whole: Rect) -> f32 {
        if !self.projects.known || !self.search.trim().is_empty() {
            return 0.;
        }
        let mut y = 0.;
        let head = Rect::from_min_size(whole.min, vec2(whole.width(), 34.));
        ui.painter().text(pos2(head.left() + 20., head.top() + 21.), Align2::LEFT_CENTER, "Projects", bold(12.), DIM);
        let add = ui.interact(Rect::from_center_size(pos2(head.right() - 26., head.top() + 20.), vec2(26., 26.)), egui::Id::unique("new project"), Sense::click());
        ui.painter().rect_filled(add.rect, 6, tint(Color32::WHITE, 0.1 * hover(ui, &add)));
        ui.painter().text(add.rect.center(), Align2::CENTER_CENTER, icons::ADD, icon_font(12.), DIM.lerp_to_gamma(TEXT, hover(ui, &add)));
        add.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "New project"));
        if add.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("New project").clicked() {
            self.make_project(None);
        }
        y += 34.;
        if self.projects.all.is_empty() {
            let mut area = ui.new_child(UiBuilder::new().id_salt("first project").max_rect(Rect::from_min_size(pos2(whole.left() + 10., whole.top() + y), vec2(whole.width() - 20., 36.))));
            if row(&mut area, Some(icons::FOLDER), "New project", "", false, 36.).clicked() {
                self.make_project(None);
            }
            y += 38.;
        }
        for p in self.projects.all.clone() {
            let open = self.projects.unfolded.contains(&p.id);
            let mut place = Rect::from_min_size(pos2(whole.left() + 10., whole.top() + y), vec2(whole.width() - 20., 38.));
            y += 38.;
            if self.selecting.on {
                place = self.project_tick(ui, place, &p.id, &p.name);
            }
            let mut area = ui.new_child(UiBuilder::new().id_salt(("project", &p.id)).max_rect(place));
            let r = row(&mut area, Some(if open { icons::FOLDER_OPEN } else { icons::FOLDER }), &p.name, "", false, 38.);
            let menu = r.id.with("menu");
            let end = !self.selecting.on && row_end(&area, &r, icons::ADD, "New chat in this project", false);
            if end {
                self.new_in_project(&p.id);
            } else if r.clicked() {
                if !self.projects.unfolded.remove(&p.id) {
                    self.projects.unfolded.insert(p.id.clone());
                    self.send(json!({"op": "projectOpen", "id": p.id}));
                }
            }
            if r.secondary_clicked() {
                egui::Popup::open_id(ui.ctx(), menu);
            }
            egui::Popup::new(menu, ui.ctx().clone(), place, ui.layer_id()).open_memory(None).kind(egui::PopupKind::Menu).width(216.).gap(2.).show(|ui| {
                ui.set_width(216.);
                ui.spacing_mut().item_spacing.y = 0.;
                if row(ui, Some(icons::NEW), "New chat", "", false, 34.).clicked() {
                    self.new_in_project(&p.id);
                    ui.close();
                }
                if row(ui, Some(icons::SETTINGS), "Files and settings", "", false, 34.).clicked() {
                    self.open_project(&p.id);
                    ui.close();
                }
                if red_row(ui, "Remove project").clicked() {
                    self.remove_project(&p);
                    ui.close();
                }
            });
            if !egui::Popup::is_id_open(ui.ctx(), menu) {
                r.on_hover_text_at_pointer(format!("{}\n{}\nRight-click for files and settings", p.name, p.folder));
            }
            if !open {
                let any = |all: &HashSet<String>| p.chats.iter().any(|c| all.contains(c));
                let at = pos2(place.right() - 16., place.center().y);
                if place.contains(ui.input(|i| i.pointer.hover_pos()).unwrap_or_default()) {
                } else if any(&self.waiting) {
                    ui.painter().circle_filled(at, 4.5, WARN);
                } else if any(&self.busy) {
                    spinner(ui, at, 6., DIM);
                } else if any(&self.unread) {
                    ui.painter().circle_filled(at, 4.5, Color32::WHITE);
                }
                continue;
            }
            let extra = self.projects.chats.get(&p.id).cloned().unwrap_or_default();
            let pinned = self.pins.as_ref().map_or(vec![], |p| p.chats.clone()); // those stand further up
            let mut chats: Vec<Chat> = p.chats.iter().filter(|id| !pinned.contains(id)).filter_map(|id| self.chats.iter().chain(&extra).find(|c| c.id == *id)).cloned().collect();
            chats.sort_by_key(|c| -c.updated);
            for c in &chats {
                self.selecting.order.push(c.id.clone());
                let place = Rect::from_min_size(pos2(whole.left() + 18., whole.top() + y), vec2(whole.width() - 18., 36.));
                if ui.is_rect_visible(place) {
                    self.chat_row(ui, place, c);
                }
                y += 36.;
            }
            if chats.is_empty() {
                ui.painter().text(pos2(whole.left() + 50., whole.top() + y + 14.), Align2::LEFT_CENTER, "No chats yet", font(13.), DIM);
                y += 30.;
            }
        }
        y + 4.
    }

    fn remove_project(&mut self, p: &Project) {
        self.panel = Some(Panel::More(Sheet::Remove(json!({"op": "projectRemove", "id": p.id}), format!("\u{201c}{}\u{201d} is taken off the list. Its chats stay, and so does the folder with all files: {}", p.name, p.folder))));
    }

    /// In the menu of a chat.
    pub fn project_menu(&mut self, ui: &mut Ui, chat: &Chat) {
        if self.projects.known && chat.home.is_none() && row(ui, Some(icons::FOLDER), "Project\u{2026}", "", false, 34.).clicked() {
            self.panel = Some(Panel::More(Sheet::Move(chat.id.clone())));
            ui.close();
        }
    }

    /// The contents of the sheets about projects. Returns where to go next: another sheet, or away.
    pub fn project_sheet(&mut self, ui: &mut Ui, sheet: &Sheet) -> Option<Option<Sheet>> {
        let accent = if self.settings.theme == 0 { THEMES[2].1 } else { self.accent() };
        match sheet {
            Sheet::Move(thread) => {
                let now = self.projects.of(thread).map(|p| p.id.clone());
                note(ui, "From its next message on, the chat works in the folder of the project.");
                for p in self.projects.all.clone() {
                    let here = now.as_ref() == Some(&p.id);
                    if row(ui, Some(icons::FOLDER), &p.name, if here { "It is here" } else { "" }, here, 38.).clicked() {
                        self.send(json!({"op": "projectChat", "threadId": thread, "id": p.id}));
                        return Some(None);
                    }
                }
                if row(ui, Some(icons::ADD), "New project", "", false, 38.).clicked() {
                    self.make_project(Some(thread.clone()));
                    return Some(Some(Sheet::NewProject));
                }
                if now.is_some() && row(ui, Some(icons::CLOSE), "Take out of the project", "", false, 38.).clicked() {
                    self.send(json!({"op": "projectChat", "threadId": thread, "id": null}));
                    return Some(None);
                }
            }
            Sheet::NewProject => {
                label(ui, "Name");
                ui.add(field(&mut self.projects.draft.name, "Tea shop").desired_width(f32::INFINITY));
                label(ui, "Folder");
                let own = self.projects.draft.own;
                if let Some(to) = choose(ui, if own { "own" } else { "new" }, &[("new", "Make a new folder"), ("own", "Use a folder I have")], accent) {
                    let own = to == "own";
                    (self.projects.draft.own, self.projects.draft.looking) = (own, own);
                    self.projects.draft.place = if own { String::new() } else { self.projects.usual.clone() };
                    if own {
                        self.look_in("");
                    }
                }
                let d = &self.projects.draft;
                let place = if d.place.is_empty() { "Pick a folder".to_owned() } else { d.place.clone() };
                ui.horizontal(|ui| {
                    let g = line(ui, &if own { place } else { format!("In {place}") }, font(12.5), DIM, ui.available_width() - 80.);
                    ui.add(egui::Label::new(g));
                    if link(ui, if self.projects.draft.looking { "Done" } else { "Choose" }) {
                        self.projects.draft.looking ^= true;
                        if self.projects.draft.looking {
                            let from = self.projects.draft.place.clone();
                            self.look_in(&from);
                        }
                    }
                });
                if self.projects.draft.looking {
                    self.folder_list(ui);
                }
                label(ui, "What the AI should know (optional)");
                long_field(ui, &mut self.projects.draft.about, "What it is about, and how you want things done", 3);
                ui.add_space(6.);
                let d = &self.projects.draft;
                let ready = if d.own { !d.place.is_empty() } else { !d.name.trim().is_empty() };
                let clicked = ui.add_enabled_ui(ready, |ui| button(ui, "Create project", self.accent(), Color32::BLACK, Some(ui.available_width())).clicked()).inner;
                if clicked {
                    self.notice.clear();
                    let mut m = json!({"op": "projectNew", "name": d.name.trim(), "about": d.about, "threadId": d.thread});
                    m[if d.own { "folder" } else { "inside" }] = json!(d.place);
                    if !d.own && d.place == self.projects.usual {
                        m["inside"] = Value::Null;
                    }
                    self.send(m);
                }
            }
            Sheet::Project(id) => {
                let Some(p) = self.projects.get(id).cloned() else { return Some(None) };
                if !p.there {
                    ui.label(RichText::new("The folder of this project is not there any more.").size(13.).color(WARN));
                }
                label(ui, "Name");
                ui.add(field(&mut self.projects.draft.name, "Name").desired_width(f32::INFINITY));
                label(ui, "What the AI should know");
                long_field(ui, &mut self.projects.draft.about, "What it is about, and how you want things done", 4);
                let d = &self.projects.draft;
                if (d.name.trim() != p.name || d.about.trim() != p.about) && !d.name.trim().is_empty() && button(ui, "Save", self.accent(), Color32::BLACK, None).clicked() {
                    self.send(json!({"op": "projectEdit", "id": id, "name": self.projects.draft.name.trim(), "about": self.projects.draft.about.trim()}));
                }
                label(ui, "Files");
                ui.add(egui::Label::new(RichText::new(&p.folder).size(12.5).color(DIM)).truncate()).on_hover_text(&p.folder);
                if row(ui, Some(icons::ADD), "Add files", "", false, 38.).clicked() {
                    self.pick_for_project(id);
                }
                match self.projects.files.get(id) {
                    None => waits(ui),
                    Some(all) if all.is_empty() => note(ui, "Nothing in it yet. What the chats of this project make goes in here."),
                    Some(all) => {
                        for f in all.iter().take(100) {
                            let name = text(&f["name"]);
                            let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 26.), Sense::hover());
                            let size = line(ui, &bytes(f["size"].as_u64().unwrap_or(0)), font(12.), DIM, 90.);
                            let g = line(ui, last_part(&name.replace('/', "\\")), font(13.), TEXT, rect.width() - size.size().x - 50.);
                            ui.painter().text(pos2(rect.left() + 18., rect.center().y), Align2::CENTER_CENTER, icons::DOCUMENT, icon_font(12.), DIM);
                            ui.painter().galley(pos2(rect.left() + 34., rect.center().y - g.size().y / 2.), g, TEXT);
                            ui.painter().galley(pos2(rect.right() - size.size().x - 8., rect.center().y - size.size().y / 2.), size, DIM);
                            r.on_hover_text(name);
                        }
                    }
                }
                ui.add_space(8.);
                if red_row(ui, "Remove project").clicked() {
                    self.remove_project(&p);
                    return Some(match self.panel.take() { Some(Panel::More(s)) => Some(s), _ => None });
                }
            }
            _ => {}
        }
        None
    }

    fn look_in(&mut self, path: &str) {
        self.folders = None;
        self.send(json!({"op": "dirs", "path": path}));
    }

    /// Folders of the PC, to walk through. Where one is, that is the choice.
    fn folder_list(&mut self, ui: &mut Ui) {
        let mut go = None;
        egui::Frame::new().fill(RAISED).corner_radius(ROUND).inner_margin(6).show(ui, |ui| {
            ui.set_width(ui.available_width());
            egui::ScrollArea::vertical().id_salt("project folders").max_height(190.).min_scrolled_height(190.).auto_shrink([false, false]).show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 0.;
                let Some(Folders { path, parent, folders, shortcuts, .. }) = &self.folders else { return waits(ui) };
                if self.projects.draft.place != *path {
                    self.projects.draft.place = path.clone();
                }
                if let Some(up) = parent && row(ui, Some(icons::LEFT), "Back", "", false, 34.).clicked() {
                    go = Some(up.clone());
                }
                for f in shortcuts {
                    if row(ui, Some(icons::STAR), last_part(f), f, false, 34.).clicked() {
                        go = Some(f.clone());
                    }
                }
                for f in folders {
                    if row(ui, Some(if path.is_empty() { icons::DRIVE } else { icons::FOLDER }), if path.is_empty() { f } else { last_part(f) }, "", false, 34.).clicked() {
                        go = Some(f.clone());
                    }
                }
            });
        });
        if let Some(path) = go {
            self.look_in(&path);
        }
    }

    pub fn add_to_project(&mut self, id: &str, paths: Vec<PathBuf>) {
        for path in paths {
            let name = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            if std::fs::metadata(&path).is_ok_and(|m| m.len() > crate::app::most(&name)) {
                self.notice = format!("{name} is too big.");
                continue;
            }
            match std::fs::read(&path) {
                Ok(data) => {
                    self.tickets += 1;
                    self.projects.uploads.insert(self.tickets, id.to_owned());
                    self.net.upload(self.tickets, data.into(), Some(name));
                }
                Err(_) => self.notice = format!("Could not read {name}"),
            }
        }
    }

    pub fn project_panel(&mut self, ctx: &egui::Context, sheet: Sheet) -> bool {
        let title = match &sheet {
            Sheet::NewProject => "New project".to_owned(),
            Sheet::Project(id) => self.projects.get(id).map_or_else(String::new, |p| p.name.clone()),
            _ => "Move to a project".into(),
        };
        let height = (ctx.content_rect().height() - 210.).clamp(160., 560.);
        let (shut, (closed, go)) = modal(ctx, "project", 480., |ui| {
            let (_, closed) = head(ui, &title, false);
            if !self.notice.is_empty() {
                ui.add(egui::Label::new(RichText::new(&self.notice).size(13.).color(WARN)).wrap());
            }
            let go = egui::ScrollArea::vertical().id_salt(format!("{sheet:?}")).max_height(height).min_scrolled_height(height).auto_shrink([false, true]).show(ui, |ui| {
                ui.set_max_width(ui.available_width() - 14.);
                ui.spacing_mut().item_spacing.y = 6.;
                self.project_sheet(ui, &sheet)
            });
            (closed, go.inner)
        });
        match go {
            Some(Some(to)) => {
                self.panel = Some(Panel::More(to));
                false
            }
            Some(None) => true,
            None => shut || closed,
        }
    }
}

fn bytes(n: u64) -> String {
    match n {
        0..1000 => format!("{n} B"),
        1000..1_000_000 => format!("{} KB", n / 1000),
        _ => format!("{:.1} MB", n as f64 / 1e6),
    }
}
