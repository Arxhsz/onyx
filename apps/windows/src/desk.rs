//! Beside a chat: the tabs of its web pages, the code while Onyx writes it, and files to look at. The messages are in DELIGHT.md, 30.
use crate::{browser::Watch, icons, look::*};
use eframe::egui::{self, Align2, Color32, Rect, ScrollArea, Sense, Ui, UiBuilder, pos2, text::LayoutJob, vec2};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

const ROW: f32 = 19.;
const GREEN: Color32 = Color32::from_rgb(0x5B, 0xD1, 0x7F);
const RED: Color32 = Color32::from_rgb(0xF0, 0x72, 0x6A);

#[derive(Clone, PartialEq, Default, Debug)]
pub enum Tab {
    #[default]
    Page,
    Code,
    Agents,
    Files,
    File(String),
}

/// One call of the AI: a file it writes, or a command.
struct Part {
    id: i64,
    title: String,
    path: String,
    done: bool,
    lines: Vec<(char, String)>,
}

type Loaded = Arc<Mutex<Option<Option<egui::ColorImage>>>>; // nothing yet, or the picture, or that it did not work

struct Look {
    raw: Value,
    lines: Vec<String>,
    asked: Option<Loaded>,
    picture: Option<egui::TextureHandle>,
}

#[derive(Default)]
pub struct Desk {
    pub shown: Tab,
    thread: String,
    files: Vec<String>,
    parts: Vec<Part>,
    looks: HashMap<String, Look>,
    place: Option<Value>,
    waits: Option<String>, // the path that was asked for; the answer has the full one
    watching: bool,
    unfolded: HashMap<String, bool>, // sub-agents that the user opened or closed
    seen: Option<Tab>, // the tab that the row has scrolled to
}

fn text(v: &Value) -> String {
    v.as_str().unwrap_or_default().to_owned()
}

fn last(path: &str) -> &str {
    path.rsplit(['\\', '/']).find(|p| !p.is_empty()).unwrap_or(path)
}

fn icon(kind: &str) -> char {
    match kind {
        "folder" => icons::FOLDER,
        "image" => icons::PICTURE,
        "video" | "audio" => icons::PLAY,
        _ => icons::DOCUMENT,
    }
}

impl Desk {
    pub fn chat(&mut self, thread: &str) {
        if self.thread != thread {
            *self = Self { thread: thread.to_owned(), ..Default::default() };
        }
    }

    /// Messages of the types "look" and "coding".
    pub fn receive(&mut self, m: &Value) {
        if m["threadId"].as_str() != Some(&self.thread) {
            return;
        }
        if m["type"] == "look" {
            let path = text(&m["path"]);
            if m["folder"] == true {
                self.place = Some(m.clone());
                return;
            }
            if let Some(asked) = self.waits.take().filter(|a| *a != path) {
                self.files.retain(|f| *f != path);
                self.files.iter_mut().filter(|f| **f == asked).for_each(|f| *f = path.clone());
                if self.shown == Tab::File(asked) {
                    self.shown = Tab::File(path.clone());
                }
            }
            let lines = m["text"].as_str().map(|t| t.split('\n').map(|l| l.replace('\t', "    ")).collect()).unwrap_or_default();
            self.looks.insert(path, Look { raw: m.clone(), lines, asked: None, picture: None });
            return;
        }
        if m["first"] == true {
            self.parts.clear();
        }
        let id = m["id"].as_i64().unwrap_or(0);
        if id == 0 {
            return;
        }
        if self.parts.last().is_none_or(|p| p.id != id) {
            self.parts.push(Part { id, title: String::new(), path: String::new(), done: false, lines: vec![] });
        }
        if self.parts.len() > 30 {
            self.parts.remove(0);
        }
        let part = self.parts.last_mut().unwrap();
        (part.title, part.path, part.done) = (text(&m["title"]), text(&m["path"]), m["done"] == true);
        part.lines.truncate(m["keep"].as_u64().unwrap_or(0) as usize);
        let marks = text(&m["marks"]);
        let new = m["lines"].as_array().into_iter().flatten().zip(marks.chars().chain(std::iter::repeat(' ')));
        part.lines.extend(new.map(|(l, mark)| (mark, text(l).replace('\t', "    "))));
    }

    fn ask(&self, path: Option<&str>) -> Value {
        json!({"op": "look", "threadId": self.thread, "path": path})
    }

