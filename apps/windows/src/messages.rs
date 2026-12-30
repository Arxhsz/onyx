//! The messages of the open chat. Only what is on screen is laid out; everything else is just a known height,
//! so a chat with thousands of turns costs as much as a short one.
use crate::{
    app::{App, Entry},
    chat::{column, since},
    icons,
    look::*,
    markdown,
    model::{Kept, Kind, Media, Picture},
    panels::number,
    pictures::Viewer,
};
use eframe::egui::{self, Align, Align2, Color32, Layout, Rect, RichText, Sense, Stroke, Ui, UiBuilder, Vec2, epaint::RectShape, pos2, vec2};
use serde_json::json;
use std::time::{Duration, Instant};

const BUDGET: Duration = Duration::from_millis(4); // for measuring messages nobody looks at yet
const NEAR: f32 = 200.;

/// Ends the answer, as far as its buttons are concerned: quiet notes do not count.
fn ends(rest: &[Entry], working: bool) -> bool {
    rest.iter().find(|e| !matches!(e.item.kind, Kind::Note { .. } | Kind::Changed)).map_or(!working, is_user)
}

fn is_user(e: &Entry) -> bool {
    matches!(e.item.kind, Kind::User { .. })
}

impl App {
    /// Nothing was said yet.
    pub fn is_blank(&self) -> bool {
        self.entries.is_empty() && self.above.is_empty() && !self.outgoing.iter().any(|o| self.thread.as_ref() == Some(&o.thread))
    }

    fn measure(&mut self, ui: &mut Ui, entry: &mut Entry, width: f32, end: bool) {
        let place = Rect::from_min_size(ui.max_rect().min, vec2(width, f32::INFINITY));
        let mut area = ui.new_child(UiBuilder::new().id_salt(&entry.item.id).max_rect(place).invisible());
        entry.width = width;
        self.show_entry(&mut area, entry, end);
        (entry.height, entry.end) = (area.min_rect().height() + 20., end);
        entry.blocks = Vec::new();
    }

    /// Measures messages that wait above the first one, the newest first, and returns how much taller the chat got.
    fn bring_in(&mut self, ui: &mut Ui, width: f32, room: f32) -> f32 {
        if self.above.is_empty() {
            return 0.;
        }
        let start = Instant::now();
        let mut known: f32 = self.entries.iter().map(|e| e.height).sum();
        let (mut added, mut batch) = (0., Vec::new());
        while let Some(mut e) = self.above.pop() {
            let end = batch.last().or(self.entries.first()).map_or(!self.working, is_user);
            self.measure(ui, &mut e, width, end);
            added += e.height;
            known += e.height;
            batch.push(e);
            if known > room && start.elapsed() > BUDGET {
                break;
            }
        }
        batch.reverse();
        self.entries.splice(0..0, batch);
        ui.ctx().request_repaint();
        added
    }

