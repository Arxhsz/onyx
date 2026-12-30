//! The open chat: header, messages, approvals and the message box.
use crate::{
    more::Sheet,
    app::{App, Page, Phase},
    icons,
    look::*,
    model::{Ask, Kind},
};
use eframe::egui::{self, Align, Align2, Color32, Key, Layout, Modifiers, Rect, RichText, Sense, Stroke, Ui, UiBuilder, pos2, vec2};
use std::time::{Duration, Instant};

const COLUMN: f32 = 760.;
const HEADER: f32 = 48.;
const HOLD: f64 = 0.45; // seconds that the stop button is held until it asks

/// id, name, what it means
pub const THINK: [(&str, &str, &str); 3] = [("instant", "Instant", "Answers at once"), ("quick", "Quick", "Thinks briefly"), ("deep", "Deep", "Takes its time, plans and checks")];

pub fn draft_id() -> egui::Id {
    egui::Id::unique("draft")
}

/// The middle column, at most as wide as is comfortable to read.
pub fn column(area: Rect) -> Rect {
    Rect::from_center_size(area.center(), vec2((area.width() - 36.).min(COLUMN), area.height()))
}

fn pill(ui: &mut Ui, words: &str, fill: Color32, color: Color32) -> egui::Response {
    let g = ui.painter().layout_no_wrap(words.to_owned(), font(13.), color);
    let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 22., 28.), Sense::click());
    let t = hover(ui, &r);
    ui.painter().rect_filled(rect, ROUND, fill);
    ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.1 * t));
    ui.painter().galley(rect.center() - g.size() / 2., g, color);
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    r.on_hover_cursor(egui::CursorIcon::PointingHand)
}

fn menu(r: &egui::Response, width: f32, content: impl FnOnce(&mut Ui)) {
    egui::Popup::menu(r).width(width).gap(6.).show(|ui| {
        ui.set_width(width);
        ui.spacing_mut().item_spacing.y = 0.;
        content(ui);
    });
}

fn choice(ui: &mut Ui, icon: char, words: &str, about: &str, chosen: bool) -> bool {
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 48.), Sense::click());
    let t = hover(ui, &r);
    ui.painter().rect_filled(rect, 6, tint(Color32::WHITE, 0.07 * t));
    ui.painter().text(pos2(rect.left() + 20., rect.center().y), Align2::CENTER_CENTER, icon, icon_font(16.), TEXT);
    let g = line(ui, words, font(14.), TEXT, rect.width() - 76.);
    ui.painter().galley(pos2(rect.left() + 42., rect.top() + 6.), g, TEXT);
    let g = line(ui, about, font(12.), DIM, rect.width() - 76.);
    ui.painter().galley(pos2(rect.left() + 42., rect.top() + 26.), g, DIM);
    if chosen {
        ui.painter().text(pos2(rect.right() - 18., rect.center().y), Align2::CENTER_CENTER, icons::CHECK, icon_font(13.), TEXT);
    }
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    if r.clicked() {
        ui.close();
    }
    r.clicked()
}

impl App {
    pub fn main_view(&mut self, ui: &mut Ui) {
        let all = ui.max_rect();
        let head = Rect::from_min_size(all.min, vec2(all.width(), HEADER));
        let mut top = ui.new_child(UiBuilder::new().id_salt("head").max_rect(head.shrink2(vec2(8., 0.))).layout(Layout::left_to_right(Align::Center)));
        self.header(&mut top);

        if self.page == Page::Library {
            let space = Rect::from_min_max(pos2(all.left(), head.bottom()), all.max);
            let mut body = ui.new_child(UiBuilder::new().id_salt("library").max_rect(space));
            body.set_clip_rect(space.intersect(ui.clip_rect()));
            self.library_view(&mut body);
            self.viewer_view(ui, all);
            return;
        }
        if self.more.talk.is_some() {
            let space = Rect::from_min_max(pos2(all.left(), head.bottom()), all.max);
            let mut body = ui.new_child(UiBuilder::new().id_salt("talk").max_rect(space));
            self.talk_view(&mut body);
            return;
        }
        // the message box is laid out from the bottom up, and the messages get what is left
        let kept = egui::Id::unique("foot height");
        let known = ui.data(|d| d.get_temp::<f32>(kept)).unwrap_or(90.);
        let space = Rect::from_min_max(pos2(all.left(), head.bottom()), pos2(all.right(), all.bottom() - known));
        let mut body = ui.new_child(UiBuilder::new().id_salt("body").max_rect(space));
        body.set_clip_rect(space.intersect(ui.clip_rect()));
        if self.page == Page::Images {
            self.images_view(&mut body);
        } else if self.is_blank() {
            if self.loading { self.orb.show(&body, space.center(), 140., self.accent(), None, 0.) } else { self.welcome(&mut body) }
        } else {
            self.messages(&mut body);
        }
        let col = column(all);
        let foot = Rect::from_min_max(pos2(col.left(), all.bottom() - known), pos2(col.right(), all.bottom()));
        let mut area = ui.new_child(UiBuilder::new().id_salt("foot").max_rect(foot));
        self.footer(&mut area);
        let height = area.min_rect().height() + 14.;
        if (height - known).abs() > 0.5 {
            ui.data_mut(|d| d.insert_temp(kept, height));
            ui.ctx().request_discard("the message box changed its height");
        }
        self.viewer_view(ui, Rect::from_min_max(head.left_top(), all.max));
    }

