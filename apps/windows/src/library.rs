//! Everything that was attached or drawn, in one place.
use crate::{
    app::{App, Attached, Attachment, Page},
    chat::since,
    icons,
    look::*,
    model::{Found, Kept, Picture},
    pictures::Viewer,
};
use eframe::egui::{self, Align2, Color32, Rect, RichText, Sense, Ui, UiBuilder, epaint::RectShape, pos2, vec2};
use serde_json::json;
use std::time::{Duration, Instant};

#[derive(Default)]
pub struct Shelf {
    search: String,
    filter: usize,
    picking: bool, // opened from the + menu: a click attaches
    asked: Option<Instant>,
    // searching by what is in things
    typed: String,
    typed_at: Option<Instant>,
    seq: u64,
    answer: Option<(String, Vec<Found>)>, // for which words
    indexing: u64,
}

pub fn size(bytes: u64) -> String {
    match bytes {
        1_048_576.. => format!("{:.1} MB", bytes as f64 / 1_048_576.),
        1024.. => format!("{} KB", bytes / 1024),
        _ => format!("{bytes} B"),
    }
}

/// Such as "Dec 24", in local time.
pub fn day(at: i64) -> String {
    let days = (at + crate::win::utc_offset()).div_euclid(86400) + 719_468;
    let of_era = days.rem_euclid(146_097);
    let year = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * year + year / 4 - year / 100);
    let month = (5 * of_year + 2) / 153;
    let names = ["Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec", "Jan", "Feb"];
    format!("{} {}", names[month as usize], of_year - (153 * month + 2) / 5 + 1)
}

impl Shelf {
    pub fn found(&mut self, seq: u64, items: Vec<Found>, indexing: u64) {
        if seq == self.seq {
            self.answer = Some((self.typed.clone(), items));
            self.indexing = indexing;
        }
    }
}

impl App {
    /// Names are matched at once; what is in the files is asked for after a short pause.
    pub fn search_library(&mut self, ctx: &egui::Context) {
        let words = self.shelf.search.trim();
        if words != self.shelf.typed {
            self.shelf.typed = words.to_owned();
            self.shelf.typed_at = Some(Instant::now());
            self.shelf.seq += 1; // answers to the earlier words are too late now
        }
        let Some(at) = self.shelf.typed_at else { return };
        let pause = Duration::from_millis(250);
        if at.elapsed() < pause {
            ctx.request_repaint_after(pause.saturating_sub(at.elapsed()));
            return;
        }
        self.shelf.typed_at = None;
        if !self.shelf.typed.is_empty() {
            self.send(json!({"op": "librarySearch", "query": self.shelf.typed, "seq": self.shelf.seq}));
        }
    }

    pub fn open_library(&mut self, picking: bool) {
        self.shelf.picking = picking;
        self.shelf.asked = Some(Instant::now());
        if self.page != Page::Library {
            self.library_from = self.page;
        }
        self.page = Page::Library;
        self.viewer = None;
        self.send(json!({"op": "library"}));
    }

    pub fn use_kept(&mut self, k: &Kept) {
        self.viewer = None;
        self.page = if self.shelf.picking { self.library_from } else { Page::Chat };
        self.focus_draft = true;
        if !self.attachments.iter().any(|a| matches!(&a.kind, Some(Attached::Library(id)) if *id == k.id)) {
            self.attachments.push(Attachment { kind: Some(Attached::Library(k.id.clone())), ticket: 0, label: k.name.clone(), ..Default::default() });
        }
    }

    /// What the filter and the search leave, in the order it is shown.
    pub fn shelf_shown(&self, items: &[Kept]) -> Vec<(Kept, String)> {
        let want = self.shelf.search.trim().to_lowercase();
        let fits = |k: &&Kept| self.shelf.filter == 0 || k.picture == (self.shelf.filter == 1);
        // best matches first, then anything else whose name fits
        let mut shown: Vec<(Kept, String)> = Vec::new();
        if let Some((_, hits)) = self.shelf.answer.as_ref().filter(|a| !want.is_empty() && a.0.to_lowercase() == want) {
            for hit in hits {
                let Some(k) = items.iter().find(|k| k.id == hit.id).filter(fits) else { continue };
                let hint = match hit.why.as_str() {
                    "looks" => "Looks like it".into(),
                    "words" | "text" | "prompt" if !hit.snippet.trim().is_empty() => format!("“{}”", hit.snippet.trim()),
                    "words" => "Words in the picture".into(),
                    "text" => "In the text".into(),
                    "prompt" => "In its description".into(),
                    _ => String::new(),
                };
                shown.push((k.clone(), hint));
            }
        }
        for k in items.iter().filter(fits).filter(|k| want.is_empty() || k.name.to_lowercase().contains(&want)) {
            if want.is_empty() || !shown.iter().any(|s| s.0.id == k.id) {
                shown.push((k.clone(), String::new()));
            }
        }
        let pinned = self.pins.as_ref().map_or(&[][..], |p| &p.files);
        if want.is_empty() && !pinned.is_empty() {
            shown.sort_by_key(|s| pinned.iter().position(|p| *p == s.0.id).unwrap_or(usize::MAX));
        }
        shown
    }

