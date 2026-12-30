//! Several chats and projects at once: rename, move, archive, delete. The PC does the work and tells what was not possible.
use crate::{
    app::{App, Panel},
    icons,
    look::*,
    model::{list, text},
    panels::{CALM, ask, modal, two_buttons},
};
use eframe::egui::{self, Align2, Color32, Key, Rect, RichText, Sense, Stroke, Ui, pos2, vec2};
use serde_json::{Value, json};
use std::collections::HashSet;

pub const BAR: f32 = 92.;
pub const SHIFT: f32 = 26.; // what a tick needs in front of a row

#[derive(Default)]
pub struct Selecting {
    pub on: bool,
    pub chats: HashSet<String>,
    pub projects: HashSet<String>,
    pub order: Vec<String>, // the chats as the list showed them last
}

#[derive(PartialEq, Clone)]
pub enum Many {
    Rename(String),
    Move,
    Archive,
    Delete,
    Failed(Vec<(String, String)>),
}

fn many(n: usize, word: &str) -> String {
    format!("{n} {word}{}", if n == 1 { "" } else { "s" })
}

fn toggle(all: &mut HashSet<String>, id: &str) {
    if !all.remove(id) {
        all.insert(id.to_owned());
    }
}

/// The circle in front of a row.
pub fn tick(ui: &Ui, at: egui::Pos2, on: bool, id: egui::Id, accent: Color32) {
    let t = ui.ctx().animate_bool_with_time_and_easing(id.with("tick"), on, 0.16, ease);
    let p = ui.painter();
    p.circle_stroke(at, 8., Stroke::new(1.4, tint(DIM, 1. - t)));
    if t > 0. {
        p.circle_filled(at, 9. * (0.6 + 0.4 * t), tint(accent, t));
        p.text(at, Align2::CENTER_CENTER, icons::CHECK, icon_font(10.), tint(Color32::BLACK, t));
    }
}

impl Selecting {
    pub fn start(&mut self, chat: Option<&str>) {
        *self = Selecting { on: true, chats: chat.map(str::to_owned).into_iter().collect(), order: std::mem::take(&mut self.order), ..Default::default() };
    }
    pub fn stop(&mut self) {
        *self = Selecting { order: std::mem::take(&mut self.order), ..Default::default() };
    }
    pub fn chat(&mut self, id: &str) {
        toggle(&mut self.chats, id);
    }
    pub fn project(&mut self, id: &str) {
        toggle(&mut self.projects, id);
    }
    fn words(&self) -> String {
        let parts: Vec<String> = [(self.chats.len(), "chat"), (self.projects.len(), "project")].iter().filter(|p| p.0 > 0).map(|p| many(p.0, p.1)).collect();
        parts.join(" and ")
    }
    /// From top to bottom, so that numbers in names go the same way.
    fn sorted(&self) -> Vec<String> {
        let mut out: Vec<String> = self.chats.iter().cloned().collect();
        out.sort_by_key(|c| (self.order.iter().position(|o| o == c).unwrap_or(usize::MAX), c.clone()));
        out
    }
}

impl App {
    fn do_many(&mut self, what: &str, more: &[(&str, Value)]) {
        let mut m = json!({"op": "many", "do": what, "chats": self.selecting.sorted()});
        if what == "rename" || what == "delete" {
            m["projects"] = self.projects.all.iter().filter(|p| self.selecting.projects.contains(&p.id)).map(|p| p.id.clone()).collect();
        }
        for (key, value) in more {
            m[*key] = value.clone();
        }
        self.send(m);
        self.selecting.stop();
    }

    /// What the PC says when it is done.
    pub fn many_done(&mut self, m: &Value) {
        let n = |key: &str| m[key].as_u64().unwrap_or(0) as usize;
        let did = match m["do"].as_str().unwrap_or_default() { "rename" => "Renamed", "delete" => "Deleted", "archive" => "Archived", "move" => "Moved", _ => "Done" };
        let what: Vec<String> = [("chats", "chat"), ("projects", "project")].iter().filter(|k| n(k.0) > 0).map(|k| many(n(k.0), k.1)).collect();
        let failed: Vec<(String, String)> = list(&m["failed"]).iter().map(|f| {
            let id = text(&f["id"]);
            (self.chats.iter().find(|c| c.id == id).map_or("A chat".into(), |c| c.name.clone()), text(&f["why"]))
        }).collect();
        if failed.is_empty() {
            self.notice = format!("{did}: {}", if what.is_empty() { "nothing".into() } else { what.join(" and ") });
        } else {
            self.panel = Some(Panel::Many(Many::Failed(failed)));
        }
    }