    /// The AI has changed files: what is on screen is read again.
    pub fn changed(&self) -> Option<Value> {
        match &self.shown {
            Tab::File(path) => Some(self.ask(Some(path))),
            Tab::Files => Some(self.ask(self.place.as_ref().and_then(|p| p["path"].as_str()))),
            _ => None,
        }
    }

    /// The PC tells about the code only while it is on screen.
    pub fn watch(&mut self, on: bool) -> Option<Value> {
        let on = on && self.shown == Tab::Code;
        (self.watching != on).then(|| {
            self.watching = on;
            json!({"op": "watchCode", "threadId": self.thread, "on": on})
        })
    }

    pub fn open(&mut self, path: &str, out: &mut Vec<Value>) {
        if !self.files.iter().any(|f| f == path) {
            self.files.push(path.to_owned());
            if self.files.len() > 8 {
                let old = self.files.remove(0);
                self.looks.remove(&old);
            }
        }
        self.shown = Tab::File(path.to_owned());
        self.waits = Some(path.to_owned());
        out.push(self.ask(Some(path)));
    }

    fn files_tab(&mut self, out: &mut Vec<Value>) {
        self.shown = Tab::Files;
        out.push(self.ask(self.place.as_ref().filter(|p| p["why"].is_null()).and_then(|p| p["path"].as_str())));
    }

    /// The row of tabs. `state` is what the PC says about the browser.
    pub fn tabs(&mut self, ui: &mut Ui, rect: Rect, state: &Value, writing: bool, busy: usize, closed: &mut bool, out: &mut Vec<Value>) {
        let page = |what: &str, id: &Value| json!({"op": "browser", "threadId": self.thread, "do": what, "id": id});
        let (mut show, mut shut, mut browser) = (None, None, None);
        let jump = self.seen.as_ref() != Some(&self.shown);
        self.seen = Some(self.shown.clone());
        let mut row = ui.new_child(UiBuilder::new().id_salt("desk tabs").max_rect(rect).layout(egui::Layout::right_to_left(egui::Align::Center)));
        row.spacing_mut().item_spacing.x = 4.;
        if icon_button_in(&mut row, icons::CLOSE, "Hide this side", 32., Color32::TRANSPARENT, DIM).clicked() {
            *closed = true;
        }
        if icon_button_in(&mut row, icons::ADD, "New page", 32., Color32::TRANSPARENT, TEXT).clicked() {
            browser = Some(page(if state["open"] == true { "newTab" } else { "open" }, &Value::Null));
            show = Some(Tab::Page);
        }
        row.with_layout(egui::Layout::left_to_right(egui::Align::Center), |ui| {
            ScrollArea::horizontal().id_salt("desk tab row").scroll_bar_visibility(egui::scroll_area::ScrollBarVisibility::AlwaysHidden).show(ui, |ui| {
                ui.spacing_mut().item_spacing.x = 6.;
                if chip(ui, icons::TERMINAL, "Live code", self.shown == Tab::Code, writing && self.parts.last().is_some_and(|p| !p.done), false).0 {
                    show = Some(Tab::Code);
                }
                let pages = state["tabs"].as_array().map(Vec::as_slice).unwrap_or_default();
                if pages.is_empty() && chip(ui, icons::GLOBE, "Browser", self.shown == Tab::Page, false, false).0 {
                    show = Some(Tab::Page);
                }
                for p in pages {
                    let url = p["url"].as_str().unwrap_or_default();
                    let host = url.split("://").nth(1).and_then(|r| r.split('/').next()).unwrap_or("New page");
                    let name = p["title"].as_str().filter(|t| !t.is_empty()).unwrap_or(host);
                    let on = p["on"] == true;
                    let (hit, close) = chip(ui, icons::GLOBE, name, on && self.shown == Tab::Page, false, true);
                    if close {
                        browser = Some(page("closeTab", &p["id"]));
                    } else if hit {
                        show = Some(Tab::Page);
                        if !on {
                            browser = Some(page("pickTab", &p["id"]));
                        }
                    }
                }
                let name = if busy > 0 { format!("Sub-agents · {busy}") } else { "Sub-agents".to_owned() };
                if chip(ui, icons::PEOPLE, &name, self.shown == Tab::Agents, busy > 0, false).0 {
                    show = Some(Tab::Agents);
                }
                if chip(ui, icons::FOLDER, "Files", self.shown == Tab::Files, false, false).0 {
                    show = Some(Tab::Files);
                }
                for f in &self.files {
                    let kind = self.looks.get(f).map(|l| text(&l.raw["kind"])).unwrap_or_default();
                    let on = self.shown == Tab::File(f.clone());
                    let (hit, close) = chip(ui, icon(&kind), last(f), on, false, true);
                    if on && jump {
                        ui.scroll_to_cursor(Some(egui::Align::Max));
                    }
                    if close {
                        shut = Some(f.clone());
                    } else if hit {
                        show = Some(Tab::File(f.clone()));
                    }
                }
            });
        });
        out.extend(browser);
        if let Some(path) = shut {
            let at = self.files.iter().position(|f| *f == path).unwrap_or(0);
            self.files.remove(at);
            self.looks.remove(&path);
            if self.shown == Tab::File(path) {
                self.shown = self.files.get(at.min(self.files.len().saturating_sub(1))).map_or(Tab::Files, |f| Tab::File(f.clone()));
                out.extend(self.changed());
            }
        }
        match show {
            Some(Tab::Files) => self.files_tab(out),
            Some(Tab::File(path)) => self.open(&path, out),
            Some(tab) => self.shown = tab,
            None => {}
        }
        out.extend(self.watch(true));
    }