    pub fn messages(&mut self, ui: &mut Ui) {
        let space = ui.max_rect();
        let width = column(space).width();
        let side = (space.width() - width) / 2.;
        let working = self.working;
        let mut shift = std::mem::take(&mut self.shift) + self.bring_in(ui, width, space.height() + NEAR);
        let lead = if self.earlier.is_some() { 44. } else { 14. };
        shift += lead - self.lead;
        self.lead = lead;

        let mut scroll = egui::ScrollArea::vertical().id_salt(("messages", &self.thread, self.opening)).auto_shrink(false).stick_to_bottom(true);
        let to_bottom = std::mem::take(&mut self.to_bottom);
        // exactly the end: anything further down would show an empty page for a moment
        let all: f32 = self.entries.iter().map(|e| e.height).sum();
        let end = (lead + all + if working { 36. } else { 10. } + self.more.study_height + self.work.height + self.outgoing_height - space.height()).max(0.);
        let before = self.offset + shift;
        if let Some((since, from)) = self.glide {
            let t = (since.elapsed().as_secs_f32() / 0.28).min(1.);
            let from = from.max(end - 1500.).min(end); // never far, never upwards, and never beyond a chat that got shorter meanwhile
            scroll = scroll.vertical_scroll_offset(from + (end - from) * ease(t));
            if t >= 1. {
                self.glide = None;
            }
            ui.ctx().request_repaint();
        } else if to_bottom || (shift != 0. && self.following) {
            scroll = scroll.vertical_scroll_offset(end);
            ui.ctx().request_repaint();
        } else if shift != 0. {
            scroll = scroll.vertical_scroll_offset(self.offset + shift); // what is being read stays where it is
        }
        let accent = self.accent();
        if working && !self.was_working {
            self.mark.begin();
        } else if !working && self.was_working {
            self.mark.end();
        }
        if self.was_working != working {
            (self.was_working, self.work.height) = (working, 0.);
            self.place_changes(); // the card of the reply finds its place in the chat
        }
        let live = self.live_turn().filter(|t| self.work.has(t));
        let doing = if working { self.doing().or_else(|| self.mark.word(&self.words).map(str::to_owned)) } else { None };

        let mut entries = std::mem::take(&mut self.entries);
        let out = scroll.show(ui, |ui| {
            ui.spacing_mut().item_spacing.y = 0.;
            let (rect, _) = ui.allocate_exact_size(vec2(width, lead), Sense::hover());
            if self.earlier.is_some() && ui.is_rect_visible(rect) {
                spinner(ui, pos2(space.center().x, rect.center().y), 7., DIM);
            }
            let start = Instant::now();
            for n in 0..entries.len() {
                // steps in between need no copy button, the end of an answer does
                let end = ends(&entries[n + 1..], working);
                let first = is_user(&entries[n]) && !entries[..n].iter().rev().take_while(|e| e.item.turn == entries[n].item.turn).any(is_user);
                let entry = &mut entries[n];
                entry.first = first;
                let (top, seen) = (ui.cursor().top(), ui.clip_rect());
                let (above, below) = (top + entry.height < seen.top() - NEAR, top > seen.bottom() + NEAR);
                if entry.height > 0. && (above || below) {
                    ui.allocate_space(vec2(width, entry.height));
                    if entry.width != width || entry.end != end {
                        // the window has another width now: measured again bit by bit
                        if start.elapsed() < BUDGET {
                            let old = entry.height;
                            self.measure(ui, entry, width, end);
                            if above {
                                self.shift += entry.height - old;
                            }
                        }
                        ui.ctx().request_repaint();
                    } else if !entry.blocks.is_empty() && (top + entry.height < seen.top() - 4000. || top > seen.bottom() + 4000.) {
                        entry.blocks = Vec::new(); // made again when it comes back
                    }
                    continue;
                }
                let age = entry.born.elapsed().as_secs_f32() / 0.28;
                let arrive = ease(age.min(1.));
                if age < 1. {
                    ui.ctx().request_repaint();
                }
                let from = pos2(space.left() + side, top + 10. * (1. - arrive));
                let mut area = ui.new_child(UiBuilder::new().id_salt(&entry.item.id).max_rect(Rect::from_min_size(from, vec2(width, f32::INFINITY))));
                area.multiply_opacity(arrive);
                entry.width = width;
                self.show_entry(&mut area, entry, end);
                entry.height = area.min_rect().height() + 20.;
                entry.end = end;
                ui.allocate_space(vec2(width, entry.height));
            }
            self.work.height = 0.;
            if let Some(turn) = &live {
                let top = ui.cursor().top();
                let mut area = ui.new_child(UiBuilder::new().id_salt("work").max_rect(Rect::from_min_size(pos2(space.left() + side, top + 8.), vec2(width, f32::INFINITY))));
                self.work_card(&mut area, turn, true);
                self.work.height = area.min_rect().height() + 16.;
                ui.allocate_space(vec2(width, self.work.height));
            }
            if self.more.study.is_null() {
                self.more.study_height = 0.;
            } else {
                let top = ui.cursor().top();
                let mut area = ui.new_child(UiBuilder::new().id_salt("study").max_rect(Rect::from_min_size(pos2(space.left() + side, top + 10.), vec2(width, f32::INFINITY))));
                self.study_box(&mut area);
                self.more.study_height = area.min_rect().height() + 20.;
                ui.allocate_space(vec2(width, self.more.study_height));
            }
            self.outgoing_height = 0.;
            if self.outgoing.iter().any(|o| self.thread.as_ref() == Some(&o.thread)) {
                let top = ui.cursor().top();
                let mut area = ui.new_child(UiBuilder::new().id_salt("outgoing").max_rect(Rect::from_min_size(pos2(space.left() + side, top + 8.), vec2(width, f32::INFINITY))));
                self.outgoing_rows(&mut area);
                self.outgoing_height = area.min_rect().height() + 16.;
                ui.allocate_space(vec2(width, self.outgoing_height));
            }
            // always the last line of a chat: what it is doing, and what it thinks
            if working || self.mark.leaving() {
                let (rect, _) = ui.allocate_exact_size(vec2(width, 26.), Sense::hover());
                self.mark.show(ui, pos2(space.left() + side + 10., rect.center().y), 9., accent);
                let mut x = space.left() + side + 30.;
                if let Some(words) = &doing && ui.is_rect_visible(rect) {
                    x += crate::mark::shimmer(ui, pos2(x, rect.center().y), &format!("{}…", words.trim_end_matches(['.', '…']))) + 14.;
                }
                // the last line of its thoughts, or the bold headline it starts with
                let words = self.thought.trim();
                let words = words.rsplit("**").nth(1).filter(|w| !w.trim().is_empty() && words.starts_with("**")).unwrap_or(words.lines().last().unwrap_or(""));
                let skip = words.chars().count().saturating_sub(100);
                if working && !words.is_empty() && x < space.left() + side + width - 80. {
                    let words: String = words.chars().skip(skip).collect();
                    let g = line(ui, &words, font(13.), tint(DIM, 0.8), space.left() + side + width - x);
                    ui.painter().galley(pos2(x, rect.center().y - g.size().y / 2.), g, DIM);
                }
            }
            ui.add_space(10.);
        });
        self.entries = entries;
        if let Some((item, undo)) = self.undone.take() {
            self.undo(&item, undo);
        }
        if let Some(id) = self.go_to.take() {
            self.open(&id);
            return;
        }
        self.offset = out.state.clamped_offset().y;
        let below = out.content_size.y - self.offset - out.inner_rect.height();
        if below < 1. || to_bottom || self.glide.is_some() {
            self.following = true;
        } else if self.offset < before - 0.5 {
            self.following = false; // scrolled up by hand
        }
        #[cfg(feature = "drive")]
        ui.data_mut(|d| d.insert_temp(egui::Id::unique("where"), (self.offset, below)));
        self.to_bottom |= (to_bottom || self.following) && self.glide.is_none() && below > 1.;
        if self.to_bottom {
            ui.ctx().request_repaint();
        }
        self.page(below);

        let t = ui.ctx().animate_bool_with_time(egui::Id::unique("down"), below > 120. && !self.following, 0.18);
        if t > 0. {
            let rect = Rect::from_center_size(pos2(space.center().x, space.bottom() - 26.), vec2(34., 34.) * (0.7 + 0.3 * t));
            let r = ui.interact(rect, egui::Id::unique("to bottom"), Sense::click());
            ui.painter().circle(rect.center(), rect.width() / 2., tint(RAISED2.lerp_to_gamma(Color32::WHITE, 0.12 * hover(ui, &r)), t), Stroke::new(1., tint(LINE, t)));
            ui.painter().text(rect.center(), Align2::CENTER_CENTER, icons::DOWN, icon_font(14.), tint(TEXT, t));
            if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Scroll to the latest").clicked() {
                self.glide = Some((Instant::now(), self.offset));
            }
        }
    }

    /// Fetches older turns before they are reached, and lets go of them again back at the end.
    fn page(&mut self, below: f32) {
        let Some(id) = self.thread.clone().filter(|_| self.online && self.pending_opens == 0) else { return };
        if self.offset < 1500. && self.above.is_empty() && self.earlier.is_some() {
            if self.earlier_asked.is_none_or(|t| t.elapsed() > Duration::from_secs(15)) {
                self.earlier_asked = Some(Instant::now());
                self.send(json!({"op": "earlier", "threadId": id, "cursor": self.earlier}));
            }
        } else if below < 1. && self.paged && !self.working && self.asks.is_empty() && self.entries.len() > self.opened_with * 2 + 300 {
            (self.trimming, self.opened_with) = (true, self.entries.len());
            self.pending_opens += 1;
            self.ask_open(&id);
        }
    }

    /// Messages whose pictures and files are still on their way.
    fn outgoing_rows(&mut self, ui: &mut Ui) {
        self.outgoing.retain(|o| o.sent.is_none_or(|t| t.elapsed().as_secs() < 60)); // normally the chat shows it long before; one that has to be opened first takes a while
        let (bubble, most) = (self.bubble(), ui.available_width() * 0.78);
        let mut done = None; // the message, and whether it is tried again
        ui.with_layout(Layout::top_down(Align::Max), |ui| {
            ui.spacing_mut().item_spacing.y = 6.;
            for (n, o) in self.outgoing.iter().enumerate().filter(|(_, o)| self.thread.as_ref() == Some(&o.thread)) {
                for a in &o.attachments {
                    let waits = a.kind.is_none() && a.failed.is_none();
                    if let Some(look) = &a.look {
                        let size = look.resolution_vec2();
                        let (rect, _) = ui.allocate_exact_size(size * (150. / size.x.max(size.y)), Sense::hover());
                        egui::Image::new(look).corner_radius(14).paint_at(ui, rect);
                        if waits {
                            ui.painter().rect_filled(rect, 14., Color32::from_black_alpha(110));
                            spinner(ui, rect.center(), 11., Color32::WHITE);
                        }
                        continue;
                    }
                    let g = line(ui, if a.label.is_empty() { "Picture" } else { &a.label }, font(14.), TEXT, most - 60.);
                    let (rect, _) = ui.allocate_exact_size(vec2(g.size().x + 48., 36.), Sense::hover());
                    ui.painter().rect_filled(rect, 14., bubble);
                    let start = pos2(rect.left() + 20., rect.center().y);
                    if waits { spinner(ui, start, 6., TEXT) } else { ui.painter().text(start, Align2::CENTER_CENTER, icons::DOCUMENT, icon_font(14.), TEXT); }
                    ui.painter().galley(pos2(rect.left() + 36., rect.center().y - g.size().y / 2.), g, TEXT);
                }
                if !o.text.is_empty() {
                    let mut short: String = o.text.chars().take(1200).collect();
                    if short.len() < o.text.len() {
                        short.push('…');
                    }
                    let galley = ui.painter().layout(short, font(15.), TEXT, most - 30.);
                    egui::Frame::new().fill(bubble).corner_radius(14).inner_margin(egui::Margin::symmetric(15, 9)).show(ui, |ui| ui.add(egui::Label::new(galley)));
                }
                if o.sent.is_some() {
                    continue;
                }
                ui.allocate_ui_with_layout(vec2(ui.available_width(), 20.), Layout::right_to_left(Align::Center), |ui| {
                    ui.spacing_mut().item_spacing.x = 10.;
                    let small = |ui: &mut Ui, words: &str| ui.add(egui::Label::new(RichText::new(words).size(12.5).color(DIM).underline()).sense(Sense::click()).selectable(false)).on_hover_cursor(egui::CursorIcon::PointingHand).clicked();
                    if small(ui, "Cancel") {
                        done = Some((n, false));
                    }
                    if o.trouble().is_some() && small(ui, "Try again") {
                        done = Some((n, true));
                    }
                    let words = match o.trouble() {
                        Some(trouble) => trouble.to_owned(),
                        None if o.going() => format!("Uploading, {:.0}%", (o.share() * 100.).min(99.).floor()),
                        None if self.online => "Waiting for the message before it".into(),
                        None => "Waiting for the connection".into(),
                    };
                    ui.label(RichText::new(words).size(12.5).color(if o.trouble().is_some() { WARN } else { DIM }));
                });
            }
        });
        match done {
            Some((n, true)) => self.try_again(n),
            Some((n, false)) => self.take_out(n),
            None => {}
        }
    }

    fn show_entry(&mut self, ui: &mut Ui, entry: &mut Entry, end: bool) {
        let (accent, bubble) = (self.accent(), self.bubble());
        match &entry.item.kind {
            Kind::User { text, pictures } => {
                let most = ui.available_width() * 0.78;
                let whole = ui.max_rect().x_range();
                let mut edge = whole.max; // where the message starts
                let r = ui.with_layout(Layout::top_down(Align::Max), |ui| {
                    ui.spacing_mut().item_spacing.y = 6.;
                    edge = edge.min(self.show_media(ui, &entry.item.media, true));
                    if *pictures > 0 {
                        egui::Frame::new().fill(bubble).corner_radius(14).inner_margin(egui::Margin::symmetric(14, 9)).show(ui, |ui| {
                            ui.label(RichText::new(if *pictures == 1 { "1 picture".into() } else { format!("{pictures} pictures") }).size(14.));
                        });
                    }
                    for (n, part) in crate::paste::parts(text).into_iter().enumerate() {
                        let shown = match part {
                            crate::paste::Part::Typed(t) => t,
                            crate::paste::Part::Pasted(t) => {
                                edge = pasted(ui, t, n, bubble, most);
                                continue;
                            }
                        };
                        let galley = ui.painter().layout(shown.to_owned(), font(15.), TEXT, most - 30.);
                        let r = egui::Frame::new().fill(bubble).corner_radius(14).inner_margin(egui::Margin::symmetric(15, 9)).show(ui, |ui| {
                            ui.add(egui::Label::new(galley).selectable(true));
                        });
                        edge = r.response.rect.left();
                    }
                });
                let line = Rect::from_x_y_ranges(whole, r.response.rect.y_range());
                if entry.first && let Some((at, threads)) = &entry.item.versions {
                    self.versions(ui, *at, threads);
                }
                // the pencil takes no room of its own, so nothing moves when it shows
                if entry.first && !entry.item.turn.is_empty() && self.may_edit() && self.editing.is_none() {
                    let spot = Rect::from_center_size(pos2((edge - 22.).max(whole.min + 15.), line.bottom() - 19.), vec2(30., 30.));
                    let r = ui.interact(spot, ui.scope_id().with("edit"), Sense::click());
                    let t = ui.ctx().animate_bool_with_time(r.id.with("seen"), ui.rect_contains_pointer(line) || r.contains_pointer(), 0.13);
                    ui.painter().rect_filled(spot, ROUND, tint(Color32::WHITE, 0.09 * hover(ui, &r)));
                    ui.painter().text(spot.center(), Align2::CENTER_CENTER, icons::EDIT, icon_font(14.), tint(DIM.lerp_to_gamma(TEXT, hover(ui, &r)), t));
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Edit message"));
                    if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Edit message").clicked() {
                        self.edit(entry.item.clone());
                    }
                }
            }
            Kind::Agent(text) => {
                if entry.blocks.is_empty() {
                    entry.blocks = markdown::parse(text);
                }
                if entry.tall_for != entry.width {
                    entry.tall.clear(); // another width
                    entry.tall_for = entry.width;
                }
                markdown::show(ui, &entry.blocks, &mut entry.tall, accent);
                if end && !text.is_empty() {
                    ui.add_space(-6.);
                    markdown::copy_button(ui, text, usize::MAX);
                }
            }
            Kind::Line(words) => {
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 24.), Sense::hover());
                let g = line(ui, words, font(12.5), DIM, rect.width() - 80.);
                let gap = g.size().x / 2. + 14.;
                for x in [rect.left()..=rect.center().x - gap, rect.center().x + gap..=rect.right()] {
                    ui.painter().hline(x, rect.center().y, Stroke::new(1., LINE));
                }
                ui.painter().galley(rect.center() - g.size() / 2., g, DIM);
            }
            Kind::Changed => {
                let turn = entry.item.turn.clone();
                self.work_card(ui, &turn, false)
            }
            Kind::Note { text, undo } => {
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 22.), Sense::hover());
                let g = line(ui, text, font(13.), DIM, rect.width() - 60.);
                let x = rect.left() + g.size().x + 10.;
                ui.painter().galley(pos2(rect.left(), rect.center().y - g.size().y / 2.), g, DIM);
                if let Some(undo) = undo {
                    let r = ui.interact(Rect::from_min_size(pos2(x - 4., rect.top()), vec2(44., 22.)), ui.scope_id().with("undo"), Sense::click());
                    ui.painter().text(pos2(x, rect.center().y), Align2::LEFT_CENTER, "Undo", font(13.), DIM.lerp_to_gamma(TEXT, 0.5 + 0.5 * hover(ui, &r)));
                    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Undo"));
                    if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Undo this change to the memory").clicked() {
                        self.undone = Some((entry.item.id.clone(), undo.clone()));
                    }
                }
            }
            Kind::Tool { icon, title, detail, running, cut } => {
                let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 28.), Sense::click());
                let color = DIM.lerp_to_gamma(TEXT, hover(ui, &r));
                if *running {
                    spinner(ui, pos2(rect.left() + 9., rect.center().y), 6., color);
                } else {
                    ui.painter().text(pos2(rect.left() + 9., rect.center().y), Align2::CENTER_CENTER, icon, icon_font(14.), color);
                }
                let g = line(ui, title, font(14.), color, rect.width() - 60.);
                let edge = rect.left() + 28. + g.size().x + 14.;
                ui.painter().galley(pos2(rect.left() + 28., rect.center().y - g.size().y / 2.), g, color);
                let t = ui.ctx().animate_bool_with_time_and_easing(r.id.with("open"), entry.open, 0.2, ease);
                let arrow = if entry.open { icons::CHEVRON_DOWN } else { icons::CHEVRON_RIGHT };
                ui.painter().text(pos2(edge, rect.center().y + 1.), Align2::CENTER_CENTER, arrow, icon_font(9.), color);
                if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
                    entry.open ^= true;
                    entry.auto = *running && !entry.open; // closed by hand: it stays closed
                }
                if t > 0. {
                    let from = ui.cursor().min;
                    let full = ui.data(|d| d.get_temp::<f32>(ui.scope_id().with("detail"))).unwrap_or(120.);
                    let window = Rect::from_min_size(from, vec2(ui.available_width(), full * t));
                    let mut inner = ui.new_child(UiBuilder::new().max_rect(Rect::from_min_size(from, vec2(ui.available_width(), f32::INFINITY))));
                    inner.set_clip_rect(window.intersect(ui.clip_rect()));
                    inner.multiply_opacity(t);
                    let mut more = false;
                    egui::Frame::new().fill(SIDE).corner_radius(ROUND).stroke(Stroke::new(1., LINE)).inner_margin(12).show(&mut inner, |ui| {
                        ui.set_width(ui.available_width());
                        if detail.len() > 30_000 {
                            // very long: only the lines in view are laid out
                            let lines: Vec<&str> = detail.lines().collect();
                            ui.spacing_mut().item_spacing.y = 0.;
                            egui::ScrollArea::vertical().max_height(320.).show_rows(ui, 16., lines.len(), |ui, seen| {
                                for l in &lines[seen] {
                                    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 16.), Sense::hover());
                                    let g = line(ui, &crate::model::clip(l, 400), mono(12.), DIM, rect.width());
                                    ui.painter().galley(rect.min, g, DIM);
                                }
                            });
                            markdown::copy_button(ui, detail, 0);
                            return;
                        }
                        egui::ScrollArea::vertical().max_height(if *running { 180. } else { 320. }).stick_to_bottom(*running).show(ui, |ui| {
                            ui.set_width(ui.available_width());
                            ui.add(egui::Label::new(RichText::new(detail.trim_end()).font(mono(12.)).color(DIM)).wrap().selectable(true));
                        });
                        if cut.is_some() {
                            ui.add_space(6.);
                            more = ui.add(egui::Label::new(RichText::new("Show everything").size(13.).color(TEXT)).sense(Sense::click())).on_hover_cursor(egui::CursorIcon::PointingHand).clicked();
                        }
                    });
                    if more {
                        self.send(json!({"op": "output", "threadId": self.thread, "itemId": entry.item.id}));
                    }
                    let height = inner.min_rect().height();
                    ui.data_mut(|d| d.insert_temp(ui.scope_id().with("detail"), height));
                    ui.allocate_space(vec2(10., height * t));
                }
                if !entry.item.found.is_empty() {
                    ui.add_space(8.);
                    self.web_row(ui, &entry.item.found);
                }
                if !entry.item.media.is_empty() {
                    ui.add_space(6.);
                    self.show_media(ui, &entry.item.media, false);
                }
            }
        }
    }

    /// "< 1/2 >" under a changed message: the chats of its other versions.
    fn versions(&mut self, ui: &mut Ui, at: usize, threads: &[String]) {
        ui.add_space(2.);
        let mut go = None;
        ui.allocate_ui_with_layout(vec2(ui.available_width(), 26.), Layout::right_to_left(Align::Center), |ui| {
            ui.spacing_mut().item_spacing.x = 2.;
            let step = |ui: &mut Ui, icon, tip, to: Option<&String>| ui.add_enabled_ui(to.is_some(), |ui| icon_button_in(ui, icon, tip, 26., Color32::TRANSPARENT, DIM).clicked()).inner.then(|| to.cloned()).flatten();
            go = step(ui, icons::CHEVRON_RIGHT, "Newer version", threads.get(at + 1));
            ui.label(RichText::new(format!("{}/{}", at + 1, threads.len())).size(12.5).color(DIM));
            go = go.take().or(step(ui, icons::CHEVRON_LEFT, "Older version", at.checked_sub(1).and_then(|n| threads.get(n))));
        });
        if go.is_some() {
            self.go_to = go; // once the messages are back in their place
        }
    }

    /// Pictures and files of a message. Their space is known before they are loaded, so nothing jumps.
    /// Returns where they start.
    fn show_media(&mut self, ui: &mut Ui, media: &[Media], right: bool) -> f32 {
        const GAP: f32 = 6.;
        let mut edge = f32::INFINITY;
        if media.is_empty() {
            return edge;
        }
        let pictures = media.iter().filter(|m| m.picture).count();
        let most = ui.available_width();
        let size = |m: &Media| -> Vec2 {
            if !m.picture {
                vec2(280_f32.min(most), 46.)
            } else if pictures > 1 {
                Vec2::splat(148.)
            } else {
                let real = vec2(m.width, m.height);
                let real = if real.min_elem() > 0. { real } else { vec2(4000., 3000.) };
                let shown = real * (300. / real.max_elem()).min(1.).min(most / real.x);
                vec2(shown.x.max(60.), shown.y.max(60.))
            }
        };
        // rows from left to right, then pushed to the side the message is on
        let mut rows: Vec<Vec<&Media>> = vec![];
        let mut wide = f32::INFINITY;
        for m in media {
            let w = size(m).x;
            if wide + w > most.min(460.) {
                rows.push(vec![]);
                wide = 0.;
            }
            wide += w + GAP;
            rows.last_mut().expect("a row was just added").push(m);
        }
        for row in rows {
            let whole = row.iter().map(|m| size(m).x + GAP).sum::<f32>() - GAP;
            let tall = row.iter().map(|m| size(m).y).fold(0., f32::max);
            let (rect, _) = ui.allocate_exact_size(vec2(most, tall), Sense::hover());
            let mut x = if right { rect.right() - whole } else { rect.left() };
            edge = edge.min(x);
            for m in row {
                let place = Rect::from_min_size(pos2(x, rect.top()), size(m));
                x += place.width() + GAP;
                if ui.is_rect_visible(place) {
                    self.show_medium(ui, place, m);
                }
            }
        }
        edge
    }

    fn show_medium(&mut self, ui: &mut Ui, place: Rect, m: &Media) {
        let r = ui.interact(place, ui.scope_id().with(("media", &m.id)), Sense::click());
        let t = hover(ui, &r);
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, if m.picture { "Picture" } else { &m.name }));
        if !m.picture {
            ui.painter().rect_filled(place, 10, RAISED.lerp_to_gamma(RAISED2, t));
            ui.painter().text(pos2(place.left() + 23., place.center().y), Align2::CENTER_CENTER, icons::DOCUMENT, icon_font(18.), TEXT);
            let g = line(ui, &m.name, font(13.5), TEXT, place.width() - 58.);
            ui.painter().galley(pos2(place.left() + 44., place.top() + 6.), g, TEXT);
            let g = line(ui, &crate::library::size(m.size), font(12.), DIM, place.width() - 58.);
            ui.painter().galley(pos2(place.left() + 44., place.top() + 24.), g, DIM);
            if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Save a copy").clicked() {
                self.net.save_as(format!("media/{}", crate::net::encode(&m.id)), m.name.clone());
            }
            return;
        }
        ui.painter().rect_filled(place, 12, RAISED);
        let name = format!("mini/{}", m.id);
        let Some((texture, came)) = self.shot(&name, 640) else {
            if self.shots.gone(&name) {
                ui.painter().text(place.center() - vec2(0., 11.), Align2::CENTER_CENTER, icons::PICTURE, icon_font(20.), DIM);
                let g = line(ui, "No longer on the PC", font(12.), DIM, place.width() - 12.);
                ui.painter().galley(place.center() + vec2(-g.size().x / 2., 8.), g, DIM);
            }
            return;
        };
        let seen = since(came, 0.25);
        if seen < 1. {
            ui.ctx().request_repaint();
        }
        // a square shows the middle of the picture
        let tile = place.aspect_ratio();
        let shape = if m.height > 0. { m.width / m.height } else { tile };
        let part = if shape > tile { vec2(tile / shape, 1.) } else { vec2(1., shape / tile) };
        let uv = Rect::from_center_size(pos2(0.5, 0.5), part);
        ui.painter().add(RectShape::filled(place, 12, Color32::from_white_alpha((255. * seen) as u8)).with_texture(texture, uv));
        ui.painter().rect_filled(place, 12, tint(Color32::WHITE, 0.06 * t));
        if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
            let kept = Kept {
                id: m.id.clone(),
                picture: true,
                made: false,
                in_chat: true,
                name: if m.name.is_empty() { "picture.png".into() } else { m.name.clone() },
                size: m.size,
                at: 0,
                thread: None,
                width: m.width.max(1.),
                height: m.height.max(1.),
            };
            self.viewer = Some(Viewer::new(Picture::plain(&m.id, kept.width, kept.height), Some(kept), place));
        }
    }
}

