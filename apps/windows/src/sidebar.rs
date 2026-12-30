//! The chat list: active chats on top, then by day. Rows glide to their new place when the order changes.
use crate::{
    app::{App, Page, Panel},
    icons,
    look::*,
    model::Chat,
};
use eframe::egui::{self, Align2, Color32, Rect, RichText, Sense, Ui, UiBuilder, pos2, vec2};
use std::time::{SystemTime, UNIX_EPOCH};

const ROW: f32 = 38.;
const HIT: f32 = 50.; // with the place where it was said
const ROOM: fn(&Chat) -> f32 = |c| if c.found.is_some() { HIT } else { ROW };

pub fn search_id() -> egui::Id { egui::Id::unique("sidebar-search") }

impl App {
    fn groups(&self) -> Vec<(&'static str, Vec<Chat>)> {
        let want = self.search.trim().to_lowercase();
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs() as i64;
        let day = now - (now + crate::win::utc_offset()).rem_euclid(86400);
        // hits of the PC, which also looks into first messages
        let hits = self.found_chats.as_ref().filter(|f| f.0 == self.search.trim() && !want.is_empty()).map_or(&[][..], |f| &f.1);
        let pinned = self.pins.as_ref().filter(|_| want.is_empty()).map_or(&[][..], |p| &p.chats);
        let mut out: [(&str, Vec<Chat>); 6] = [("Pinned", vec![]), ("Active", vec![]), ("Today", vec![]), ("Yesterday", vec![]), ("Previous 7 days", vec![]), ("Older", vec![])];
        for c in &self.chats {
            if want.is_empty() && !pinned.contains(&c.id) && self.projects.of(&c.id).is_some() {
                continue; // it stands under its project
            }
            if !want.is_empty() && !format!("{} {} {}", c.name, c.folder, c.home.as_ref().map_or("", |h| &h.name)).to_lowercase().contains(&want) && !hits.iter().any(|h| h.id == c.id) {
                continue;
            }
            let place = if pinned.contains(&c.id) { 0 }
                else if self.busy.contains(&c.id) || self.waiting.contains(&c.id) { 1 }
                else if c.updated >= day { 2 }
                else if c.updated >= day - 86400 { 3 }
                else if c.updated >= day - 7 * 86400 { 4 }
                else { 5 };
            out[place].1.push(Chat { found: hits.iter().find(|h| h.id == c.id).and_then(|h| h.found.clone()), ..c.clone() });
        }
        out[0].1.sort_by_key(|c| pinned.iter().position(|p| *p == c.id));
        out[5].1.extend(hits.iter().filter(|h| !self.chats.iter().any(|c| c.id == h.id)).cloned());
        out.into_iter().filter(|g| !g.1.is_empty()).collect()
    }