    /// What the chosen tab shows when it is not a web page.
    pub fn body(&mut self, ui: &mut Ui, rect: Rect, working: bool, agents: &[Value], watch: impl Fn() -> Watch, out: &mut Vec<Value>) {
        ui.painter().rect(rect, 14, MAIN, egui::Stroke::new(1., LINE), egui::StrokeKind::Inside);
        let mut inner = ui.new_child(UiBuilder::new().id_salt(("desk", format!("{:?}", self.shown))).max_rect(rect.shrink(8.)));
        inner.set_clip_rect(rect.shrink(1.));
        match self.shown.clone() {
            Tab::Page => {}
            Tab::Code => self.code(&mut inner, working, out),
            Tab::Agents => self.agents(&mut inner, agents, out),
            Tab::Files => self.list(&mut inner, out),
            Tab::File(path) => self.file(&mut inner, &path, watch, out),
        }
    }

    fn code(&mut self, ui: &mut Ui, working: bool, out: &mut Vec<Value>) {
        if self.parts.is_empty() {
            return hint(ui, icons::TERMINAL, "No code yet", "When Onyx writes code or runs a command in this chat, you see it here, line by line.");
        }
        let rows: Vec<(usize, Option<usize>)> = self.parts.iter().enumerate().flat_map(|(p, part)| std::iter::once((p, None)).chain((0..part.lines.len()).map(move |l| (p, Some(l))))).collect();
        let mut open = None;
        ScrollArea::both().id_salt("live code").auto_shrink(false).stick_to_bottom(true).show_rows(ui, ROW, rows.len(), |ui, range| {
            ui.spacing_mut().item_spacing.y = 0.;
            for &(p, l) in &rows[range] {
                let part = &self.parts[p];
                let Some(l) = l else {
                    let (r, hit) = ui.allocate_exact_size(vec2(ui.available_width(), ROW), Sense::click());
                    ui.painter().rect_filled(r, 5, RAISED);
                    let g = line(ui, &part.title, bold(12.5), TEXT, r.width() - 110.);
                    let mut x = r.left() + 8. + g.size().x + 8.;
                    ui.painter().galley(pos2(r.left() + 8., r.center().y - g.size().y / 2.), g, TEXT);
                    for (mark, sign, color) in [('+', '+', GREEN), ('-', '\u{2212}', RED)] {
                        let count = part.lines.iter().filter(|(m, _)| *m == mark).count();
                        if count > 0 {
                            x = ui.painter().text(pos2(x, r.center().y), Align2::LEFT_CENTER, format!("{sign}{count}"), font(11.5), color).right() + 6.;
                        }
                    }
                    if !part.done && working {
                        spinner(ui, pos2(r.right() - 14., r.center().y), 5., TEXT);
                    }
                    if !part.path.is_empty() && hit.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Open this file").clicked() {
                        open = Some(part.path.clone());
                    }
                    continue;
                };
                let (mark, words) = &part.lines[l];
                draw(ui, *mark, if *mark == ' ' { String::new() } else { mark.to_string() }, 14., words);
            }
        });
        if let Some(path) = open {
            self.open(&path, out);
        }
    }

    /// Opens the tab with one sub-agent.
    pub fn agent(&mut self, id: &str) {
        self.shown = Tab::Agents;
        self.unfolded.insert(id.to_owned(), true);
    }

    /// What each sub-agent does, step by step, and what it reported. The newest first.
    fn agents(&mut self, ui: &mut Ui, all: &[Value], out: &mut Vec<Value>) {
        if all.is_empty() {
            return hint(ui, icons::PEOPLE, "No sub-agents yet", "Onyx starts them by itself when a part of a task stands alone, or when you ask for them. You can watch each one here.");
        }
        ScrollArea::vertical().id_salt("agents").auto_shrink(false).show(ui, |ui| {
            ui.spacing_mut().item_spacing.y = 8.;
            for (title, on) in [("Working now", true), ("Finished", false)] {
                let some: Vec<&Value> = all.iter().filter(|h| runs(h) == on).collect();
                if some.is_empty() {
                    continue;
                }
                ui.label(egui::RichText::new(format!("{title} · {}", some.len())).font(bold(12.)).color(DIM));
                for h in some {
                    let id = text(&h["id"]);
                    let open = self.unfolded.get(&id).copied().unwrap_or(on);
                    let hit = egui::Frame::new().fill(SIDE).corner_radius(12).stroke(egui::Stroke::new(1., LINE)).inner_margin(egui::Margin::symmetric(12, 8)).show(ui, |ui| agent_card(ui, h, open, &self.thread, out)).inner;
                    if hit {
                        self.unfolded.insert(id, !open);
                    }
                }
                ui.add_space(6.);
            }
        });
    }

    fn list(&mut self, ui: &mut Ui, out: &mut Vec<Value>) {
        let Some(place) = self.place.clone() else { return spinner(ui, ui.max_rect().center(), 10., TEXT) };
        if let Some(why) = place["why"].as_str() {
            return hint(ui, icons::FOLDER, "No files here", why);
        }
        let mut wanted = None;
        ScrollArea::vertical().id_salt(("files", text(&place["path"]))).auto_shrink(false).show(ui, |ui| {
            let recent: Vec<&str> = place["recent"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
            if !recent.is_empty() {
                ui.label(egui::RichText::new("Written by Onyx").font(bold(12.)).color(DIM));
                for path in recent {
                    if row(ui, Some(icons::EDIT), last(path), "", false, 32.).on_hover_text(path).clicked() {
                        wanted = Some((path.to_owned(), false));
                    }
                }
                ui.add_space(8.);
            }
            ui.label(egui::RichText::new(text(&place["name"])).font(bold(12.)).color(DIM));
            if let Some(up) = place["up"].as_str()
                && row(ui, Some(icons::LEFT), "Back", "", false, 32.).clicked()
            {
                wanted = Some((up.to_owned(), true));
            }
            for one in place["items"].as_array().into_iter().flatten() {
                let (name, folder) = (text(&one["name"]), one["folder"] == true);
                let size = if folder { String::new() } else { size(one["size"].as_u64().unwrap_or(0)) };
                if row(ui, Some(icon(one["kind"].as_str().unwrap_or(""))), &name, &size, false, 32.).clicked() {
                    wanted = Some((format!("{}\\{name}", text(&place["path"]).trim_end_matches('\\')), folder));
                }
            }
        });
        match wanted {
            Some((path, true)) => out.push(self.ask(Some(&path))),
            Some((path, false)) => self.open(&path, out),
            None => {}
        }
    }

    fn file(&mut self, ui: &mut Ui, path: &str, watch: impl Fn() -> Watch, out: &mut Vec<Value>) {
        let thread = self.thread.clone();
        let Some(look) = self.looks.get_mut(path) else { return spinner(ui, ui.max_rect().center(), 10., TEXT) };
        let kind = text(&look.raw["kind"]);
        let page = [".html", ".htm", ".svg", ".md"].iter().any(|e| path.to_lowercase().ends_with(e));
        let mut show = false;
        ui.horizontal(|ui| {
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if kind == "text" && icon_button_in(ui, icons::COPY, "Copy all", 28., Color32::TRANSPARENT, DIM).clicked() {
                    ui.ctx().copy_text(look.lines.join("\n"));
                }
                if page && button(ui, "Show as a page", RAISED2, TEXT, None).clicked() {
                    show = true;
                }
                let g = line(ui, path, font(12.), DIM, ui.available_width());
                let (r, _) = ui.allocate_exact_size(vec2(ui.available_width(), 28.), Sense::hover());
                ui.painter().galley(pos2(r.left() + 4., r.center().y - g.size().y / 2.), g, DIM);
            });
        });
        if show {
            out.push(json!({"op": "preview", "threadId": thread, "file": path}));
            self.shown = Tab::Page;
            return;
        }
        match kind.as_str() {
            "text" => {
                let wide = look.lines.len().to_string().len() as f32 * 7.5 + 4.;
                let more = look.raw["cut"] == true;
                ScrollArea::both().id_salt(path).auto_shrink(false).show_rows(ui, ROW, look.lines.len() + more as usize, |ui, range| {
                    ui.spacing_mut().item_spacing.y = 0.;
                    for n in range {
                        match look.lines.get(n) {
                            Some(words) => draw(ui, ' ', (n + 1).to_string(), wide, words),
                            None => _ = ui.label(egui::RichText::new("The file goes on. Only its beginning is shown.").font(font(12.)).color(DIM)),
                        }
                    }
                });
            }
            "gone" => hint(ui, icons::DOCUMENT, "It did not open", look.raw["why"].as_str().unwrap_or("")),
            "image" => {
                let asked = look.asked.get_or_insert_with(|| {
                    let (slot, watch, ctx) = (Loaded::default(), watch(), ui.ctx().clone());
                    let (there, address) = (slot.clone(), format!("{}/look/file?threadId={}&path={}", watch.base, crate::net::encode(&thread), crate::net::encode(path)));
                    std::thread::spawn(move || {
                        let data = watch.agent.get(address).header("Cookie", &watch.cookie).call().ok().and_then(|mut r| r.body_mut().with_config().limit(60_000_000).read_to_vec().ok());
                        let picture = data.and_then(|d| image::load_from_memory(&d).ok()).map(|i| {
                            let i = if i.width().max(i.height()) > 2400 { i.thumbnail(2400, 2400) } else { i }.into_rgba8();
                            egui::ColorImage::from_rgba_unmultiplied([i.width() as usize, i.height() as usize], &i)
                        });
                        *there.lock().unwrap() = Some(picture);
                        ctx.request_repaint();
                    });
                    slot
                });
                let here = asked.lock().unwrap().take_if(|p| p.is_some()).flatten();
                if let Some(p) = here {
                    look.picture = Some(ui.ctx().load_texture("desk picture", p, egui::TextureOptions::LINEAR));
                }
                let failed = matches!(*asked.lock().unwrap(), Some(None));
                let space = ui.available_rect_before_wrap();
                if let Some(t) = &look.picture {
                    let full = t.resolution_vec2();
                    let size = full * (space.width() / full.x).min(space.height() / full.y).min(1.);
                    egui::Image::new((t.id(), size)).paint_at(ui, Rect::from_center_size(space.center(), size));
                } else if failed {
                    hint(ui, icons::PICTURE, "No preview", "This picture cannot be shown here.");
                } else {
                    spinner(ui, space.center(), 10., TEXT);
                }
            }
            "video" | "audio" | "pdf" if std::path::Path::new(path).is_file() => {
                hint(ui, icon(&kind), last(path), "It opens in the app that Windows uses for this kind of file.");
                let at = Rect::from_center_size(ui.max_rect().center() + vec2(0., 64.), vec2(110., 36.));
                let mut low = ui.new_child(UiBuilder::new().id_salt("open file").max_rect(at));
                if button(&mut low, "Open", TEXT, Color32::BLACK, Some(110.)).clicked() {
                    let _ = std::process::Command::new("explorer").arg(path).spawn();
                }
            }
            _ => hint(ui, icons::DOCUMENT, "No preview", "This kind of file cannot be shown here."),
        }
    }
}