    fn header(&mut self, ui: &mut Ui) {
        ui.spacing_mut().item_spacing.x = 4.;
        let r = icon_button(ui, ' ', "Chats (Ctrl B)");
        let pane = Rect::from_center_size(r.rect.center(), vec2(17., 14.));
        ui.painter().rect_stroke(pane, 3, Stroke::new(1.4, TEXT), egui::StrokeKind::Middle);
        ui.painter().vline(pane.left() + 6., pane.y_range(), Stroke::new(1.4, TEXT));
        if !self.settings.sidebar && self.chats.iter().any(|c| Some(&c.id) != self.thread.as_ref() && self.unread.contains(&c.id)) {
            ui.painter().circle_filled(r.rect.right_top() + vec2(-6., 7.), 3.5, Color32::WHITE);
        }
        if r.clicked() {
            self.settings.sidebar ^= true;
            self.settings.save();
        }
        // which model
        let name = if self.page == Page::Library { "Library".into() } else if self.page == Page::Images { "Images".into() } else { self.model_label() };
        let g = ui.painter().layout_no_wrap(name.clone(), bold(15.), TEXT);
        let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 42., 34.), Sense::click());
        let t = hover(ui, &r);
        ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.08 * t));
        ui.painter().galley(pos2(rect.left() + 11., rect.center().y - g.size().y / 2.), g, TEXT);
        let end = pos2(rect.right() - 16., rect.center().y + 1.);
        if self.switching.is_some() {
            spinner(ui, end, 5., DIM);
        } else {
            ui.painter().text(end, Align2::CENTER_CENTER, icons::CHEVRON_DOWN, icon_font(9.), DIM);
        }
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, &name));
        let r = r.on_hover_text("Choose the model");
        menu(&r, 280., |ui| {
            for (id, label) in self.models.clone() {
                let (icon, about) = if id == "chat" { (icons::GLOBE, "Quick answers and the web") } else { (icons::TERMINAL, "Projects, files and commands") };
                if choice(ui, icon, &label, about, self.page == Page::Chat && self.model.as_ref() == Some(&id)) {
                    self.choose_model(&id);
                }
            }
            if choice(ui, icons::PICTURE, "Images", "FLUX.2, drawn on your PC", self.page == Page::Images) {
                self.choose_model("images");
            }
        });
        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
            // the open sidebar has its own
            if !self.settings.sidebar && icon_button(ui, icons::NEW, "New chat (Ctrl N)").clicked() {
                self.start_new();
            }
            // context use as a ring
            let (rect, r) = ui.allocate_exact_size(vec2(34., 34.), Sense::click());
            let t = hover(ui, &r);
            ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.09 * t.max(if self.stats_open { 1. } else { 0. })));
            ui.painter().circle_stroke(rect.center(), 8., Stroke::new(2.4, RAISED2));
            let part = self.usage.as_ref().map_or(0., |u| u.context as f32 / u.window.max(1) as f32).clamp(0., 1.);
            let part = ui.ctx().animate_value_with_time(egui::Id::unique("context ring"), part, 0.4);
            if part > 0.005 {
                let points: Vec<_> = (0..=40).map(|i| rect.center() + 8. * egui::Vec2::angled(std::f32::consts::TAU * (part * i as f32 / 40. - 0.25))).collect();
                ui.painter().line(points, Stroke::new(2.4, self.accent()));
            }
            r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Stats"));
            if r.on_hover_text(format!("Context {}% used. Click for stats.", (part * 100.).round())).clicked() {
                self.stats_open ^= true;
            }
            // only before the first message; a temporary chat keeps it, as its sign and its way out
            if self.page == Page::Chat && (self.temporary || self.is_blank() && !self.loading) && self.models.iter().any(|m| m.0 == "chat") {
                let on = self.temporary;
                let (tip, fill, color) = if on { ("Leave the temporary chat", TEXT, Color32::BLACK) } else { ("Temporary chat: nothing is saved", Color32::TRANSPARENT, TEXT) };
                if icon_button_in(ui, icons::HIDDEN, tip, 34., fill, color).clicked() {
                    if on { self.new_chat(None) } else { self.new_temporary() }
                }
            }
            if self.page == Page::Chat && self.pins.is_some() && let Some(thread) = self.thread.clone() {
                let on = self.settings.browser;
                let r = icon_button_in(ui, icons::GLOBE, if on { "Hide the browser" } else { "The AI's browser" }, 34., if on { RAISED } else { Color32::TRANSPARENT }, TEXT);
                if !on && (self.browser.busy(&thread) || self.surfing.contains_key(&thread)) {
                    ui.painter().circle_filled(r.rect.right_top() + vec2(-7., 8.), 3.5, self.accent());
                }
                if r.clicked() {
                    self.settings.browser ^= true;
                    if on { self.browser_away.insert(thread.clone()) } else { self.browser_away.remove(&thread) };
                }
            }
            if self.page == Page::Library {
                // nothing to choose here
            } else if self.page == Page::Images {
                let r = pill(ui, &format!("Shape: {}", self.shape), RAISED, TEXT).on_hover_text("Shape of the next picture");
                menu(&r, 220., |ui| {
                    for (shape, about) in [("square", "1024 × 1024"), ("portrait", "832 × 1216"), ("landscape", "1216 × 832")] {
                        if choice(ui, icons::PICTURE, &(shape[..1].to_uppercase() + &shape[1..]), about, self.shape == shape) {
                            self.shape = shape;
                        }
                    }
                });
            } else {
                let r = if self.full { pill(ui, "Full PC", WARN, Color32::BLACK) } else { pill(ui, "Folder", RAISED, TEXT) };
                let r = r.on_hover_text(if self.full { "Full PC: runs everything without asking" } else { "Folder: asks before leaving the chat's folder" });
                menu(&r, 300., |ui| {
                    if choice(ui, icons::FOLDER, "Folder", "Asks before leaving the chat's folder", !self.full) {
                        self.set_access(false);
                    }
                    if choice(ui, icons::PC, "Full PC", "Runs everything without asking", self.full) {
                        self.set_access(true);
                    }
                });
            }
            let room = ui.available_width() - 16.;
            if self.page == Page::Chat && room > 60. && !self.is_blank() {
                let (id, name) = (self.thread.clone().unwrap_or_default(), self.title.clone());
                let name = self.typed(&id, &name);
                let title = self.home.as_ref().map_or(name.clone(), |h| format!("{name}  ·  {}", h.name));
                let g = line(ui, &title, font(13.), DIM, room);
                let r = ui.max_rect();
                ui.painter().galley(pos2(r.left() + 8., r.center().y - g.size().y / 2.), g, DIM);
            }
        });
    }

    pub fn welcome(&mut self, ui: &mut Ui) {
        if self.temporary && self.page == Page::Chat {
            let all = ui.max_rect();
            let text = "Temporary chat. Nothing here is saved, and the memory is not read or added to. It ends half an hour after you leave it.";
            let g = ui.painter().layout(text.into(), font(13.), DIM, (all.width() - 60.).min(380.));
            ui.painter().galley(pos2(all.center().x - g.size().x / 2., all.top() + all.height() * 0.4 + 32.), g, DIM);
        }
        match &self.welcome {
            Some(w) => {
                if let Some(text) = w.show(ui) {
                    self.draft = text;
                    self.submit();
                }
            }
            // the PC may still be thinking some up
            None if self.ideas_asked.elapsed() > Duration::from_secs(30) => self.want_ideas(),
            None => ui.ctx().request_repaint_after(Duration::from_secs(31)),
        }
    }

    /// Said in the message box, which waits until the model is there. Pictures do not need it.
    pub fn loading_model(&self) -> Option<String> {
        self.switching.as_ref().filter(|_| self.page == Page::Chat).map(|name| format!("Loading {}…", self.label(name)))
    }

    /// Holding the stop button (or a right click) asks: pause or stop. True as long as this press has asked, so that letting go does nothing.
    fn hold_menu(&mut self, ui: &mut Ui, r: &egui::Response, paused: bool) -> bool {
        let (menu, since) = (r.id.with("hold"), r.id.with("since"));
        let (now, ctx) = (ui.input(|i| i.time), ui.ctx().clone());
        let start: Option<f64> = ctx.data(|d| d.get_temp(since));
        let asked = start.is_some_and(|s| now - s >= HOLD);
        if r.is_pointer_button_down_on() && ui.input(|i| i.pointer.primary_down()) {
            match start {
                None => {
                    ctx.data_mut(|d| d.insert_temp(since, now));
                }
                Some(_) if asked && !egui::Popup::is_id_open(&ctx, menu) => {
                    egui::Popup::open_id(&ctx, menu);
                }
                _ => {}
            }
            ctx.request_repaint_after(std::time::Duration::from_millis(50));
        } else {
            ctx.data_mut(|d| d.remove::<f64>(since));
        }
        if r.secondary_clicked() {
            egui::Popup::open_id(&ctx, menu);
        }
        let behavior = if start.is_some() { egui::PopupCloseBehavior::IgnoreClicks } else { egui::PopupCloseBehavior::CloseOnClick };
        egui::Popup::new(menu, ctx, r.rect, ui.layer_id()).open_memory(None).kind(egui::PopupKind::Menu).close_behavior(behavior).align(egui::RectAlign::TOP_END).width(150.).gap(8.).show(|ui| {
            ui.set_width(150.);
            ui.spacing_mut().item_spacing.y = 0.;
            let (icon, words) = if paused { (icons::PLAY, "Continue") } else { (icons::PAUSE, "Pause") };
            if row(ui, Some(icon), words, "", false, 34.).clicked() && let Some(id) = self.thread.clone() {
                self.pause(&id, !paused);
                ui.close();
            }
            if row(ui, Some(icons::STOP), "Stop", "", false, 34.).clicked() {
                self.stop();
                ui.close();
            }
        });
        asked
    }

    /// What is known to happen right now, in place of a playful word.
    pub fn doing(&self) -> Option<String> {
        if !self.asks.is_empty() {
            return Some("Waiting for you".into());
        }
        if self.is_paused() {
            return Some("Paused".into());
        }
        if let Some((_, line)) = self.reading.as_ref().filter(|r| self.thread.as_ref() == Some(&r.0)) {
            return Some(line.clone());
        }
        if self.compacting {
            return Some("Making room".into());
        }
        if let Some(why) = self.thread.as_ref().and_then(|t| self.model_waits.get(t)) {
            let words = match why.as_str() {
                "chat" => "Waiting for another chat",
                "picture" => "Waiting for a picture",
                _ => "Loading the model",
            };
            return Some(words.into());
        }
        if let Some(name) = &self.switching {
            return Some(format!("Loading {}", self.label(name)));
        }
        let Kind::Tool { icon, running: true, .. } = &self.entries.last()?.item.kind else { return None };
        let words = match *icon {
            icons::TERMINAL => "Running a command",
            icons::SEARCH => "Searching the web",
            icons::GLOBE => "Reading a page",
            icons::EDIT => "Changing files",
            _ => "Using a tool",
        };
        Some(words.into())
    }

    fn footer(&mut self, ui: &mut Ui) {
        ui.spacing_mut().item_spacing.y = 8.;
        if self.page != Page::Images && let Some(ask) = self.asks.first().cloned() {
            self.ask_card(ui, &ask);
        }
        if self.vault.boxed().is_some() {
            let accent = self.accent();
            egui::Frame::new().fill(RAISED).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(16).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.spacing_mut().item_spacing.y = 8.;
                self.vault.chat_box(ui, accent);
            });
        }
        self.reflex_card(ui);
        self.power_card(ui);
        self.update_card(ui);
        let words = if self.unreachable() && self.power.is_none() && !self.can_start() { "Reconnecting to your PC…".to_owned() } else { self.notice.clone() };
        if !words.is_empty() {
            let r = ui.add(egui::Label::new(RichText::new(words).size(13.).color(DIM)).sense(Sense::click()));
            if r.clicked() {
                self.notice.clear();
            }
        }
        if self.frozen && self.page != Page::Images {
            let name = self.home.as_ref().map_or("Its computer", |h| &h.name);
            let words = if self.home.as_ref().is_some_and(|h| h.online) {
                format!("{name} does not let other devices control its chats. You can read this one.")
            } else {
                format!("{name} is offline. This is the last saved state.")
            };
            egui::Frame::new().fill(RAISED).corner_radius(14).inner_margin(egui::Margin::symmetric(16, 14)).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.add(egui::Label::new(RichText::new(words).size(14.).color(DIM)).wrap());
            });
            return;
        }
        self.waiting_line(ui);
        if self.page == Page::Chat {
            self.quick_line(ui);
            self.more_line(ui);
        }
        let ideas = self.suggestions();
        if !ideas.is_empty() {
            self.command_list(ui, &ideas);
        }
        self.composer(ui, ideas.len());
    }

    fn command_list(&mut self, ui: &mut Ui, ideas: &[(&'static str, &'static str)]) {
        self.suggestion = self.suggestion.min(ideas.len() - 1);
        let moved = ui.input_mut(|i| i.consume_key(Modifiers::NONE, Key::ArrowDown) as i32 - i.consume_key(Modifiers::NONE, Key::ArrowUp) as i32);
        self.suggestion = (self.suggestion as i32 + moved).rem_euclid(ideas.len() as i32) as usize;
        let mut picked = None;
        egui::Frame::new().fill(RAISED).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(6).show(ui, |ui| {
            egui::ScrollArea::vertical().max_height(264.).show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 0.;
                for (n, (name, about)) in ideas.iter().enumerate() {
                    let r = row(ui, None, &format!("/{name}"), about, n == self.suggestion, 34.);
                    if moved != 0 && n == self.suggestion {
                        r.scroll_to_me(None);
                    }
                    if r.clicked() {
                        picked = Some(*name);
                    }
                }
            });
        });
        let enter = ui.input_mut(|i| i.consume_key(Modifiers::NONE, Key::Enter) || i.consume_key(Modifiers::NONE, Key::Tab));
        if let Some(name) = picked.or_else(|| enter.then(|| ideas[self.suggestion].0)) {
            self.suggestion = 0;
            if name == "rename" {
                self.draft = "/rename ".into();
                ui.data_mut(|d| d.insert_temp(draft_id().with("end"), true));
            } else {
                self.run_command(&format!("/{name}"));
            }
            self.focus_draft = true;
        }
    }

    /// Whether the message box shows a suggestion: after a few seconds in the empty box. Tab takes it.
    fn ghost(&mut self, ui: &Ui, writing: bool) -> bool {
        if !writing || !self.draft.is_empty() || self.working || self.page != Page::Chat || !self.attachments.is_empty() || self.loading_model().is_some() {
            self.hint_from = None;
            return false;
        }
        let wait = Duration::from_secs(4);
        let Some(from) = self.hint_from else {
            self.hint_from = Some(Instant::now());
            if self.hint.is_empty() && let Some(thread) = &self.thread {
                self.send(serde_json::json!({"op": "suggest", "threadId": thread}));
            }
            ui.ctx().request_repaint_after(wait);
            return false;
        };
        if self.hint.is_empty() || from.elapsed() < wait {
            ui.ctx().request_repaint_after(wait.saturating_sub(from.elapsed()).max(Duration::from_millis(50)));
            return false;
        }
        if ui.input_mut(|i| i.consume_key(Modifiers::NONE, Key::Tab)) {
            self.draft = self.hint.clone();
            ui.data_mut(|d| d.insert_temp(draft_id().with("end"), true));
            return false;
        }
        true
    }

    /// Messages that were written while the AI works.
    fn waiting_line(&mut self, ui: &mut Ui) {
        let Some((id, (held, items))) = self.thread.clone().filter(|_| self.page == Page::Chat).and_then(|t| self.queued.get(&t).cloned().map(|q| (t, q))) else { return };
        let mut act = None;
        egui::Frame::new().fill(RAISED).corner_radius(14).inner_margin(egui::Margin::symmetric(8, 4)).show(ui, |ui| {
            ui.spacing_mut().item_spacing.y = 0.;
            if held {
                ui.add_space(4.);
                ui.label(RichText::new("  On hold, because the reply was stopped").font(font(12.)).color(DIM));
            }
            egui::ScrollArea::vertical().id_salt("waiting").max_height(176.).show(ui, |ui| {
                for q in &items {
                    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 44.), Sense::hover());
                    let p = ui.painter();
                    p.text(pos2(rect.left() + 14., rect.center().y), Align2::CENTER_CENTER, if q.joins { icons::JOIN } else { icons::CLOCK }, icon_font(13.), DIM);
                    let room = rect.width() - if q.joins { 40. } else { 146. };
                    let words = line(ui, if q.text.is_empty() { "Files" } else { &q.text }, font(14.), TEXT, room);
                    ui.painter().galley(pos2(rect.left() + 32., rect.top() + 5.), words, TEXT);
                    let note = if q.joins { "The AI reads it at its next step" } else { "Queued, sent when the reply is done" };
                    ui.painter().text(pos2(rect.left() + 32., rect.top() + 25.), Align2::LEFT_TOP, note, font(12.), DIM);
                    if q.joins {
                        continue;
                    }
                    let mut end = ui.new_child(UiBuilder::new().id_salt(&q.id).max_rect(rect).layout(Layout::right_to_left(Align::Center)));
                    end.spacing_mut().item_spacing.x = 2.;
                    if icon_button_in(&mut end, icons::CLOSE, "Cancel", 30., Color32::TRANSPARENT, DIM).clicked() {
                        act = Some((q.clone(), "drop", false));
                    }
                    if q.extra == 0 && icon_button_in(&mut end, icons::EDIT, "Edit", 30., Color32::TRANSPARENT, DIM).clicked() {
                        act = Some((q.clone(), "drop", true));
                    }
                    if icon_button_in(&mut end, icons::UP, if self.working { "Add to the reply now" } else { "Send now" }, 30., Color32::TRANSPARENT, DIM).clicked() {
                        act = Some((q.clone(), "now", false));
                    }
                }
            });
        });
        if let Some((q, what, back)) = act {
            self.send(serde_json::json!({"op": "queue", "threadId": id, "id": q.id, "do": what}));
            if back {
                self.draft = if self.draft.trim().is_empty() { q.text } else { format!("{}\n\n{}", q.text, self.draft) };
                self.focus_draft = true;
            }
        }
    }

    fn composer(&mut self, ui: &mut Ui, suggestions: usize) {
        let writing = ui.memory(|m| m.has_focus(draft_id()));
        // Enter sends, Shift and Enter starts a new line
        let send_key = writing && self.speech.is_none() && suggestions == 0 && ui.input_mut(|i| i.consume_key(Modifiers::NONE, Key::Enter));
        let now_key = writing && self.working && self.speech.is_none() && suggestions == 0 && ui.input_mut(|i| i.consume_key(Modifiers::CTRL, Key::Enter));
        let glow = ui.ctx().animate_bool_with_time(egui::Id::unique("writing"), writing, 0.18);
        let accent = self.accent();
        egui::Frame::new().fill(RAISED).corner_radius(14).stroke(Stroke::new(1., LINE.lerp_to_gamma(Color32::from_gray(0x55), glow))).inner_margin(8).show(ui, |ui| {
            ui.spacing_mut().item_spacing.y = 6.;
            if self.speech.is_some() {
                self.listening(ui);
                return;
            }
            if let Some(e) = &self.editing {
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 26.), Sense::hover());
                ui.painter().text(pos2(rect.left() + 17., rect.center().y), Align2::CENTER_CENTER, icons::EDIT, icon_font(12.), DIM);
                ui.painter().text(pos2(rect.left() + 32., rect.center().y), Align2::LEFT_CENTER, "Changing a sent message", font(13.), DIM);
                let sent = e.sent;
                let mut end = ui.new_child(UiBuilder::new().id_salt("end edit").max_rect(rect).layout(Layout::right_to_left(Align::Center)));
                if sent {
                    let (spot, _) = end.allocate_exact_size(vec2(26., 26.), Sense::hover());
                    spinner(&end, spot.center(), 6., DIM);
                } else if icon_button_in(&mut end, icons::CLOSE, "Cancel (Esc)", 26., Color32::TRANSPARENT, DIM).clicked() {
                    self.end_edit();
                    self.focus_draft = true;
                }
            }
            if !self.attachments.is_empty() {
                self.attachment_chips(ui);
            }
            egui::ScrollArea::vertical().id_salt("draft scroll").max_height(200.).show(ui, |ui| {
                let loading = self.loading_model();
                if loading.is_some() {
                    ui.multiply_opacity(0.55); // the box waits for the model; what is typed stays
                }
                let ghost = self.ghost(ui, writing).then(|| format!("{}   Tab", self.hint));
                let hint = loading.as_deref().or(ghost.as_deref()).unwrap_or(if self.page == Page::Images { "Describe a picture" } else { "Ask anything, or type / for commands" });
                let edit = egui::TextEdit::multiline(&mut self.draft)
                    .id(draft_id())
                    .hint_text(RichText::new(hint).color(DIM))
                    .font(font(15.))
                    .frame(egui::Frame::NONE.inner_margin(egui::Margin::symmetric(8, 5)))
                    .desired_rows(1)
                    .lock_focus(ghost.is_some()) // Tab stays here while it takes the suggestion
                    .desired_width(f32::INFINITY);
                let mut out = edit.show(ui);
                if let Some((draft, at)) = self.pastes.mend(&self.draft) {
                    self.draft = draft;
                    out.state.cursor.set_char_range(Some(egui::text::CCursorRange::one(egui::text::CCursor::new(at))));
                    out.state.clone().store(ui.ctx(), draft_id());
                    ui.ctx().request_repaint();
                } else {
                    let paint = ui.painter().with_clip_rect(out.text_clip_rect.expand(4.));
                    for (from, to) in self.pastes.places(&self.draft) {
                        let place = |n| out.galley.pos_from_cursor(egui::text::CCursor::new(n)).translate(out.galley_pos.to_vec2());
                        let (a, b) = (place(from), place(to));
                        if a.top() == b.top() {
                            paint.rect_filled(Rect::from_min_max(a.left_top() - vec2(4., 1.), b.right_bottom() + vec2(4., 1.)), 6, tint(Color32::WHITE, 0.12));
                        }
                    }
                }
                self.check_spelling(ui, &mut out);
                if ui.data_mut(|d| d.remove_temp::<bool>(draft_id().with("end"))).is_some() {
                    let end = egui::text::CCursor::new(self.draft.chars().count());
                    out.state.cursor.set_char_range(Some(egui::text::CCursorRange::one(end)));
                    let last = out.galley.pos_from_cursor(end).translate(out.galley_pos.to_vec2());
                    out.state.store(ui.ctx(), draft_id());
                    ui.scroll_to_rect(last.expand(5.), None); // what was said last is in view
                }
                if std::mem::take(&mut self.focus_draft) {
                    ui.memory_mut(|m| m.request_focus(draft_id()));
                }
            });
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 6.;
                let add = plus_button(ui, "Attach");
                menu(&add, 210., |ui| {
                    if row(ui, Some(icons::PICTURE), "Photos", "", false, 36.).clicked() {
                        self.pick_files(true);
                        ui.close();
                    }
                    if row(ui, Some(icons::DOCUMENT), "Files", "", false, 36.).clicked() {
                        self.pick_files(false);
                        ui.close();
                    }
                    if row(ui, Some(icons::LIBRARY), "Library", "", false, 36.).clicked() {
                        self.open_library(true);
                        ui.close();
                    }
                    if self.page == Page::Chat {
                        if row(ui, Some(icons::SEARCH), "Deep research", "", self.more.research, 36.).clicked() {
                            self.more.research ^= true;
                            self.focus_draft = true;
                            ui.close();
                        }
                        if row(ui, Some(icons::WRENCH), "Skills", "", false, 36.).clicked() {
                            self.show_more(Sheet::Skills);
                            ui.close();
                        }
                        if row(ui, Some(icons::GLOBE), "MCP servers", "", false, 36.).clicked() {
                            self.show_more(Sheet::Apps);
                            ui.close();
                        }
                    }
                });
                if self.page != Page::Images && !self.cwd.is_empty() && self.model.as_deref() != Some("chat") {
                    let g = line(ui, crate::model::last_part(&self.cwd), font(13.), DIM, (ui.available_width() - 170.).max(20.));
                    let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 40., 30.), Sense::click());
                    ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.07 * hover(ui, &r)));
                    ui.painter().text(pos2(rect.left() + 17., rect.center().y), Align2::CENTER_CENTER, icons::FOLDER, icon_font(14.), DIM);
                    ui.painter().galley(pos2(rect.left() + 31., rect.center().y - g.size().y / 2.), g, DIM);
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Project folder"));
                    let r = r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text(&self.cwd);
                    menu(&r, 250., |ui| {
                        if self.folder_is_here() && row(ui, Some(icons::FOLDER_OPEN), "Open in File Explorer", "", false, 36.).clicked() {
                            self.show_folder(&self.cwd.clone());
                            ui.close();
                        }
                        if row(ui, Some(icons::FOLDER), "New chat in another folder", "", false, 36.).clicked() {
                            self.choose_folder();
                            ui.close();
                        }
                    });
                }
                if self.page == Page::Chat && let Some(now) = self.thinking().map(str::to_owned) {
                    let name = THINK.iter().find(|t| t.0 == now).map_or("Quick", |t| t.1);
                    let g = ui.painter().layout_no_wrap(name.to_owned(), font(13.), DIM);
                    let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 36., 30.), Sense::click());
                    ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.07 * hover(ui, &r)));
                    ui.painter().galley(pos2(rect.left() + 10., rect.center().y - g.size().y / 2.), g, DIM);
                    ui.painter().text(pos2(rect.right() - 13., rect.center().y + 1.), Align2::CENTER_CENTER, icons::CHEVRON_DOWN, icon_font(8.), DIM);
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, format!("Thinking: {name}")));
                    let r = r.on_hover_text("How long it thinks before it answers");
                    menu(&r, 280., |ui| {
                        for (id, name, about) in THINK {
                            let icon = match id {
                                "instant" => icons::PLAY,
                                "quick" => icons::CHAT,
                                _ => icons::BULB,
                            };
                            if choice(ui, icon, name, about, now == id) {
                                self.choose_think(id);
                                self.focus_draft = true;
                            }
                        }
                    });
                }
                if let Some(m) = self.spell.mended.as_ref().filter(|m| m.at.elapsed() < Duration::from_secs(7) && crate::spell::at(&self.draft, m.from, m.from + m.new.chars().count()) == m.new) {
                    let g = line(ui, &format!("{}  →  {}", m.old, m.new), font(13.), DIM, 180.);
                    let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 58., 30.), Sense::click());
                    ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.07 * hover(ui, &r)));
                    let x = rect.left() + 8. + g.size().x + 10.;
                    ui.painter().galley(pos2(rect.left() + 8., rect.center().y - g.size().y / 2.), g, DIM);
                    ui.painter().text(pos2(x, rect.center().y), Align2::LEFT_CENTER, "Undo", font(13.), TEXT);
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Undo the correction"));
                    ui.ctx().request_repaint_after(Duration::from_secs(7).saturating_sub(m.at.elapsed()));
                    if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Go back to what you typed").clicked() && let Some(m) = self.spell.mended.take() {
                        self.draft = crate::spell::replace(&self.draft, m.from, m.from + m.new.chars().count(), &m.old);
                        self.spell.left.push(m.old); // it was meant that way
                        self.focus_draft = true;
                    }
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let filled = !self.draft.trim().is_empty() || !self.attachments.is_empty();
                    let stoppable = self.working && self.page != Page::Images && !filled;
                    let loading = !stoppable && self.loading_model().is_some();
                    let talk = !filled && !stoppable && !loading && self.page == Page::Chat; // an empty box offers to talk instead
                    let ready = stoppable || (filled && !loading);
                    let t = ui.ctx().animate_bool_with_time(egui::Id::unique("ready"), ready, 0.15);
                    let fill = RAISED2.lerp_to_gamma(accent, t);
                    let paused = stoppable && self.is_paused();
                    let (act, tip) = if paused { (Act::Play, "Continue. Hold it for more") } else if stoppable { (Act::Stop, "Stop (Esc). Hold it to pause") } else if talk { (Act::Talk, "Talk hands-free: it listens, answers aloud and listens again") } else if self.working && self.page != Page::Images { (Act::Send, "Add to the reply (Enter): the AI takes it into what it is doing. Ctrl+Enter keeps it until the reply is done.") } else { (Act::Send, "Send (Enter)") };
                    let dark = DIM.lerp_to_gamma(Color32::BLACK, t);
                    let r = if loading { icon_button_in(ui, ' ', "Loading the model", 34., Color32::TRANSPARENT, dark) } else { round_button(ui, act, tip, fill, if talk { TEXT.lerp_to_gamma(Color32::BLACK, t) } else { dark }) };
                    if loading {
                        spinner(ui, r.rect.center(), 9., DIM);
                    }
                    let asked = stoppable && self.hold_menu(ui, &r, paused);
                    #[cfg(test)]
                    ui.ctx().data_mut(|d| d.insert_temp(egui::Id::unique("send-place"), r.rect.center()));
                    if r.clicked() && talk {
                        self.start_talk();
                    }
                    if (r.clicked() || send_key) && ready {
                        if stoppable && !send_key {
                            if asked {
                            } else if let Some(id) = self.thread.clone().filter(|_| paused) {
                                self.pause(&id, false)
                            } else {
                                self.stop()
                            }
                        } else if filled {
                            self.submit()
                        }
                        self.focus_draft = true;
                    }
                    if now_key && filled && ready && self.editing.is_none() {
                        self.submit_when(true);
                        self.focus_draft = true;
                    }
                    if icon_button(ui, icons::MIC, "Talk").clicked() {
                        self.talk();
                    }
                    if self.page != Page::Images && icon_button(ui, icons::POINTER, "Reflex: say \"open Firefox and scroll down\" and it happens while you speak").clicked() {
                        self.start_reflex();
                    }
                });
            });
        });
    }

    /// Marks misspelled words, corrects the one that was just finished, and offers others on a right click.
    fn check_spelling(&mut self, ui: &mut Ui, out: &mut egui::text_edit::TextEditOutput) {
        if !self.settings.spelling {
            return;
        }
        let fresh = self.spell.look(&self.draft);
        let cursor = out.cursor_range.map(|c| c.primary.index.0);
        let mut put = None;
        if fresh && let Some(at) = cursor && let Some(s) = self.spell.just_typed(&self.draft, at) {
            put = Some((s.clone(), s.better[0].clone()));
            self.spell.mended = Some(crate::spell::Mended { from: s.from, old: s.word, new: s.better[0].clone(), at: Instant::now() });
        }
        let place = |n: usize| out.galley.pos_from_cursor(egui::text::CCursor::new(n)).translate(out.galley_pos.to_vec2());
        let paint = ui.painter().with_clip_rect(out.text_clip_rect.expand(3.));
        for s in &self.spell.slips {
            if Some(s.to) == cursor || crate::spell::at(&self.draft, s.from, s.to) != s.word {
                continue; // still being typed
            }
            let (a, b) = (place(s.from), place(s.to));
            if a.top() == b.top() {
                let y = a.bottom() - 1.;
                let points = (0..=((b.left() - a.left()) / 2.) as usize).map(|n| pos2(a.left() + 2. * n as f32, y + if n % 2 == 0 { 0. } else { 1.6 })).collect::<Vec<_>>();
                paint.line(points, Stroke::new(1.1, WARN));
            }
        }
        let r = &out.response.response;
        if r.secondary_clicked() && let Some(p) = r.interact_pointer_pos() {
            let n = out.galley.cursor_from_pos(p - out.galley_pos).index.0;
            self.spell.menu = self.spell.slips.iter().find(|s| (s.from..=s.to).contains(&n)).cloned();
            if self.spell.menu.is_some() {
                egui::Popup::open_id(ui.ctx(), draft_id().with("words"));
            }
        }
        if let Some(s) = self.spell.menu.clone() {
            egui::Popup::new(draft_id().with("words"), ui.ctx().clone(), place(s.from), ui.layer_id()).open_memory(None).kind(egui::PopupKind::Menu).width(200.).show(|ui| {
                ui.set_width(200.);
                ui.spacing_mut().item_spacing.y = 0.;
                for b in &s.better {
                    if row(ui, None, b, "", false, 32.).clicked() {
                        put = Some((s.clone(), b.clone()));
                        ui.close();
                    }
                }
                if row(ui, None, "Leave it", "", false, 32.).clicked() {
                    self.spell.left.push(s.word.clone());
                    self.spell.slips.retain(|o| o.word != s.word);
                    ui.close();
                }
            });
        }
        if let Some((s, new)) = put && crate::spell::at(&self.draft, s.from, s.to) == s.word {
            self.draft = crate::spell::replace(&self.draft, s.from, s.to, &new);
            if let Some(at) = cursor {
                let moved = if at >= s.to { (at + new.chars().count()).saturating_sub(s.to - s.from) } else { at };
                out.state.cursor.set_char_range(Some(egui::text::CCursorRange::one(egui::text::CCursor::new(moved))));
                out.state.clone().store(ui.ctx(), draft_id());
            }
            ui.ctx().request_repaint();
        }
    }

    /// The message box while it listens: the words so far, how loud it is, the time, and cancel or done.
    fn listening(&mut self, ui: &mut Ui) {
        let accent = self.accent();
        let Some(s) = &self.speech else { return };
        let (words, levels, finishing) = (s.text(), s.levels(), s.finishing);
        let time = format!("{}:{:02}", s.seconds() / 60, s.seconds() % 60);
        let t = ease((s.age() / 0.25).min(1.));
        ui.multiply_opacity(t);
        ui.set_width(ui.available_width());
        egui::ScrollArea::vertical().id_salt("heard").max_height(150.).stick_to_bottom(true).show(ui, |ui| {
            ui.set_width(ui.available_width());
            egui::Frame::NONE.inner_margin(egui::Margin::symmetric(8, 5)).show(ui, |ui| {
                let (words, color) = if words.is_empty() { ("Listening…".to_owned(), DIM) } else { (words, TEXT) };
                ui.add(egui::Label::new(RichText::new(words).font(font(15.)).color(color)).wrap());
            });
        });
        let (mut cancel, mut finish) = (false, false);
        ui.horizontal(|ui| {
            cancel = icon_button(ui, icons::CLOSE, "Cancel (Esc)").clicked();
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if finishing {
                    let (rect, _) = ui.allocate_exact_size(vec2(34., 34.), Sense::hover());
                    spinner(ui, rect.center(), 8., TEXT);
                } else {
                    finish = icon_button_in(ui, icons::CHECK, "Done (Enter)", 34., accent, Color32::BLACK).clicked();
                }
                ui.label(RichText::new(time).font(font(13.5)).color(DIM));
                ui.add_space(4.);
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 34.), Sense::hover());
                let step = rect.width() / crate::speech::BARS as f32;
                for n in 0..crate::speech::BARS {
                    // the newest sound comes in on the right
                    let loud = (n + levels.len()).checked_sub(crate::speech::BARS).map_or(0., |i| levels[i]);
                    let size = vec2((step * 0.5).clamp(1.5, 4.), 3. + 25. * loud);
                    let bar = Rect::from_center_size(pos2(rect.left() + step * (n as f32 + 0.5), rect.center().y), size);
                    ui.painter().rect_filled(bar, 2, tint(accent, if finishing { 0.25 } else { 0.3 + 0.7 * loud }));
                }
            });
        });
        finish |= !finishing && self.panel.is_none() && ui.input_mut(|i| i.consume_key(Modifiers::NONE, Key::Enter));
        if cancel {
            self.speech = None;
            self.focus_draft = true;
        } else if finish {
            self.talk();
        }
        ui.ctx().request_repaint_after(Duration::from_millis(33));
    }

    /// Nothing answers for a while, and this is the PC that Onyx runs on.
    fn can_start(&self) -> bool {
        self.lost_for(4.) && crate::net::is_here()
    }

    /// In place of "Reconnecting": Onyx is off, with a button that starts it.
    fn power_card(&mut self, ui: &mut Ui) {
        let (state, problem) = match &self.power {
            Some((state, problem)) => (state.clone(), problem.clone()),
            None if self.can_start() => ("off".to_owned(), String::new()),
            None => return,
        };
        let (title, words) = match state.as_str() {
            "starting" => ("Starting Onyx…", "Loading the model."),
            "closing" if self.restarting => ("Restarting…", "The open chats are being kept."),
            "waiting" if self.restarting => ("Restarts when the chats are done", "Nothing is cut off."),
            "closing" => ("Shutting down…", "The open chats are being kept."),
            "waiting" => ("Shuts down when the chats are done", "Nothing is cut off."),
            _ => ("Onyx is off", "Your PC has its memory and graphics card for itself."),
        };
        let percent = self.power_percent.filter(|_| state == "starting");
        let title = percent.map_or(title.to_owned(), |p| format!("{title} {p}%"));
        egui::Frame::new().fill(RAISED).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(16).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.horizontal(|ui| {
                if state != "off" {
                    let (rect, _) = ui.allocate_exact_size(vec2(24., 24.), Sense::hover());
                    spinner(ui, rect.center(), 8., TEXT);
                }
                ui.vertical(|ui| {
                    ui.label(RichText::new(title).font(bold(15.)));
                    ui.label(RichText::new(if problem.is_empty() { words } else { &problem }).size(13.).color(DIM));
                });
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    if state == "off" && button(ui, "Start Onyx", self.accent(), Color32::BLACK, None).clicked() {
                        self.power = Some(("starting".into(), String::new()));
                        self.power_percent = None;
                        self.net.set_power(true, "now", false);
                    }
                    if state == "off" && !problem.is_empty() && crate::net::is_here() && button(ui, "Choose another model", RAISED2, TEXT, None).clicked()
                        && let Err(problem) = crate::host::show_here()
                    {
                        self.notice = problem;
                    }
                    if state == "starting" && button(ui, "Cancel", RAISED2, TEXT, None).clicked() {
                        self.net.set_power(false, "now", false);
                    }
                });
            });
            if let Some(p) = percent {
                ui.add_space(8.);
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 5.), Sense::hover());
                let done = ui.ctx().animate_value_with_time(egui::Id::unique("start-bar"), p as f32 / 100., 0.9);
                ui.painter().rect_filled(rect, 2.5, RAISED2);
                ui.painter().rect_filled(Rect::from_min_size(rect.min, vec2(rect.width() * done, rect.height())), 2.5, self.accent());
            }
        });
    }

    /// A newer Onyx, with a button that installs it.
    pub fn update_card(&mut self, ui: &mut Ui) {
        let Some(release) = self.release.clone() else { return };
        let words = match &self.updating {
            None if release.server => format!("Onyx on this PC is still version {}. Your chats and models stay.", release.have),
            None => format!("You have {}. The app opens again by itself.", release.have),
            Some(Ok(p)) if *p < 1. => format!("Downloading… {}%", (p * 100.) as u8),
            Some(Ok(_)) if release.server => "Installing. A window shows how far it is.".to_owned(),
            Some(Ok(_)) => "Installing. The app opens again by itself.".to_owned(),
            Some(Err(problem)) => problem.clone(),
        };
        let idle = !matches!(self.updating, Some(Ok(_)));
        egui::Frame::new().fill(RAISED).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(16).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(RichText::new(format!("Onyx {} is here", release.version)).font(bold(15.)));
            ui.label(RichText::new(words).size(13.).color(DIM));
            if idle {
                ui.add_space(4.);
                ui.horizontal(|ui| {
                    if button(ui, "Update", self.accent(), Color32::BLACK, None).clicked() {
                        self.updating = Some(Ok(0.));
                        self.net.update(release);
                    }
                    if button(ui, "Later", RAISED2, TEXT, None).clicked() {
                        (self.release, self.updating) = (None, None);
                    }
                });
            }
        });
    }

    /// A step of Reflex that only a Yes starts.
    pub fn reflex_card(&mut self, ui: &mut Ui) {
        let Some((session, words)) = self.reflex_ask.clone() else { return };
        egui::Frame::new().fill(RAISED).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(16).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(RichText::new(words).font(bold(15.)));
            ui.horizontal(|ui| {
                let half = (ui.available_width() - 8.) / 2.;
                let no = button(ui, "No", RAISED2, TEXT, Some(half)).clicked();
                let yes = button(ui, "Yes", self.accent(), Color32::BLACK, Some(half)).clicked();
                if yes || no {
                    self.net.host.confirm(&session, yes);
                    self.reflex_ask = None;
                }
            });
        });
    }

    fn attachment_chips(&mut self, ui: &mut Ui) {
        let mut remove = None;
        ui.horizontal_wrapped(|ui| {
            for (n, a) in self.attachments.iter().enumerate() {
                if let Some(look) = &a.look {
                    let (rect, r) = ui.allocate_exact_size(vec2(48., 48.), Sense::click());
                    let (w, h) = (look.resolution_vec2().x, look.resolution_vec2().y);
                    let cut = vec2((1. - h / w).max(0.) / 2., (1. - w / h).max(0.) / 2.); // the middle of it, as a square
                    let part = Rect::from_min_max(pos2(cut.x, cut.y), pos2(1. - cut.x, 1. - cut.y));
                    egui::Image::new(look).uv(part).corner_radius(10).paint_at(ui, rect);
                    if a.kind.is_none() {
                        ui.painter().rect_filled(rect, 10., Color32::from_black_alpha(110));
                        spinner(ui, rect.center(), 8., Color32::WHITE);
                    }
                    let close = rect.right_top() + vec2(-10., 10.);
                    ui.painter().circle_filled(close, 8., Color32::from_black_alpha(if r.hovered() { 220 } else { 160 }));
                    ui.painter().text(close, Align2::CENTER_CENTER, icons::CLOSE, icon_font(7.5), Color32::WHITE);
                    if r.on_hover_text("Remove").clicked() {
                        remove = Some(n);
                    }
                    continue;
                }
                let name = if a.label.is_empty() { "Picture" } else { &a.label };
                let g = line(ui, name, font(13.), TEXT, 190.);
                let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 60., 32.), Sense::click());
                ui.painter().rect_filled(rect, ROUND, RAISED2);
                let start = pos2(rect.left() + 17., rect.center().y);
                if a.kind.is_none() { spinner(ui, start, 6., TEXT) } else {
                    let icon = if matches!(a.kind, Some(crate::app::Attached::Library(_))) { icons::LIBRARY } else if a.label.is_empty() { icons::PICTURE } else { icons::DOCUMENT };
                    ui.painter().text(start, Align2::CENTER_CENTER, icon, icon_font(14.), TEXT);
                }
                ui.painter().galley(pos2(rect.left() + 32., rect.center().y - g.size().y / 2.), g, TEXT);
                ui.painter().text(pos2(rect.right() - 14., rect.center().y), Align2::CENTER_CENTER, icons::CLOSE, icon_font(9.), if r.hovered() { TEXT } else { DIM });
                if r.on_hover_text("Remove").clicked() {
                    remove = Some(n);
                }
            }
        });
        if let Some(n) = remove {
            self.send_ready = None;
            self.attachments.remove(n);
        }
    }

    /// The card that drops down when a chat needs a yes and something else is in front of it: another chat, a list, the pictures.
    pub fn drop_card(&mut self, ctx: &egui::Context) {
        let behind = self.panel.is_some() || self.page != Page::Chat;
        let next = self.open_asks.iter().find(|a| !self.laid_by.contains(&a.key) && (behind || self.thread.as_ref() != Some(&a.thread)) && (self.thread.as_ref() == Some(&a.thread) || self.chats.iter().any(|c| c.id == a.thread)));
        let Some(ask) = next.cloned() else { return };
        let name = self.chats.iter().find(|c| c.id == ask.thread).map_or(self.title.clone(), |c| c.name.clone());
        let t = ctx.animate_bool_with_time_and_easing(egui::Id::unique(("drop", &ask.key)), true, 0.3, ease);
        let whole = !ask.question && !ask.file_change && ask.what.len() + ask.notes.iter().map(String::len).sum::<usize>() <= 300;
        let (mut answer, mut see, mut later) = (None, false, false);
        egui::Area::new(egui::Id::unique("drop")).anchor(Align2::CENTER_TOP, vec2(0., crate::frame::BAR + 12. - 60. * (1. - t))).order(egui::Order::Tooltip).show(ctx, |ui| {
            egui::Frame::new().fill(Color32::from_rgb(0x1C, 0x1C, 0x1E)).corner_radius(16).stroke(Stroke::new(1., LINE)).inner_margin(16).show(ui, |ui| {
                ui.multiply_opacity(t);
                ui.set_width(400.);
                ui.spacing_mut().item_spacing.y = 7.;
                ui.horizontal(|ui| {
                    let (dot, _) = ui.allocate_exact_size(vec2(8., 14.), Sense::hover());
                    ui.painter().circle_filled(dot.center(), 3.5, Color32::from_rgb(0xFF, 0x9F, 0x0A));
                    ui.add(egui::Label::new(RichText::new(name).size(12.5).color(DIM)).truncate());
                });
                ui.label(RichText::new(if ask.question { "Has a question" } else { ask.headline }).font(bold(15.)));
                let words = if whole { ask.what.clone() } else { ask.brief.chars().take(160).collect() };
                ui.add(egui::Label::new(RichText::new(words).font(if ask.question { font(14.) } else { mono(12.5) }).color(DIM)).wrap());
                if whole {
                    for note in &ask.notes {
                        ui.add(egui::Label::new(RichText::new(note).size(12.5).color(DIM)).wrap());
                    }
                }
                ui.horizontal(|ui| {
                    let half = (ui.available_width() - 8.) / 2.;
                    if whole {
                        if button(ui, "Deny", RAISED2, TEXT, Some(half)).clicked() {
                            answer = Some(false);
                        }
                        if button(ui, "Approve once", self.accent(), Color32::BLACK, Some(half)).clicked() {
                            answer = Some(true);
                        }
                    } else {
                        later = button(ui, "Later", RAISED2, TEXT, Some(half)).clicked();
                        see = button(ui, if ask.question { "Answer" } else { "Look at it" }, self.accent(), Color32::BLACK, Some(half)).clicked();
                    }
                });
            });
        });
        if let Some(yes) = answer {
            self.answer(&ask.key, yes, "");
        }
        if later {
            self.laid_by.insert(ask.key.clone());
        }
        if see {
            (self.panel, self.page) = (None, Page::Chat);
            if self.thread.as_ref() != Some(&ask.thread) {
                self.open(&ask.thread);
            }
        }
    }

    pub fn ask_card(&mut self, ui: &mut Ui, ask: &Ask) {
        let first = ui.scope_id().with(("ask", &ask.key));
        let t = ui.ctx().animate_bool_with_time_and_easing(first, true, 0.22, ease);
        egui::Frame::new().fill(RAISED).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(16).show(ui, |ui| {
            ui.multiply_opacity(t);
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing.y = 8.;
            if ask.question {
                return self.question_card(ui, ask);
            }
            ui.horizontal(|ui| {
                ui.label(RichText::new(ask.headline).font(bold(15.)));
                if self.asks.len() > 1 {
                    ui.label(RichText::new(format!("{} more", self.asks.len() - 1)).size(12.5).color(DIM));
                }
            });
            egui::ScrollArea::vertical().id_salt(&ask.key).max_height(200.).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.add(egui::Label::new(RichText::new(&ask.what).font(mono(13.))).wrap().selectable(true));
                if ask.file_change && let Some(e) = self.entries.iter().rev().find(|e| e.item.id == ask.item) && let Kind::Tool { detail, .. } = &e.item.kind {
                    ui.add(egui::Label::new(RichText::new(detail).font(mono(12.))).wrap());
                }
                for note in &ask.notes {
                    ui.add(egui::Label::new(RichText::new(note).size(12.5).color(DIM)).wrap());
                }
            });
            ui.horizontal(|ui| {
                let half = (ui.available_width() - 8.) / 2.;
                if button(ui, "Deny", RAISED2, TEXT, Some(half)).clicked() {
                    self.answer(&ask.key, false, "");
                }
                if button(ui, "Approve once", self.accent(), Color32::BLACK, Some(half)).clicked() {
                    self.answer(&ask.key, true, "");
                }
            });
        });
    }

    pub fn sign_in(&mut self, ui: &mut Ui) {
        let all = ui.max_rect();
        let Phase::SignIn { setup } = self.phase else {
            let accent = self.accent();
            self.orb.show(ui, all.center() - vec2(0., 40.), 190., accent, None, 0.);
            if self.unreachable() {
                let new = crate::net::address().is_empty();
                let words = if new { "Enter the address that the setup page shows on the computer with Onyx." } else { "Looking for your PC. Is it on, and is Tailscale connected?" };
                ui.painter().text(all.center() + vec2(0., 78.), Align2::CENTER_CENTER, words, font(14.), DIM);
                let mut area = ui.new_child(UiBuilder::new().max_rect(Rect::from_center_size(all.center() + vec2(0., 160.), vec2(320., 110.))).layout(Layout::top_down(Align::Center)));
                self.ask_address(&mut area, new);
            }
            return;
        };
        let mut area = ui.new_child(UiBuilder::new().max_rect(Rect::from_center_size(all.center(), vec2(320., 330.))).layout(Layout::top_down(Align::Center)));
        let ui = &mut area;
        ui.spacing_mut().item_spacing.y = 12.;
        ui.label(RichText::new("Onyx").font(bold(32.)));
        ui.label(RichText::new(if setup { "Enter the setup code from your PC and choose a passcode." } else { "Enter your passcode to see your chats." }).color(DIM).size(14.));
        ui.add_space(8.);
        let field = |text, hint: &str| egui::TextEdit::singleline(text).hint_text(RichText::new(hint).color(DIM)).font(font(15.)).background_color(RAISED).margin(vec2(14., 11.)).desired_width(320.);
        if setup {
            ui.add(field(&mut self.code, "Setup code"));
        }
        let r = ui.add(field(&mut self.passcode, "Passcode").password(true));
        let enter = r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter));
        if ui.memory(|m| m.focused().is_none()) {
            r.request_focus();
        }
        let words = if self.signing { "Signing in…" } else { "Continue" };
        if (button(ui, words, Color32::from_gray(0xF4), Color32::BLACK, Some(320.)).clicked() || enter) && !self.passcode.is_empty() && !self.signing {
            self.signing = true;
            self.problem.clear();
            self.net.sign_in(self.code.trim().to_owned(), self.passcode.clone());
        }
        if !self.problem.is_empty() {
            ui.label(RichText::new(&self.problem).size(13.5).color(WARN));
        }
    }

    /// Where Onyx runs, for a fresh app or for another computer.
    fn ask_address(&mut self, ui: &mut Ui, open: bool) {
        ui.spacing_mut().item_spacing.y = 10.;
        if !open && !self.elsewhere {
            if button(ui, "Another computer", Color32::TRANSPARENT, DIM, None).clicked() {
                self.elsewhere = true;
            }
            return;
        }
        let hint = RichText::new("https://name.something.ts.net").color(DIM);
        let r = ui.add(egui::TextEdit::singleline(&mut self.server).hint_text(hint).font(font(15.)).background_color(RAISED).margin(vec2(14., 11.)).desired_width(320.));
        let enter = r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter));
        let words = if self.signing { "Looking…" } else { "Connect" };
        if (button(ui, words, Color32::from_gray(0xF4), Color32::BLACK, Some(320.)).clicked() || enter) && !self.server.trim().is_empty() && !self.signing {
            self.signing = true;
            self.problem.clear();
            self.net.use_address(&self.server);
        }
        if !self.problem.is_empty() {
            ui.label(RichText::new(&self.problem).size(13.5).color(WARN));
        }
    }
}

