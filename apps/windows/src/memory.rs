//! What Onyx remembers across chats and models, and pictures looked up on the web without the model.
use crate::{
    app::{App, Attached, Attachment, Page, Panel},
    icons,
    look::*,
    model::{Kept, Note, Picture, Web},
    panels::{ask, modal},
    pictures::Viewer,
};
use eframe::egui::{self, Align2, Color32, Key, Rect, RichText, Sense, Ui, epaint::RectShape, pos2, vec2};
use serde_json::json;

#[derive(Default)]
pub struct Notes {
    pub on: bool,
    pub all: Vec<Note>,
    search: String,
    new: String,
    editing: Option<(String, String)>,
}

#[derive(Default)]
pub struct Lookup {
    words: String,
    asked: String,
    seq: u64,
    found: Option<Vec<Web>>,
    message: String,
}

impl Lookup {
    pub fn found(&mut self, seq: u64, found: Vec<Web>, message: String) {
        if seq == self.seq {
            (self.found, self.message) = (Some(found), message);
        }
    }
}

fn title(ui: &mut Ui, words: &str) -> bool {
    ui.horizontal(|ui| {
        ui.label(RichText::new(words).font(bold(19.)));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| icon_button(ui, icons::CLOSE, "Close").clicked()).inner
    })
    .inner
}

pub fn field<'a>(text: &'a mut String, hint: &str) -> egui::TextEdit<'a> {
    egui::TextEdit::singleline(text).hint_text(RichText::new(hint).color(DIM)).font(font(14.)).background_color(MAIN).margin(vec2(12., 9.))
}