pub fn runs(h: &Value) -> bool {
    matches!(h["state"].as_str(), Some("working" | "waiting"))
}

/// The name of a sub-agent, and its kind when it has a name of its own.
pub fn called(h: &Value) -> (String, &'static str) {
    let role = match h["role"].as_str() { Some("reader") => "Reader", Some("coder") => "Coder", _ => "Sub-agent" };
    match h["name"].as_str() { None | Some("" | "Helper") => (role.to_owned(), ""), Some(name) => (name.to_owned(), role) }
}

pub fn doing(h: &Value) -> String {
    match h["state"].as_str() {
        Some("waiting") => "needs your approval".into(),
        Some("working") => h["doing"].as_str().filter(|d| !d.is_empty()).unwrap_or("Thinking").to_owned(),
        Some("done") => "finished".into(),
        Some("failed") => "did not manage it".into(),
        _ => "stopped".into(),
    }
}

pub fn steps(h: &Value) -> String {
    let n = h["steps"].as_u64().unwrap_or(0);
    format!("{n} step{}", if n == 1 { "" } else { "s" })
}

pub fn agent_mark(ui: &Ui, at: egui::Pos2, state: &str, small: f32) {
    let p = ui.painter();
    match state {
        "working" | "now" => spinner(ui, at, 7. * small, TEXT),
        "waiting" => _ = p.circle_filled(at, 4.5 * small, WARN),
        "done" => {
            p.circle_filled(at, 8. * small, GREEN);
            p.line([vec2(-3.4, 0.2), vec2(-1., 2.7), vec2(3.6, -2.5)].map(|v| at + v * small).to_vec(), egui::Stroke::new(1.7 * small, Color32::BLACK));
        }
        "failed" | "bad" => _ = p.text(at, Align2::CENTER_CENTER, icons::CLOSE, icon_font(11. * small), WARN),
        _ => _ = p.rect_filled(Rect::from_center_size(at, vec2(8., 8.) * small), 2, DIM),
    }
}