    pub fn sidebar(&mut self, ui: &mut Ui) {
        let all = ui.max_rect();
        let inner = all.shrink2(vec2(10., 8.));
        let mut top = ui.new_child(UiBuilder::new().id_salt("top").max_rect(inner));
        top.spacing_mut().item_spacing.y = 0.;
        if row(&mut top, Some(icons::NEW), "New chat", "Ctrl N", false, 40.).clicked() {
            self.start_new();
        }
        let percent = self.pictures.iter().find_map(|p| p.percent).map(|p| format!("{p}%")).unwrap_or_default();
        if row(&mut top, Some(icons::PICTURE), "Images", &percent, self.page == Page::Images, 40.).clicked() {
            self.choose_model("images");
        }
        if row(&mut top, Some(icons::LIBRARY), "Library", "", self.page == Page::Library, 40.).clicked() {
            self.open_library(false);
        }
        if row(&mut top, Some(icons::CLOCK), "Scheduled", "", false, 40.).clicked() {
            self.show_more(crate::more::Sheet::Tasks);
        }
        top.add_space(6.);
        let (mut rect, _) = top.allocate_exact_size(vec2(inner.width(), 34.), Sense::hover());
        rect.max.x -= 54.;
        self.select_button(&mut top, Rect::from_min_max(pos2(rect.right() + 4., rect.top()), pos2(inner.right(), rect.bottom())));
        top.painter().rect_filled(rect, ROUND, RAISED);
        top.painter().text(pos2(rect.left() + 19., rect.center().y), Align2::CENTER_CENTER, icons::SEARCH, icon_font(13.), DIM);
        let mut field = Rect::from_min_max(pos2(rect.left() + 34., rect.top()), rect.max);
        if !self.search.is_empty() {
            field.max.x -= 34.;
            let clear = Rect::from_min_size(field.right_top(), vec2(34., 34.));
            let button = top.interact(clear, search_id().with("clear"), Sense::click())
                .on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text("Clear search");
            top.painter().text(clear.center(), Align2::CENTER_CENTER, icons::CLOSE, icon_font(12.), if button.hovered() { Color32::WHITE } else { DIM });
            if button.clicked() {
                self.search.clear();
                self.focus_search = true;
            }
        }
        let edit = egui::TextEdit::singleline(&mut self.search).id(search_id()).hint_text(RichText::new("Search chats").color(DIM)).font(font(14.)).frame(egui::Frame::NONE).align(Align2::LEFT_CENTER).min_size(field.size());
        let r = top.put(field, edit.desired_width(field.width()));
        if std::mem::take(&mut self.focus_search) {
            r.request_focus();
        }
        let list_top = top.min_rect().bottom() + 6.;
        let foot = if self.selecting.on { crate::selecting::BAR } else { 46. };
        self.selecting.order.clear();

        let list = Rect::from_min_max(pos2(all.left(), list_top), pos2(all.right(), all.bottom() - foot));
        let mut area = ui.new_child(UiBuilder::new().id_salt("list").max_rect(list));
        area.set_clip_rect(list.intersect(ui.clip_rect()));
        let out = egui::ScrollArea::vertical().auto_shrink(false).show(&mut area, |ui| {
            let area = Rect::from_min_size(ui.cursor().min, vec2(ui.available_width(), 0.));
            let used = self.project_rows(ui, area);
            if used > 0. {
                ui.allocate_space(vec2(area.width(), used));
            }
            let groups = self.groups();
            let height: f32 = groups.iter().map(|g| 34. + g.1.iter().map(ROOM).sum::<f32>()).sum();
            let (whole, _) = ui.allocate_exact_size(vec2(ui.available_width(), height.max(1.)), Sense::hover());
            let mut y = 0.;
            for (name, chats) in groups {
                ui.painter().text(pos2(whole.left() + 20., whole.top() + y + 21.), Align2::LEFT_CENTER, name, bold(12.), DIM);
                y += 34.;
                for chat in chats {
                    self.selecting.order.push(chat.id.clone());
                    let at = ui.ctx().animate_value_with_time(egui::Id::unique(("place", &chat.id)), y, 0.22);
                    let whole = Rect::from_min_size(pos2(whole.left(), whole.top() + at), vec2(whole.width(), ROOM(&chat)));
                    if ui.is_rect_visible(whole) {
                        self.chat_row(ui, whole, &chat);
                    }
                    y += ROOM(&chat);
                }
            }
            if height == 0. {
                ui.add_space(12.);
                ui.vertical_centered(|ui| ui.label(RichText::new(self.empty_chat_label()).size(13.).color(DIM)));
            }
        });
        if out.content_size.y - out.state.clamped_offset().y - out.inner_rect.height() < 400. {
            self.more_chats();
        }

        ui.painter().hline(all.left()..=all.right(), all.bottom() - foot, egui::Stroke::new(1., LINE));
        let bottom = Rect::from_min_max(pos2(inner.left(), all.bottom() - foot + 5.), pos2(inner.right(), all.bottom() - 5.));
        if self.selecting.on {
            return self.select_bar(ui, bottom);
        }
        let mut area = ui.new_child(UiBuilder::new().id_salt("foot").max_rect(bottom));
        let state = if self.online { "Connected" } else { "Reconnecting" };
        if row(&mut area, Some(icons::SETTINGS), "Settings", state, false, 36.).clicked() {
            self.panel = Some(Panel::Settings);
        }
    }