impl App {
    /// The whole note in one roomy box, in place of the list.
    fn note_editor(&mut self, ctx: &egui::Context) {
        let accent = self.accent();
        let Some(m) = &mut self.memory else { return };
        let Some((id, words)) = &mut m.editing else { return };
        let old = m.all.iter().find(|n| n.id == *id).map_or("", |n| &n.text);
        let (mut save, mut delete) = (false, false);
        let (shut, back) = modal(ctx, "note", 560., |ui| {
            let mut back = title(ui, "Edit note");
            // a note has no lines of its own, so Enter saves
            save = ui.input_mut(|i| i.consume_key(egui::Modifiers::NONE, Key::Enter));
            let r = ui.add(egui::TextEdit::multiline(words).id_salt("note").font(font(16.)).background_color(MAIN).margin(vec2(16., 14.)).char_limit(300).desired_rows(9).desired_width(f32::INFINITY));
            if ui.memory(|m| m.focused().is_none()) {
                r.request_focus();
            }
            ui.horizontal(|ui| {
                delete = button(ui, "Delete", RAISED2, WARN, None).clicked();
                ui.label(RichText::new(format!("{} of 300", words.chars().count())).size(12.5).color(DIM));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    save |= button(ui, "Save", accent, Color32::BLACK, Some(90.)).clicked();
                    back |= button(ui, "Cancel", RAISED2, TEXT, Some(90.)).clicked();
                });
            });
            back
        });
        let new = words.trim().to_owned();
        let mut out = None;
        if delete {
            out = Some(json!({"op": "memoryForget", "id": id}));
        } else if save && !new.is_empty() && new != old {
            out = Some(json!({"op": "memorySet", "id": id, "text": new}));
        }
        // a click beside it does not throw away what was written
        let shut = shut && (new == old || ctx.input(|i| i.key_pressed(Key::Escape)));
        if back || shut || delete || save && !new.is_empty() {
            m.editing = None;
        }
        if let Some(message) = out {
            self.send(message);
        }
    }

    pub fn memory_panel(&mut self, ctx: &egui::Context) -> bool {
        if self.memory.as_ref().is_some_and(|m| m.editing.is_some()) {
            self.note_editor(ctx);
            return false;
        }
        let accent = if self.settings.theme == 0 { THEMES[2].1 } else { self.accent() };
        let mut out = vec![];
        let (mut clear, mut open) = (false, None);
        let (shut, done) = modal(ctx, "memory", 560., |ui| {
            let done = title(ui, "Memory");
            let notice = self.notice.clone();
            let Some(m) = &mut self.memory else { return done };
            ui.label(RichText::new("Short notes that Chat and Coding share, on all your devices. They are kept on your PC.").size(12.5).color(DIM));
            if toggle(ui, &mut m.on, "Use and add notes", accent) {
                out.push(json!({"op": "memorySwitch", "on": m.on}));
            }
            ui.horizontal(|ui| {
                let wide = ui.available_width() - 78.;
                let r = ui.add(field(&mut m.new, "Something it should know").char_limit(300).desired_width(wide));
                let enter = r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter));
                if (button(ui, "Add", RAISED2, TEXT, Some(70.)).clicked() || enter) && !m.new.trim().is_empty() {
                    out.push(json!({"op": "memorySet", "text": m.new.trim()}));
                    m.new.clear();
                }
            });
            if !notice.is_empty() {
                ui.add(egui::Label::new(RichText::new(notice).size(13.).color(WARN)).wrap());
            }
            if m.all.len() > 5 {
                ui.add(field(&mut m.search, "Search the notes").desired_width(f32::INFINITY));
            }
            let want = m.search.trim().to_lowercase();
            let height = (ctx.content_rect().height() - 400.).clamp(150., 420.);
            egui::ScrollArea::vertical().max_height(height).min_scrolled_height(height).auto_shrink([false, false]).show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 0.;
                if m.all.is_empty() {
                    ui.add_space(24.);
                    ui.vertical_centered(|ui| ui.label(RichText::new("Nothing yet. Say \"remember that…\" in any chat.").size(13.5).color(DIM)));
                }
                for note in m.all.iter().filter(|n| want.is_empty() || n.text.to_lowercase().contains(&want) || n.chat.to_lowercase().contains(&want)) {
                    let words = ui.painter().layout(note.text.clone(), font(14.), TEXT, ui.available_width() - 100.);
                    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), words.size().y + 36.), Sense::click());
                    ui.painter().rect_filled(rect.shrink2(vec2(0., 1.)), ROUND, tint(Color32::WHITE, 0.06 * hover(ui, &r)));
                    ui.painter().galley(rect.min + vec2(10., 7.), words, TEXT);
                    let by = match note.by.as_str() {
                        "you" => "Added by you".to_owned(),
                        by => format!("{}  ·  {}", if by == "coding" { "Coding" } else { "Chat" }, if note.chat.is_empty() { "a chat" } else { &note.chat }),
                    };
                    let g = line(ui, &format!("{by}  ·  {}", crate::library::day(note.at)), font(12.), DIM, rect.width() - 100.);
                    ui.painter().galley(pos2(rect.left() + 10., rect.bottom() - 24.), g, DIM);
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Edit note"));
                    let mut used = row_end(ui, &r, icons::DELETE, "Delete", false);
                    if used {
                        out.push(json!({"op": "memoryForget", "id": note.id}));
                    }
                    if let Some(id) = &note.thread {
                        let spot = r.clone().with_new_rect(r.rect.translate(vec2(-34., 0.)));
                        let spot = egui::Response { id: r.id.with("chat"), ..spot };
                        if row_end(ui, &spot, icons::CHAT, "Open its chat", false) {
                            (open, used) = (Some(id.clone()), true);
                        }
                    }
                    if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() && !used {
                        m.editing = Some((note.id.clone(), note.text.clone()));
                    }
                }
            });
            if !m.all.is_empty() {
                clear = button(ui, "Delete all", RAISED2, WARN, None).clicked();
            }
            done
        });
        for m in out {
            self.notice.clear();
            self.send(m);
        }
        if clear {
            self.panel = Some(Panel::MemoryClear);
            return false;
        }
        if let Some(id) = open {
            self.open(&id);
            return true;
        }
        shut || done
    }

    pub fn clear_memory(&mut self, ctx: &egui::Context) -> bool {
        let (shut, answer) = ask(ctx, "Delete all notes?", "Everything Onyx remembers is deleted, for all chats and devices. This cannot be undone.", "Delete all", WARN);
        if answer == Some(true) {
            self.send(json!({"op": "memoryClear"}));
        }
        if shut || answer.is_some() {
            self.panel = Some(Panel::Memory);
        }
        false
    }

    // Pictures from the web

    pub fn look_up(&mut self, words: &str) {
        self.panel = Some(Panel::Pictures);
        self.lookup.words = words.trim().to_owned();
        if !words.trim().is_empty() {
            self.lookup.seq += 1;
            (self.lookup.found, self.lookup.asked, self.lookup.message) = (None, self.lookup.words.clone(), String::new());
            self.send(json!({"op": "pictures", "query": self.lookup.words, "seq": self.lookup.seq}));
        }
    }

    pub fn pictures_panel(&mut self, ctx: &egui::Context) -> bool {
        let (mut go, mut used) = (false, false);
        let (shut, done) = modal(ctx, "pictures", 700., |ui| {
            let done = title(ui, "Pictures from the web");
            let r = ui.add(field(&mut self.lookup.words, "What should be in them?").desired_width(f32::INFINITY));
            if ui.memory(|m| m.focused().is_none()) && self.lookup.asked.is_empty() {
                r.request_focus();
            }
            go = r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter));
            let height = (ctx.content_rect().height() - 230.).clamp(160., 520.);
            egui::ScrollArea::vertical().max_height(height).min_scrolled_height(height).auto_shrink([false, false]).show(ui, |ui| match self.lookup.found.clone() {
                None if self.lookup.asked.is_empty() => {}
                None => {
                    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), height - 10.), Sense::hover());
                    spinner(ui, rect.center(), 10., DIM);
                }
                Some(all) if all.is_empty() => {
                    ui.label(RichText::new(if self.lookup.message.is_empty() { "Nothing found" } else { &self.lookup.message }).color(DIM));
                }
                Some(all) => used = self.web_row(ui, &all),
            });
            done
        });
        if go {
            let words = self.lookup.words.clone();
            self.look_up(&words);
        }
        shut || done || used
    }

    /// Results side by side in rows of one height, each with its title and where it is from. True when one was clicked.
    pub fn web_row(&mut self, ui: &mut Ui, all: &[Web]) -> bool {
        const GAP: f32 = 8.;
        const HIGH: f32 = 136.;
        let most = ui.available_width();
        let wide = |w: &Web| (HIGH * (w.width / w.height.max(1.)).clamp(0.7, 1.9)).min(most);
        let mut clicked = false;
        let mut n = 0;
        while n < all.len() {
            let (mut count, mut sum) = (0, 0.);
            while n + count < all.len() && (count == 0 || sum + wide(&all[n + count]) + GAP * count as f32 <= most) {
                sum += wide(&all[n + count]);
                count += 1;
            }
            // a full row reaches the edge
            let stretch = if n + count < all.len() { ((most - GAP * (count - 1) as f32) / sum).min(1.35) } else { 1. };
            let (rect, _) = ui.allocate_exact_size(vec2(most, HIGH + 42.), Sense::hover());
            let mut x = rect.left();
            for w in &all[n..n + count] {
                let place = Rect::from_min_size(pos2(x, rect.top()), vec2(wide(w) * stretch, HIGH + 40.));
                x += place.width() + GAP;
                if ui.is_rect_visible(place) {
                    clicked |= self.web_tile(ui, place, w);
                }
            }
            n += count;
        }
        clicked
    }

    fn web_tile(&mut self, ui: &mut Ui, place: Rect, w: &Web) -> bool {
        let r = ui.interact(place, ui.scope_id().with(("web", &w.media)), Sense::click());
        let t = hover(ui, &r);
        let tile = Rect::from_min_size(place.min, vec2(place.width(), place.height() - 40.));
        ui.painter().rect_filled(tile, 10, RAISED);
        if let Some((texture, came)) = self.shot(&format!("mini/{}", w.media), 640) {
            let seen = crate::chat::since(came, 0.25);
            if seen < 1. {
                ui.ctx().request_repaint();
            }
            let (here, real) = (tile.aspect_ratio(), w.width / w.height.max(1.));
            let part = if real > here { vec2(here / real, 1.) } else { vec2(1., real / here) };
            ui.painter().add(RectShape::filled(tile, 10, Color32::from_white_alpha((255. * seen) as u8)).with_texture(texture, Rect::from_center_size(pos2(0.5, 0.5), part)));
        } else if self.shots.gone(&format!("mini/{}", w.media)) {
            ui.painter().text(tile.center(), Align2::CENTER_CENTER, icons::PICTURE, icon_font(20.), DIM);
        }
        ui.painter().rect_filled(tile, 10, tint(Color32::WHITE, 0.07 * t));
        let g = line(ui, &w.title, font(12.5), TEXT, place.width());
        ui.painter().galley(pos2(place.left(), tile.bottom() + 5.), g, TEXT);
        let g = line(ui, &w.site, font(12.), DIM, place.width());
        ui.painter().galley(pos2(place.left(), tile.bottom() + 21.), g, DIM);
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, &w.title));
        let clicked = r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked();
        if clicked {
            let name = if w.title.is_empty() { "picture" } else { &w.title }.replace(['\\', '/', ':', '*', '?', '"', '<', '>', '|'], " ");
            let kept = Kept { id: w.media.clone(), picture: true, made: false, in_chat: true, name: format!("{name}.jpg"), size: 0, at: 0, thread: None, width: w.width, height: w.height };
            let mut v = Viewer::new(Picture::plain(&w.media, w.width, w.height), Some(kept), tile);
            v.web = Some(w.clone());
            self.viewer = Some(v);
        }
        clicked
    }

    /// Attaches a picture that is already in a chat.
    pub fn use_media(&mut self, id: &str) {
        self.viewer = None;
        (self.page, self.focus_draft) = (Page::Chat, true);
        if !self.attachments.iter().any(|a| matches!(&a.kind, Some(Attached::Media(m)) if m == id)) {
            self.attachments.push(Attachment { kind: Some(Attached::Media(id.to_owned())), ticket: 0, label: String::new(), ..Default::default() });
        }
    }
}