pub fn agent_stop(ui: &Ui, at: egui::Pos2, name: &str, id: egui::Id) -> bool {
    let stop = ui.interact(Rect::from_center_size(at, vec2(26., 26.)), id, Sense::click());
    ui.painter().rect_filled(stop.rect, 6, tint(Color32::WHITE, 0.05 + 0.08 * hover(ui, &stop)));
    ui.painter().rect_filled(Rect::from_center_size(at, vec2(8., 8.)), 1, TEXT);
    stop.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, format!("Stop {name}")));
    stop.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Stop this sub-agent").clicked()
}

fn lasted(h: &Value) -> Option<String> {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).ok()?.as_secs_f64();
    let s = (h["until"].as_f64().filter(|_| !runs(h)).unwrap_or(now) - h["since"].as_f64()?).max(0.) as u64;
    Some(if s < 60 { format!("{s} s") } else if s < 600 { format!("{} min {} s", s / 60, s % 60) } else { format!("{} min", s / 60) })
}

/// One sub-agent. Returns whether its head was clicked.
fn agent_card(ui: &mut Ui, h: &Value, open: bool, thread: &str, out: &mut Vec<Value>) -> bool {
    ui.set_width(ui.available_width());
    ui.spacing_mut().item_spacing.y = 4.;
    let (on, (name, role), state) = (runs(h), called(h), h["state"].as_str().unwrap_or(""));
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 36.), Sense::click());
    agent_mark(ui, pos2(rect.left() + 9., rect.center().y), state, 1.);
    let right = rect.right() - if on { 36. } else { 18. };
    if on {
        if agent_stop(ui, pos2(rect.right() - 13., rect.center().y), &name, r.id.with("stop")) {
            out.push(json!({"op": "helperStop", "threadId": thread, "id": h["id"]}));
        }
        ui.ctx().request_repaint_after(std::time::Duration::from_secs(1));
    } else {
        ui.painter().text(pos2(rect.right() - 7., rect.center().y), Align2::CENTER_CENTER, if open { icons::CHEVRON_DOWN } else { icons::CHEVRON_RIGHT }, icon_font(10.), DIM);
    }
    let g = line(ui, &name, bold(13.5), TEXT, 180.);
    let x = rect.left() + 28.;
    let next = x + g.size().x + 10.;
    ui.painter().galley(pos2(x, rect.center().y - g.size().y / 2.), g, TEXT);
    let about = [role.to_owned(), steps(h), lasted(h).unwrap_or_default()].into_iter().filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" · ");
    let g = line(ui, &about, font(12.5), DIM, right - next);
    ui.painter().galley(pos2(next, rect.center().y - g.size().y / 2.), g, DIM);
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, format!("{name}, {}", doing(h))));
    let say = |ui: &mut Ui, words: &str, size: f32, color| _ = ui.add(egui::Label::new(egui::RichText::new(words).size(size).color(color)).wrap());
    let part = |ui: &mut Ui, title: &str| {
        ui.add_space(6.);
        ui.label(egui::RichText::new(title).font(bold(11.5)).color(DIM));
    };
    if !open {
        let words = h["result"].as_str().filter(|t| !on && !t.is_empty()).map_or_else(|| doing(h), str::to_owned);
        let g = line(ui, &words, font(13.), DIM, rect.width() - 28.);
        let (low, _) = ui.allocate_exact_size(vec2(ui.available_width(), 20.), Sense::hover());
        ui.painter().galley(pos2(low.left() + 28., low.top()), g, DIM);
        return r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked();
    }
    part(ui, "Task");
    say(ui, h["brief"].as_str().or(h["task"].as_str()).unwrap_or(""), 13., TEXT);
    let log = h["log"].as_array().map(Vec::as_slice).unwrap_or_default();
    if on || !log.is_empty() {
        part(ui, "What it does");
        let mut step = |words: &str, state: &str| {
            let color = if matches!(state, "now" | "working" | "waiting") { TEXT } else { DIM };
            let g = ui.painter().layout(words.to_owned(), font(13.), color, ui.available_width() - 26.);
            let (r, _) = ui.allocate_exact_size(vec2(ui.available_width(), g.size().y + 5.), Sense::hover());
            agent_mark(ui, pos2(r.left() + 8., r.top() + 10.), state, 0.78);
            ui.painter().galley(pos2(r.left() + 24., r.top() + 2.), g, color);
        };
        for row in log {
            step(row["text"].as_str().unwrap_or(""), row["state"].as_str().unwrap_or("done"));
        }
        if on && !log.iter().any(|r| r["state"] == "now") {
            step(&doing(h), state);
        }
    }
    if let Some(report) = h["report"].as_str().filter(|t| !t.is_empty()).or(h["result"].as_str().filter(|t| !t.is_empty())) {
        part(ui, if on { "What it says" } else { "Report" });
        crate::markdown::show(ui, &crate::markdown::parse(report), &mut Vec::new(), Color32::from_rgb(0x8F, 0xB8, 0xFF));
    }
    ui.add_space(4.);
    r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked()
}