    /// The whole width takes the click, from edge to edge and without gaps; what is drawn is a little smaller.
    pub fn chat_row(&mut self, ui: &mut Ui, whole: Rect, chat: &Chat) {
        let id = egui::Id::unique(("chat", &chat.id));
        if self.leaving.contains_key(&chat.id) {
            // grey and pulsing until the PC has deleted it; nothing on it can be pressed
            let rect = Rect::from_min_max(whole.min + vec2(10., 0.), whole.max - vec2(10., 2.));
            let wave = 0.5 + 0.5 * (ui.input(|i| i.time) * std::f64::consts::TAU / 1.4).sin() as f32;
            let color = tint(DIM, 0.35 + 0.45 * wave);
            let g = line(ui, &chat.name, font(14.), color, rect.width() - 90.);
            let p = ui.painter();
            p.rect_filled(rect, ROUND, tint(Color32::WHITE, 0.03 + 0.03 * wave));
            p.galley(pos2(rect.left() + 10., rect.center().y - g.size().y / 2.), g, color);
            p.text(pos2(rect.right() - 10., rect.center().y), Align2::RIGHT_CENTER, "Deleting…", font(11.5), color);
            ui.ctx().request_repaint_after(std::time::Duration::from_millis(33));
            return;
        }
        let r = ui.interact(whole, id, Sense::click()).on_hover_cursor(egui::CursorIcon::PointingHand);
        let rect = Rect::from_min_max(whole.min + vec2(10., 0.), whole.max - vec2(10., 2.));
        let picking = self.selecting.on;
        let shift = if picking { crate::selecting::SHIFT } else { 0. };
        let start = rect.left() + 10. + shift;
        let current = if picking { self.selecting.chats.contains(&chat.id) } else { self.page == Page::Chat && self.thread.as_ref() == Some(&chat.id) };
        let on = ui.ctx().animate_bool_with_time(id.with("on"), current, 0.18);
        let menu = id.with("menu");
        let open = egui::Popup::is_id_open(ui.ctx(), menu);
        let over = ui.ctx().animate_bool_with_time(id.with("hover"), r.hovered() || r.contains_pointer() || open, 0.13);
        let p = ui.painter();
        p.rect_filled(rect, ROUND, tint(Color32::WHITE, 0.11 * on + 0.06 * over * (1. - on)));
        let (busy, waits) = (self.busy.contains(&chat.id), self.waiting.contains(&chat.id));
        let mark = pos2(rect.right() - 16., rect.center().y);
        let quiet = !picking && (r.contains_pointer() || open);
        let fresh = self.unread.contains(&chat.id) && !current;
        let mut room = rect.width() - 20. - shift - if quiet || busy || waits || fresh { 24. } else { 0. };
        if let Some(h) = &chat.home && !quiet {
            // another computer, dimmed while it is away
            let color = if h.online { DIM } else { tint(DIM, 0.55) };
            let g = line(ui, &h.name, font(11.5), color, 84.);
            let x = start + room - g.size().x;
            p.circle_filled(pos2(x - 7., rect.center().y), 2.5, if h.online { THEMES[2].1 } else { color });
            room -= g.size().x + 20.;
            p.galley(pos2(x, rect.center().y - g.size().y / 2.), g, color);
        }
        if self.first.contains(&chat.id) {
            p.text(pos2(start + room - 7., rect.center().y), Align2::CENTER_CENTER, icons::UP, icon_font(11.5), self.accent());
            room -= 22.;
        }
        if self.surfing.contains_key(&chat.id) {
            p.text(pos2(start + room - 7., rect.center().y), Align2::CENTER_CENTER, icons::GLOBE, icon_font(11.5), DIM);
            room -= 22.;
        }
        let name = self.typed(&chat.id, &chat.name);
        let g = line(ui, &name, if fresh { bold(14.) } else { font(14.) }, TEXT, room);
        let up = if let Some(found) = &chat.found {
            let said = line(ui, found, font(12.), DIM, room);
            p.galley(pos2(start, rect.center().y + 3.), said, DIM);
            9.
        } else { 0. };
        p.galley(pos2(start, rect.center().y - up - g.size().y / 2.), g, TEXT);
        if picking {
            crate::selecting::tick(ui, pos2(rect.left() + 18., rect.center().y), current, id, self.accent());
        }
        if quiet {
            let dots = ui.interact(Rect::from_center_size(mark, vec2(26., 26.)), menu.with("dots"), Sense::click());
            let t = hover(ui, &dots);
            p.rect_filled(dots.rect, 6, tint(Color32::WHITE, 0.1 * t));
            for x in [-5., 0., 5.] {
                p.circle_filled(mark + vec2(x, 0.), 1.5, TEXT);
            }
            if dots.on_hover_text("Rename, pin, delete and more").clicked() {
                egui::Popup::toggle_id(ui.ctx(), menu);
            }
        } else if waits {
            p.circle_filled(mark, 4.5, WARN);
        } else if busy && self.paused.contains(&chat.id) {
            p.text(mark, Align2::CENTER_CENTER, icons::PAUSE, icon_font(11.), DIM);
        } else if busy {
            spinner(ui, mark, 6., DIM);
        } else if fresh {
            p.circle_filled(mark, 4.5, Color32::WHITE);
        }
        if r.secondary_clicked() {
            egui::Popup::open_id(ui.ctx(), menu);
        }
        egui::Popup::new(menu, ui.ctx().clone(), rect, ui.layer_id()).open_memory(None).kind(egui::PopupKind::Menu).width(216.).gap(2.).show(|ui| {
            ui.set_width(216.);
            ui.spacing_mut().item_spacing.y = 0.;
            let (name, id) = (chat.name.clone(), chat.id.clone());
            if row(ui, Some(icons::CHECK), "Select", "", false, 34.).clicked() {
                self.selecting.start(Some(&id));
                ui.close();
            }
            if let Some(p) = &self.pins {
                let pinned = p.chats.contains(&id);
                if row(ui, Some(if pinned { icons::UNPIN } else { icons::PIN }), if pinned { "Unpin" } else { "Pin" }, "", false, 34.).clicked() {
                    self.pin("chat", &id, !pinned);
                    ui.close();
                }
            }
            let first = self.first.contains(&id);
            if row(ui, Some(icons::UP), if first { "Remove priority" } else { "Make priority" }, "", false, 34.).clicked() {
                self.send(serde_json::json!({"op": "priority", "threadId": id, "on": !first}));
                ui.close();
            }
            if row(ui, Some(icons::EDIT), "Rename", "", false, 34.).clicked() {
                self.panel = Some(Panel::Rename { id: id.clone(), name: name.clone() });
                ui.close();
            }
            let paused = self.paused.contains(&id);
            let (sign, words) = if paused { (icons::PLAY, "Continue") } else { (icons::PAUSE, "Pause") };
            if busy && row(ui, Some(sign), words, "", false, 34.).clicked() {
                self.pause(&id, !paused);
                ui.close();
            }
            if busy && row(ui, Some(icons::STOP), "Stop", "", false, 34.).clicked() {
                self.send(serde_json::json!({"op": "stop", "threadId": id}));
                ui.close();
            }
            self.project_menu(ui, chat);
            if chat.home.is_none() && crate::host::is_folder(&chat.path) && row(ui, Some(icons::FOLDER_OPEN), "Open project folder", "", false, 34.).clicked() {
                self.show_folder(&chat.path);
                ui.close();
            }
            if row(ui, Some(icons::COPY), "Fork", "", false, 34.).clicked() {
                self.fork(&id);
                ui.close();
            }
            if row(ui, Some(icons::CHAT), "Continue in a new chat", "", false, 34.).clicked() {
                self.continue_in_new(&id);
                ui.close();
            }
            if chat.home.is_none() && row(ui, Some(icons::DOWNLOAD), "Save as a file", "", false, 34.).clicked() {
                self.export(&id);
                ui.close();
            }
            if row(ui, Some(icons::ARCHIVE), "Archive", "", false, 34.).clicked() {
                self.panel = Some(Panel::Archive { id: id.clone(), name: name.clone() });
                ui.close();
            }
            // a running reply has to be stopped first
            if self.pins.is_some() && !busy && red_row(ui, "Delete").clicked() {
                self.panel = Some(Panel::Delete { id, name });
                ui.close();
            }
        });
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, &chat.name));
        let tip = match &chat.home {
            _ if waits => "Needs your approval".into(),
            Some(h) => format!("{}\n{} on {}{}", chat.name, chat.folder, h.name, if h.online { "" } else { " (offline)" }),
            None => format!("{}\n{}", chat.name, chat.folder),
        };
        if r.clicked() {
            if picking {
                self.selecting.chat(&chat.id);
            } else if ui.input(|i| i.modifiers.command) {
                self.selecting.start(Some(&chat.id));
            } else {
                self.open(&chat.id);
            }
        }
        if !open {
            r.on_hover_text_at_pointer(tip);
        }
    }
}