/// A long text in a message: a small card that shows it and hides it again. More than its height scrolls inside, so that Hide stays where it is.
/// Tells where the card starts.
fn pasted(ui: &mut Ui, text: &str, n: usize, fill: Color32, most: f32) -> f32 {
    let id = ui.scope_id().with(("pasted", n));
    let open = &mut ui.data(|d| d.get_temp(id)).unwrap_or(false);
    let about = format!("{} characters", number(text.chars().count() as u64));
    let title = ui.painter().layout_no_wrap("Pasted text".into(), font(14.5), TEXT);
    let about = ui.painter().layout_no_wrap(about, font(12.), DIM);
    let words = title.size().x.max(about.size().x);
    let wide = if *open { most } else { (10. + 36. + 11. + words + 26. + 54. + 14.).min(most) };
    let frame = egui::Frame::new().fill(fill).corner_radius(14).show(ui, |ui| {
        ui.set_width(wide);
        ui.spacing_mut().item_spacing.y = 0.;
        let (row, r) = ui.allocate_exact_size(vec2(wide, 56.), Sense::click());
        let tile = Rect::from_min_size(row.min + vec2(10., 10.), vec2(36., 36.));
        ui.painter().rect_filled(tile, 10, tint(Color32::WHITE, 0.09));
        ui.painter().text(tile.center(), Align2::CENTER_CENTER, icons::DOCUMENT, icon_font(16.), TEXT);
        let (x, top) = (tile.right() + 11., row.center().y - (title.size().y + about.size().y) / 2.);
        let under = top + title.size().y;
        ui.painter().galley(pos2(x, top), title, TEXT);
        ui.painter().galley(pos2(x, under), about, DIM);
        let color = DIM.lerp_to_gamma(TEXT, hover(ui, &r));
        let t = ui.ctx().animate_bool_with_time_and_easing(r.id.with("open"), *open, 0.2, ease);
        let tip = pos2(row.right() - 19., row.center().y + 0.5);
        let bend = 2.2 * (1. - 2. * t); // the arrow folds over
        ui.painter().add(egui::Shape::line(vec![tip + vec2(-4., -bend), tip + vec2(0., bend), tip + vec2(4., -bend)], Stroke::new(1.6, color)));
        ui.painter().text(pos2(tip.x - 11., row.center().y), Align2::RIGHT_CENTER, if *open { "Hide" } else { "Show" }, font(13.), color);
        let what = if *open { "Hide pasted text" } else { "Show pasted text" };
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, what));
        if *open {
            ui.painter().hline(row.x_range(), row.bottom(), Stroke::new(1., tint(Color32::WHITE, 0.1)));
            egui::ScrollArea::vertical().id_salt(id).max_height(340.).auto_shrink([false, true]).show(ui, |ui| {
                ui.set_width(wide);
                egui::Frame::new().inner_margin(egui::Margin::symmetric(15, 12)).show(ui, |ui| {
                    ui.with_layout(Layout::top_down(Align::Min), |ui| ui.add(egui::Label::new(RichText::new(text).font(font(14.)).color(TEXT)).wrap().selectable(true)));
                });
            });
        }
        if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
            ui.data_mut(|d| d.insert_temp(id, !*open));
        }
    });
    frame.response.rect.left()
}