fn size(bytes: u64) -> String {
    match bytes {
        0..1000 => format!("{bytes} B"),
        1000..1_000_000 => format!("{} KB", bytes / 1000),
        _ => format!("{:.1} MB", bytes as f64 / 1e6),
    }
}

fn hint(ui: &Ui, icon: char, title: &str, words: &str) {
    let c = ui.max_rect().center();
    ui.painter().circle_filled(c - vec2(0., 62.), 26., RAISED);
    ui.painter().text(c - vec2(0., 62.), Align2::CENTER_CENTER, icon, icon_font(20.), TEXT);
    ui.painter().text(c - vec2(0., 14.), Align2::CENTER_CENTER, title, bold(18.), TEXT);
    let g = ui.painter().layout(words.to_owned(), font(13.5), DIM, (ui.max_rect().width() - 40.).min(380.));
    ui.painter().galley(pos2(c.x - g.size().x / 2., c.y + 4.), g, DIM);
}

/// Returns whether it was chosen, and whether it was closed.
fn chip(ui: &mut Ui, icon: char, name: &str, on: bool, dot: bool, closes: bool) -> (bool, bool) {
    let color = if on { Color32::BLACK } else { DIM };
    let g = line(ui, name, font(12.5), color, 130.);
    let close = on && closes;
    let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 40. + if dot { 12. } else { 0. } + if close { 16. } else { 0. }, 30.), Sense::click());
    r.widget_info(|| egui::WidgetInfo::selected(egui::Role::Button, true, on, name));
    let r = r.on_hover_cursor(egui::CursorIcon::PointingHand);
    ui.painter().rect_filled(rect, 15, if on { TEXT } else if r.hovered() { RAISED2 } else { RAISED });
    ui.painter().text(pos2(rect.left() + 17., rect.center().y), Align2::CENTER_CENTER, icon, icon_font(11.), color);
    let end = rect.left() + 28. + g.size().x;
    ui.painter().galley(pos2(rect.left() + 28., rect.center().y - g.size().y / 2.), g, color);
    if dot {
        ui.painter().circle_filled(pos2(end + 9., rect.center().y), 3., GREEN);
    }
    if close {
        let x = ui.interact(Rect::from_center_size(pos2(rect.right() - 14., rect.center().y), vec2(22., 28.)), r.id.with("close"), Sense::click()).on_hover_text("Close this tab");
        ui.painter().text(x.rect.center(), Align2::CENTER_CENTER, icons::CLOSE, icon_font(9.), color);
        if x.clicked() {
            return (false, true);
        }
    }
    (r.clicked(), false)
}