    /// Stands under the chat list instead of Settings.
    pub fn select_bar(&mut self, ui: &mut Ui, place: Rect) {
        let words = if self.selecting.chats.is_empty() && self.selecting.projects.is_empty() { "Nothing selected".into() } else { self.selecting.words() };
        ui.painter().text(pos2(place.center().x, place.top() + 14.), Align2::CENTER_CENTER, words, font(12.5), DIM);
        let (chats, any) = (!self.selecting.chats.is_empty(), !self.selecting.chats.is_empty() || !self.selecting.projects.is_empty());
        let all = !self.selecting.order.is_empty() && self.selecting.order.iter().all(|c| self.selecting.chats.contains(c));
        let wide = place.width() / 5.;
        let acts = [(if all { "None" } else { "All" }, icons::CHECK, !self.selecting.order.is_empty()), ("Rename", icons::EDIT, any), ("Move", icons::FOLDER, chats && self.projects.known), ("Archive", icons::ARCHIVE, chats), ("Delete", icons::DELETE, any)];
        for (n, (label, icon, on)) in acts.into_iter().enumerate() {
            let rect = Rect::from_min_size(pos2(place.left() + wide * n as f32, place.top() + 28.), vec2(wide, 48.));
            let r = ui.interact(rect, egui::Id::unique(("many", n)), if on { Sense::click() } else { Sense::hover() });
            let color = tint(if n == 4 { WARN } else { TEXT }, if on { 1. } else { 0.35 });
            if on {
                ui.painter().rect_filled(rect.shrink(1.), ROUND, tint(Color32::WHITE, 0.08 * hover(ui, &r)));
            }
            ui.painter().text(pos2(rect.center().x, rect.top() + 16.), Align2::CENTER_CENTER, icon, icon_font(14.), color);
            ui.painter().text(pos2(rect.center().x, rect.top() + 36.), Align2::CENTER_CENTER, label, font(11.5), color);
            r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, on, format!("{label} selected")));
            if r.clicked() {
                match n {
                    0 if all => self.selecting.start(None),
                    0 => self.selecting.chats = self.selecting.order.iter().cloned().collect(),
                    1 => self.panel = Some(Panel::Many(Many::Rename(String::new()))),
                    2 => self.panel = Some(Panel::Many(Many::Move)),
                    3 => self.panel = Some(Panel::Many(Many::Archive)),
                    _ => self.panel = Some(Panel::Many(Many::Delete)),
                }
            }
        }
    }

    /// The button beside the search box.
    pub fn select_button(&mut self, ui: &mut Ui, place: Rect) {
        let r = ui.interact(place, egui::Id::unique("select chats"), Sense::click()).on_hover_cursor(egui::CursorIcon::PointingHand);
        let on = self.selecting.on;
        let color = if on { TEXT } else { DIM.lerp_to_gamma(TEXT, hover(ui, &r)) };
        ui.painter().text(place.center(), Align2::CENTER_CENTER, if on { "Done" } else { "Select" }, if on { bold(13.) } else { font(13.) }, color);
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Select chats"));
        if r.on_hover_text("Select several chats. Ctrl and a click on a chat does it too.").clicked() {
            if on { self.selecting.stop() } else { self.selecting.start(None) }
        }
    }

    pub fn many_panel(&mut self, ctx: &egui::Context, what: Many) -> bool {
        let words = self.selecting.words();
        match what {
            Many::Rename(mut name) => {
                let several = self.selecting.chats.len().max(self.selecting.projects.len()) > 1;
                let (closed, done) = modal(ctx, "rename many", 360., |ui| {
                    ui.label(RichText::new(format!("Rename {words}")).font(bold(17.)));
                    let r = ui.add(egui::TextEdit::singleline(&mut name).hint_text("New name").font(font(15.)).background_color(MAIN).margin(vec2(12., 10.)).desired_width(ui.available_width()));
                    let enter = r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter));
                    if ui.memory(|m| m.focused().is_none()) {
                        r.request_focus();
                    }
                    ui.label(RichText::new(if several { "The first gets this name, the others get (1), (2) and so on." } else { "If the name is taken, it gets a number." }).size(13.).color(DIM));
                    ui.add_space(4.);
                    two_buttons(ui, "Rename", self.accent()).or(enter.then_some(true))
                });
                if done == Some(true) && !name.trim().is_empty() {
                    self.do_many("rename", &[("name", json!(name.trim()))]);
                }
                self.panel = Some(Panel::Many(Many::Rename(name)));
                closed || done.is_some()
            }
            Many::Move => {
                let mut to = None;
                let (closed, _) = modal(ctx, "move many", 340., |ui| {
                    ui.label(RichText::new(format!("Move {}", many(self.selecting.chats.len(), "chat"))).font(bold(17.)));
                    ui.label(RichText::new("From their next message on, the chats work in the folder of the project.").size(13.).color(DIM));
                    egui::ScrollArea::vertical().max_height(320.).show(ui, |ui| {
                        ui.spacing_mut().item_spacing.y = 0.;
                        for p in &self.projects.all {
                            if ui.push_id(&p.id, |ui| row(ui, Some(icons::FOLDER), &p.name, "", false, 36.).clicked()).inner {
                                to = Some(json!(p.id));
                            }
                        }
                        if row(ui, Some(icons::CLOSE), "Out of their projects", "", false, 36.).clicked() {
                            to = Some(Value::Null);
                        }
                    });
                });
                if let Some(id) = &to {
                    self.do_many("move", &[("id", id.clone())]);
                }
                closed || to.is_some()
            }
            Many::Archive => {
                let (closed, done) = ask(ctx, &format!("Archive {}?", many(self.selecting.chats.len(), "chat")), "They leave the list on every device but are not deleted.", "Archive", CALM);
                if done == Some(true) {
                    self.do_many("archive", &[]);
                }
                closed || done.is_some()
            }
            Many::Delete => {
                let inside: HashSet<&String> = self.projects.all.iter().filter(|p| self.selecting.projects.contains(&p.id)).flat_map(|p| &p.chats).filter(|c| !self.selecting.chats.contains(*c)).collect();
                let (inside, picked) = (inside.len(), self.selecting.chats.len());
                let mut about = String::new();
                if picked > 0 || inside > 0 {
                    about += "Deleted chats are gone on every device, with the older versions of their messages. This cannot be undone. ";
                }
                if !self.selecting.projects.is_empty() {
                    about += "The folders of the projects and their files stay on the PC.";
                }
                let mut go = None;
                let (closed, _) = modal(ctx, "delete many", 360., |ui| {
                    ui.label(RichText::new(format!("Delete {words}?")).font(bold(17.)));
                    ui.label(RichText::new(about.trim()).size(14.).color(DIM));
                    ui.add_space(6.);
                    let wide = Some(ui.available_width());
                    if button(ui, if inside > 0 { "Delete, but keep the other chats" } else { "Delete" }, WARN, Color32::BLACK, wide).clicked() {
                        go = Some(Some(false));
                    }
                    if inside > 0 && button(ui, &format!("Delete, with all {} chats", inside + picked), WARN, Color32::BLACK, wide).clicked() {
                        go = Some(Some(true));
                    }
                    if button(ui, "Cancel", RAISED2, TEXT, wide).clicked() {
                        go = Some(None);
                    }
                });
                if let Some(Some(all)) = go {
                    self.do_many("delete", &[("inside", json!(all))]);
                }
                closed || go.is_some()
            }
            Many::Failed(all) => {
                let (closed, done) = modal(ctx, "many failed", 380., |ui| {
                    ui.label(RichText::new(format!("{} could not be done", many(all.len(), "chat"))).font(bold(17.)));
                    egui::ScrollArea::vertical().max_height(300.).show(ui, |ui| {
                        for (name, why) in &all {
                            ui.label(RichText::new(name).size(14.));
                            ui.label(RichText::new(why).size(12.5).color(DIM));
                            ui.add_space(4.);
                        }
                    });
                    button(ui, "OK", RAISED2, TEXT, Some(ui.available_width())).clicked()
                });
                closed || done
            }
        }
    }

    /// The tick of a project; its name still opens it.
    pub fn project_tick(&mut self, ui: &mut Ui, place: Rect, id: &str, name: &str) -> Rect {
        let hit = Rect::from_min_size(place.min, vec2(SHIFT + 8., place.height()));
        let r = ui.interact(hit, egui::Id::unique(("pick project", id)), Sense::click()).on_hover_cursor(egui::CursorIcon::PointingHand);
        let on = self.selecting.projects.contains(id);
        r.widget_info(|| egui::WidgetInfo::selected(egui::Role::CheckBox, true, on, name));
        tick(ui, pos2(place.left() + 18., place.center().y), on, r.id, self.accent());
        if r.clicked() {
            self.selecting.project(id);
        }
        Rect::from_min_max(pos2(hit.right(), place.top()), place.max)
    }
}