    pub fn library_view(&mut self, ui: &mut Ui) {
        let all = ui.max_rect().shrink2(vec2(22., 0.));
        let mut top = ui.new_child(UiBuilder::new().id_salt("bar").max_rect(Rect::from_min_size(all.min + vec2(0., 8.), vec2(all.width(), 36.))));
        top.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 4.;
            for (n, name) in ["All", "Pictures", "Files"].into_iter().enumerate() {
                let g = ui.painter().layout_no_wrap(name.into(), font(14.), TEXT);
                let (rect, r) = ui.allocate_exact_size(vec2(g.size().x + 24., 32.), Sense::click());
                let on = ui.ctx().animate_bool_with_time(r.id.with("on"), self.shelf.filter == n, 0.16);
                ui.painter().rect_filled(rect, ROUND, tint(Color32::WHITE, 0.13 * on + 0.06 * hover(ui, &r) * (1. - on)));
                ui.painter().galley(rect.center() - g.size() / 2., g, TEXT);
                r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, name));
                if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
                    self.shelf.filter = n;
                }
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width().min(290.), 34.), Sense::hover());
                if self.shelf.indexing > 0 && !self.shelf.typed.is_empty() && ui.available_width() > 150. {
                    ui.add_space(8.);
                    let n = self.shelf.indexing;
                    ui.label(RichText::new(format!("Still reading {n} item{}", if n == 1 { "" } else { "s" })).size(12.5).color(DIM));
                }
                ui.painter().rect_filled(rect, ROUND, RAISED);
                ui.painter().text(pos2(rect.left() + 19., rect.center().y), Align2::CENTER_CENTER, icons::SEARCH, icon_font(13.), DIM);
                let field = Rect::from_min_max(pos2(rect.left() + 34., rect.top()), rect.max);
                let edit = egui::TextEdit::singleline(&mut self.shelf.search).id(egui::Id::unique("library search")).hint_text(RichText::new("Search by name or what's in it").color(DIM));
                ui.put(field, edit.font(font(14.)).frame(egui::Frame::NONE).align(Align2::LEFT_CENTER).min_size(field.size()).desired_width(field.width()));
            });
        });

        let space = Rect::from_min_max(pos2(ui.max_rect().left(), all.top() + 54.), ui.max_rect().max);
        // a server from before the Library says nothing at all
        if self.library.is_none() && self.shelf.asked.is_some_and(|t| t.elapsed().as_secs() >= 4) {
            self.library = Some(vec![]);
        }
        let Some(items) = &self.library else {
            spinner(ui, space.center(), 11., DIM);
            return;
        };
        let shown = self.shelf_shown(items);
        if shown.is_empty() {
            let (big, small) = if items.is_empty() { ("Nothing here yet", "Files you attach and pictures you make show up here.") } else { ("Nothing found", "Try another name or filter.") };
            ui.painter().text(space.center() - vec2(0., 34.), Align2::CENTER_CENTER, big, bold(22.), TEXT);
            ui.painter().text(space.center(), Align2::CENTER_CENTER, small, font(14.), DIM);
            return;
        }
        let gap = 14.;
        let columns = ((all.width() + gap) / (170. + gap)).floor().max(2.);
        let side = (all.width() - gap * (columns - 1.)) / columns;
        let step = vec2(side + gap, side + 58.);
        let mut area = ui.new_child(UiBuilder::new().id_salt("grid").max_rect(space));
        area.set_clip_rect(space.intersect(ui.clip_rect()));
        egui::ScrollArea::vertical().auto_shrink(false).show(&mut area, |ui| {
            let rows = shown.len().div_ceil(columns as usize);
            let (whole, _) = ui.allocate_exact_size(vec2(ui.available_width(), rows as f32 * step.y + 10.), Sense::hover());
            for (n, (k, hint)) in shown.iter().enumerate() {
                let spot = vec2((n % columns as usize) as f32 * step.x, (n / columns as usize) as f32 * step.y);
                let rect = Rect::from_min_size(pos2(all.left(), whole.top()) + spot, vec2(side, side + 44.));
                if ui.is_rect_visible(rect) {
                    self.shelf_item(ui, rect, side, k, hint); // only what is on screen asks for its thumbnail
                }
            }
        });
    }

    fn shelf_item(&mut self, ui: &mut Ui, rect: Rect, side: f32, k: &Kept, hint: &str) {
        let id = egui::Id::unique(("kept", &k.id));
        let r = ui.interact(rect, id, Sense::click());
        let tile = Rect::from_min_size(rect.min, vec2(side, side));
        let menu = id.with("menu");
        let open = egui::Popup::is_id_open(ui.ctx(), menu);
        let over = ui.ctx().animate_bool_with_time(id.with("over"), r.contains_pointer() || open, 0.13);
        ui.painter().rect_filled(tile, 10, RAISED);
        if k.picture {
            if let Some((texture, came)) = self.shot(&format!("thumb/{}", k.id), 320) {
                let shape = k.width / k.height.max(1.);
                // the middle square of the picture
                let part = if shape > 1. { vec2(1. / shape, 1.) } else { vec2(1., shape) };
                let uv = Rect::from_center_size(pos2(0.5, 0.5), part);
                let t = since(came, 0.35);
                if t < 1. {
                    ui.ctx().request_repaint();
                }
                ui.painter().add(RectShape::filled(tile, 10, Color32::from_white_alpha((255. * t) as u8)).with_texture(texture, uv));
            }
        } else {
            ui.painter().text(tile.center() - vec2(0., 10.), Align2::CENTER_CENTER, icons::DOCUMENT, icon_font(34.), DIM);
            let kind = k.name.rsplit_once('.').map_or("", |n| n.1);
            if (1..=6).contains(&kind.len()) {
                ui.painter().text(tile.center() + vec2(0., 28.), Align2::CENTER_CENTER, kind.to_uppercase(), bold(12.), DIM);
            }
        }
        ui.painter().rect_filled(tile, 10, tint(Color32::WHITE, 0.07 * over));
        let g = line(ui, &k.name, font(13.5), TEXT, side);
        ui.painter().galley(pos2(rect.left(), tile.bottom() + 6.), g, TEXT);
        let about = format!("{}  ·  {}{}", day(k.at), size(k.size), if k.made { "  ·  Made here" } else { "" });
        let g = line(ui, if hint.is_empty() { &about } else { hint }, font(12.), DIM, side);
        ui.painter().galley(pos2(rect.left(), tile.bottom() + 25.), g, DIM);
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, &k.name));

        let pinned = self.pins.as_ref().map(|p| p.files.contains(&k.id));
        if pinned == Some(true) {
            let at = tile.left_top() + vec2(20., 20.);
            ui.painter().circle_filled(at, 12., Color32::from_black_alpha(170));
            ui.painter().text(at, Align2::CENTER_CENTER, icons::PINNED, icon_font(12.), TEXT);
        }
        let mut show_menu = r.secondary_clicked();
        if over > 0. {
            let dots = ui.interact(Rect::from_center_size(tile.right_top() + vec2(-20., 20.), vec2(28., 28.)), id.with("dots"), Sense::click());
            ui.painter().rect_filled(dots.rect, 7, Color32::from_black_alpha((170. * over) as u8));
            for x in [-5., 0., 5.] {
                ui.painter().circle_filled(dots.rect.center() + vec2(x, 0.), 1.6, tint(TEXT, over));
            }
            show_menu |= dots.on_hover_text("More").clicked();
        }
        if r.clicked() {
            if self.shelf.picking {
                self.use_kept(k);
            } else if k.picture {
                let picture = Picture::plain(&k.id, k.width, k.height);
                self.viewer = Some(Viewer::new(picture, Some(k.clone()), tile));
            } else {
                show_menu = true; // files are never opened or run from here
            }
        }
        if show_menu {
            egui::Popup::open_id(ui.ctx(), menu);
        }
        egui::Popup::new(menu, ui.ctx().clone(), tile.shrink(6.), ui.layer_id()).open_memory(None).kind(egui::PopupKind::Menu).width(190.).align(egui::RectAlign::BOTTOM_START).show(|ui| {
            ui.set_width(190.);
            ui.spacing_mut().item_spacing.y = 0.;
            if row(ui, Some(icons::ADD), "Use in chat", "", false, 34.).clicked() {
                self.use_kept(k);
                ui.close();
            }
            if let Some(on) = pinned && row(ui, Some(if on { icons::UNPIN } else { icons::PIN }), if on { "Unpin" } else { "Pin" }, "", false, 34.).clicked() {
                self.pin("file", &k.id, !on);
                ui.close();
            }
            if row(ui, Some(icons::DOWNLOAD), "Save a copy", "", false, 34.).clicked() {
                self.net.save_as(format!("library/{}", crate::net::encode(&k.id)), k.name.clone());
                ui.close();
            }
            if let Some(chat) = &k.thread && row(ui, Some(icons::CHAT), "Open its chat", "", false, 34.).clicked() {
                self.open(chat);
                ui.close();
            }
            if red_row(ui, "Remove").clicked() {
                self.removing = Some(format!("library/{}", k.id));
                ui.close();
            }
        });
        r.on_hover_cursor(egui::CursorIcon::PointingHand);
    }
}