fn draw(ui: &mut Ui, mark: char, number: String, wide: f32, words: &str) {
    if mark == '~' {
        let (r, _) = ui.allocate_exact_size(vec2(ui.available_width(), ROW), Sense::hover());
        ui.painter().hline(r.x_range(), r.center().y, egui::Stroke::new(1., LINE));
        return;
    }
    let g = ui.painter().layout_job(paint(words, mark == '-'));
    let (r, _) = ui.allocate_exact_size(vec2((g.size().x + wide + 24.).max(ui.available_width()), ROW), Sense::hover());
    if mark != ' ' {
        ui.painter().rect_filled(r, 0, if mark == '+' { GREEN } else { RED }.gamma_multiply(0.1));
    }
    let side = if mark == '+' { GREEN } else if mark == '-' { RED } else { Color32::from_gray(0x5A) };
    ui.painter().text(pos2(r.left() + wide, r.center().y), Align2::RIGHT_CENTER, number, mono(11.), side);
    ui.painter().galley(pos2(r.left() + wide + 10., r.center().y - g.size().y / 2.), g, TEXT);
}

const WORDS: &str = " abstract and as async await auto bool boolean break byte case catch char class const constexpr continue def default defer del delete do double elif else enum export extends extern false final finally float fn for from func function global guard if impl implements import in include define ifdef ifndef endif pragma inline int int8_t int16_t int32_t int64_t interface internal is lambda let long match mod mut namespace new nil none None not null or override package param pass private protected protocol pub public raise return self short signed sizeof static str string String struct super switch template this throw throws true True False try type typedef typename uint8_t uint16_t uint32_t uint64_t union unsigned use using var virtual void volatile where while with yield ";