/// Starting points at the bottom of an empty page.
pub fn idea_rows(ui: &mut Ui, all: Rect, ideas: &[&str], shown: impl Fn(usize) -> f32) -> Option<String> {
    let col = column(all);
    let mut picked = None;
    let height = 44.;
    for (n, words) in ideas.iter().enumerate() {
        let y = all.bottom() - 10. - (ideas.len() - n) as f32 * (height + 8.);
        if y < all.top() + all.height() * 0.4 + 30. {
            continue; // no room in a small window
        }
        let t = shown(n);
        if t <= 0. {
            continue;
        }
        let y = y + 8. * (1. - t);
        let rect = Rect::from_min_size(pos2(col.left(), y), vec2(col.width(), height));
        let r = ui.interact(rect, egui::Id::unique(("idea", n)), Sense::click());
        ui.painter().rect_filled(rect, 10, tint(Color32::WHITE, 0.06 * t * hover(ui, &r)));
        outline(ui, rect, 10, tint(LINE, t));
        let color = tint(TEXT, t);
        let g = line(ui, words, font(14.), color, rect.width() - 32.);
        ui.painter().galley(pos2(rect.left() + 16., rect.center().y - g.size().y / 2.), g, color);
        if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
            picked = Some(words.to_string());
        }
    }
    picked
}

/// Used by lists that fade in.
pub fn since(t: Instant, over: f32) -> f32 {
    ease((t.elapsed().as_secs_f32() / over).min(1.))
}