/// Colors for the words of a line, without knowing the language exactly.
fn paint(text: &str, old: bool) -> LayoutJob {
    let mut job = LayoutJob::default();
    let mut rest: &str = text;
    let fade = if old { 0.6 } else { 1. };
    while let Some(c) = rest.chars().next() {
        let next = rest[c.len_utf8()..].chars().next();
        let (end, color) = if (c == '/' && matches!(next, Some('/' | '*'))) || (c == '#' && matches!(next, None | Some(' ' | '!'))) {
            (rest.len(), Color32::from_gray(0x7A))
        } else if matches!(c, '"' | '\'' | '`') {
            let mut skip = false;
            let end = rest.char_indices().skip(1).find(|(_, x)| { let hit = *x == c && !skip; skip = *x == '\\' && !skip; hit }).map_or(rest.len(), |(i, _)| i + 1);
            (end, Color32::from_rgb(0xA6, 0xD8, 0x9A))
        } else if c.is_alphabetic() || c == '_' {
            let end = rest.find(|x: char| !x.is_alphanumeric() && x != '_').unwrap_or(rest.len());
            (end, if WORDS.contains(&format!(" {} ", &rest[..end])) { Color32::from_rgb(0x8F, 0xB8, 0xFF) } else { TEXT })
        } else if c.is_numeric() {
            (rest.find(|x: char| !x.is_alphanumeric() && x != '.').unwrap_or(rest.len()), Color32::from_rgb(0xF2, 0xBD, 0x80))
        } else {
            (rest.find(|x: char| x.is_alphanumeric() || matches!(x, '_' | '"' | '\'' | '`' | '/' | '#')).filter(|e| *e > 0).unwrap_or_else(|| if rest.starts_with(['/', '#']) { 1 } else { rest.len() }), TEXT)
        };
        job.append(&rest[..end], 0., egui::TextFormat::simple(mono(12.5), color.gamma_multiply(fade)));
        rest = &rest[end..];
    }
    job
}
