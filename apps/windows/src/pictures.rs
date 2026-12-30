//! Pictures: the feed, the drawing animation, and the large view with comments on spots.
use crate::{
    app::{App, Page},
    chat::{column, since},
    icons,
    look::*,
    model::{Kept, Mark, Picture},
};
use eframe::egui::{self, Align2, Color32, ColorImage, Key, Layout, Modifiers, Rect, RichText, Sense, Stroke, TextureHandle, TextureOptions, Ui, UiBuilder, epaint::RectShape, pos2, vec2};
use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

const LONGEST: u32 = 1280;
const KEPT: usize = 40 << 20; // bytes: the graphics card is needed for the models

struct Shot {
    texture: Option<TextureHandle>,
    bytes: usize,
    asked: Instant,
    came: Instant,
    used: Instant,
    gone: bool, // the PC does not have it any more
}

/// Pictures on the graphics card. Those not seen for a while are dropped and fetched again when needed.
#[derive(Default)]
pub struct Shots {
    all: HashMap<String, Shot>,
    glow: Option<TextureHandle>,
}

impl Shots {
    pub fn arrived(&mut self, ctx: &egui::Context, name: String, image: Option<ColorImage>, gone: bool) {
        let now = Instant::now();
        let bytes = image.as_ref().map_or(0, |i| i.as_raw().len());
        let texture = image.map(|i| ctx.load_texture(&name, i, TextureOptions::LINEAR));
        self.all.insert(name, Shot { texture, bytes, asked: now, came: now, used: now, gone });
        while self.all.values().map(|s| s.bytes).sum::<usize>() > KEPT {
            let Some(oldest) = self.all.iter().filter(|(_, s)| s.texture.is_some()).min_by_key(|(_, s)| s.used).map(|(k, _)| k.clone()) else { break };
            self.all.remove(&oldest);
        }
    }

    pub fn gone(&self, name: &str) -> bool {
        self.all.get(name).is_some_and(|s| s.gone)
    }

    fn glow(&mut self, ctx: &egui::Context) -> egui::TextureId {
        self.glow
            .get_or_insert_with(|| {
                let size = 64;
                let pixels = (0..size * size)
                    .map(|i| {
                        let (x, y) = ((i % size) as f32 / 31.5 - 1., (i / size) as f32 / 31.5 - 1.);
                        let far = (1. - (x * x + y * y).sqrt()).clamp(0., 1.);
                        Color32::WHITE.gamma_multiply(far * far * (3. - 2. * far))
                    })
                    .collect();
                ctx.load_texture("glow", ColorImage::new([size, size], pixels), TextureOptions::LINEAR)
            })
            .id()
    }
}

pub struct Viewer {
    pub picture: Picture,
    pub kept: Option<Kept>, // from the Library
    pub web: Option<crate::model::Web>,
    from: Rect,
    opened: Instant,
    closing: Option<Instant>,
    turned: Option<Instant>, // when it came by going to the next one
    marks: Vec<Mark>,
    chosen: Option<usize>,
    words: String,
    overall: String,
    focus: bool,
}

impl Viewer {
    pub fn new(picture: Picture, kept: Option<Kept>, from: Rect) -> Self {
        Viewer { picture, kept, web: None, from, opened: Instant::now(), closing: None, turned: None, marks: vec![], chosen: None, words: String::new(), overall: String::new(), focus: false }
    }
}

impl App {
    /// The pictures that lie around the one in the viewer: of the chat, of the Library as it is shown, or all that were made.
    fn row(&self, v: &Viewer) -> Vec<(Picture, Option<Kept>)> {
        match &v.kept {
            _ if v.web.is_some() => vec![],
            Some(k) if k.in_chat => {
                let mut seen = std::collections::HashSet::new();
                let media = self.above.iter().chain(&self.entries).flat_map(|e| &e.item.media);
                media.filter(|m| m.picture && seen.insert(m.id.as_str())).map(|m| { let k = Kept::in_chat(m); (Picture::plain(&k.id, k.width, k.height), Some(k)) }).collect()
            }
            Some(_) => self.library.iter().flat_map(|items| self.shelf_shown(items)).map(|(k, _)| k).filter(|k| k.picture).map(|k| (Picture::plain(&k.id, k.width, k.height), Some(k))).collect(),
            None => self.pictures.iter().filter(|p| p.percent.is_none()).map(|p| (p.clone(), None)).collect(),
        }
    }

    /// The texture under this name and how long ago it came; asks for it when it is missing.
    pub fn shot(&mut self, name: &str, longest: u32) -> Option<(egui::TextureId, Instant)> {
        let now = Instant::now();
        match self.shots.all.get_mut(name) {
            Some(s) => {
                s.used = now;
                if s.texture.is_none() && s.asked.elapsed() > Duration::from_secs(if s.gone { 60 } else { 5 }) {
                    s.asked = now;
                    self.net.image(name.to_owned(), longest);
                }
                s.texture.as_ref().map(|t| (t.id(), s.came))
            }
            None => {
                self.shots.all.insert(name.to_owned(), Shot { texture: None, bytes: 0, asked: now, came: now, used: now, gone: false });
                self.net.image(name.to_owned(), longest);
                None
            }
        }
    }

    pub fn images_view(&mut self, ui: &mut Ui) {
        let space = ui.max_rect();
        if self.pictures.is_empty() {
            if self.images_ready {
                self.welcome(ui);
            } else {
                ui.painter().text(pos2(space.center().x, space.top() + space.height() * 0.4), Align2::CENTER_CENTER, "The image model isn't on your PC yet", bold(27.), TEXT);
            }
            return;
        }
        let width = column(space).width();
        let side = (space.width() - width) / 2.;
        let mut scroll = egui::ScrollArea::vertical().id_salt("pictures").auto_shrink(false).stick_to_bottom(true);
        if std::mem::take(&mut self.to_bottom) {
            scroll = scroll.vertical_scroll_offset(1e9);
        }
        let (accent, bubble) = (self.accent(), self.bubble());
        scroll.show(ui, |ui| {
            ui.spacing_mut().item_spacing.y = 8.;
            ui.add_space(12.);
            for p in self.pictures.clone() {
                let start = ui.cursor().min;
                let mut area = ui.new_child(UiBuilder::new().id_salt(&p.id).max_rect(Rect::from_min_size(pos2(space.left() + side, start.y), vec2(width, f32::INFINITY))));
                area.with_layout(Layout::top_down(egui::Align::Max), |ui| {
                    egui::Frame::new().fill(bubble).corner_radius(14).inner_margin(egui::Margin::symmetric(15, 9)).show(ui, |ui| {
                        // as wide as its longest line, so the bubble hugs the words
                        let widest = p.marks.iter().map(|m| (&m.text, 26.)).chain([(&p.prompt, 0.)]).map(|(words, more)| ui.painter().layout_no_wrap(words.clone(), font(15.), TEXT).size().x + more);
                        let sent = p.from.is_some();
                        let need = widest.fold(if sent { 200. } else if p.edit { 124. } else { 20. }, f32::max) + 1.;
                        ui.set_max_width(need.min(width * 0.72));
                        ui.with_layout(Layout::top_down(egui::Align::Min), |ui| {
                            ui.spacing_mut().item_spacing.y = 5.;
                            if let Some(name) = &p.from {
                                self.sent_picture(ui, name);
                            }
                            if p.edit {
                                ui.label(RichText::new("Changing the picture").size(12.).color(DIM));
                            }
                            for (n, m) in p.marks.iter().enumerate() {
                                ui.horizontal(|ui| {
                                    let (rect, _) = ui.allocate_exact_size(vec2(18., 18.), Sense::hover());
                                    ui.painter().circle_filled(rect.center(), 9., accent);
                                    ui.painter().text(rect.center(), Align2::CENTER_CENTER, n + 1, bold(11.), Color32::BLACK);
                                    ui.add(egui::Label::new(&m.text).wrap());
                                });
                            }
                            if !p.prompt.is_empty() {
                                ui.add(egui::Label::new(&p.prompt).wrap().selectable(true));
                            }
                        });
                    });
                });
                let shape = p.width / p.height.max(1.);
                let size = if shape >= 1. { vec2(width.min(520.), width.min(520.) / shape) } else { vec2(width.min(520.) * shape, width.min(520.)) };
                let (rect, r) = area.allocate_exact_size(size, Sense::click());
                if area.is_rect_visible(rect) {
                    self.card(&area, rect, &p);
                }
                if p.percent.is_some() {
                    if area.add(egui::Label::new(RichText::new("Stop").size(13.).color(DIM)).sense(Sense::click())).on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
                        self.send(serde_json::json!({"op": "imagineStop", "id": p.id}));
                    }
                } else {
                    if let Some(what) = &p.looked {
                        area.label(RichText::new(format!("Looked up \u{201c}{what}\u{201d} on the web")).size(12.5).color(DIM));
                    }
                    let made = p.seconds.map(|s| format!("Made in {s} s. ")).unwrap_or_default();
                    area.label(RichText::new(format!("{made}Click it to save it or change it.")).size(12.5).color(DIM));
                    if r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
                        self.viewer = Some(Viewer::new(p.clone(), None, rect));
                    }
                }
                let height = area.min_rect().height() + 22.;
                ui.allocate_space(vec2(width, height));
            }
        });
    }

    /// The picture that went along with a request, small, above its words.
    fn sent_picture(&mut self, ui: &mut Ui, name: &str) {
        let high = 130.;
        let shot = self.shot(name, 400);
        let size = shot.and_then(|s| ui.ctx().tex_manager().read().meta(s.0).map(|m| vec2(m.resolution[0] as f32, m.resolution[1] as f32))).map_or(vec2(high, high), |s| s * (high / s.y).min(200. / s.x));
        let (rect, _) = ui.allocate_exact_size(size, Sense::hover());
        ui.painter().rect_filled(rect, 10, RAISED2);
        if let Some((id, came)) = shot {
            ui.painter().add(RectShape::filled(rect, 10, Color32::from_white_alpha((255. * since(came, 0.3)) as u8)).with_texture(id, Rect::from_min_max(pos2(0., 0.), pos2(1., 1.))));
        }
    }

    /// While it is drawn: a slow glow, the rough picture coming through, and the percentage. Then it sharpens into view.
    fn card(&mut self, ui: &Ui, rect: Rect, p: &Picture) {
        let paint = ui.painter();
        paint.rect_filled(rect, 14, RAISED);
        let whole = Rect::from_min_max(pos2(0., 0.), pos2(1., 1.));
        let picture = |id, shade: f32| RectShape::filled(rect, 14, Color32::from_white_alpha((255. * shade.clamp(0., 1.)) as u8)).with_texture(id, whole);
        if let Some(percent) = p.percent {
            let t = ui.input(|i| i.time) as f32;
            let glow = self.shots.glow(ui.ctx());
            for (speed, strength, color) in [(0.7, 0.55, self.accent()), (-0.5, 0.3, Color32::WHITE)] {
                let middle = vec2(0.5 + 0.35 * (t * speed).sin(), 0.5 + 0.35 * (t * speed * 1.3).cos());
                // the window onto the texture moves the other way, which moves the glow
                let uv = Rect::from_min_size((vec2(0.5, 0.5) - middle * 0.8).to_pos2(), vec2(0.8, 0.8));
                paint.add(RectShape::filled(rect, 14, tint(color, strength)).with_texture(glow, uv));
            }
            for step in 1..=p.preview {
                let name = format!("{}-preview@{step}", p.id);
                if step + 1 >= p.preview && let Some((id, came)) = self.shot(&name, 128) {
                    paint.add(picture(id, 0.8 * since(came, 1.)));
                }
            }
            let shown = ui.ctx().animate_value_with_time(egui::Id::unique(("percent", &p.id)), percent as f32, 0.5);
            for (away, color) in [(1.5, Color32::from_black_alpha(130)), (0., TEXT)] {
                paint.text(rect.center() + vec2(0., away - 10.), Align2::CENTER_CENTER, format!("{shown:.0}%"), bold(44.), color);
                paint.text(rect.center() + vec2(0., away + 26.), Align2::CENTER_CENTER, &p.stage, font(14.), color);
            }
            ui.ctx().request_repaint_after(Duration::from_millis(33));
        } else {
            let soft = self.shot(&format!("{}@soft", p.id), 20);
            let sharp = self.shot(&p.id, LONGEST);
            let t = sharp.map_or(0., |s| since(s.1, 1.1));
            if let Some((id, came)) = soft && t < 1. {
                paint.add(picture(id, since(came, 0.3)));
            }
            if let Some((id, _)) = sharp {
                paint.add(picture(id, t));
            }
            if t < 1. {
                ui.ctx().request_repaint_after(Duration::from_millis(16));
            }
        }
    }

    pub fn viewer_view(&mut self, ui: &mut Ui, all: Rect) {
        let Some(mut v) = self.viewer.take() else { return };
        let accent = self.accent();
        let t = match v.closing {
            Some(at) => 1. - since(at, 0.2),
            None => since(v.opened, 0.26),
        };
        if v.closing.is_some() && t <= 0. {
            return;
        }
        if t < 1. {
            ui.ctx().request_repaint();
        }
        let mut close = v.closing.is_none() && self.panel.is_none() && self.removing.is_none() && ui.input_mut(|i| i.consume_key(Modifiers::NONE, Key::Escape));
        let mut area = ui.new_child(UiBuilder::new().id_salt("viewer").max_rect(all).sense(Sense::click()));
        area.interact(all, egui::Id::unique("viewer back"), Sense::click_and_drag()); // nothing below gets the clicks
        area.painter().rect_filled(all, 0, Color32::from_black_alpha(if v.turned.is_some() && v.closing.is_none() { 255 } else { (255. * t) as u8 }));
        area.multiply_opacity(t);
        let inner = all.shrink(14.);

        let mut top = area.new_child(UiBuilder::new().id_salt("top").max_rect(Rect::from_min_size(inner.min, vec2(inner.width(), 40.))).layout(Layout::right_to_left(egui::Align::Center)));
        close |= icon_button_in(&mut top, icons::CLOSE, "Close (Esc)", 36., RAISED, TEXT).clicked();
        let in_chat = v.kept.as_ref().is_some_and(|k| k.in_chat);
        let (whole, mini) = if in_chat { ("media", "mini") } else { ("library", "thumb") };
        if !in_chat && icon_button_in(&mut top, icons::DELETE, "Remove", 36., RAISED, WARN).clicked() {
            self.removing = Some(v.kept.as_ref().map_or(v.picture.id.clone(), |k| format!("library/{}", k.id)));
        }
        if icon_button_in(&mut top, icons::DOWNLOAD, "Save", 36., RAISED, TEXT).clicked() {
            let name: String = v.picture.prompt.chars().filter(|c| c.is_alphanumeric() || *c == ' ').take(40).collect();
            let name = if name.trim().is_empty() { "picture" } else { name.trim() };
            match &v.kept {
                Some(k) => self.net.save_as(format!("{whole}/{}", crate::net::encode(&k.id)), k.name.clone()),
                None => self.net.save_as(format!("image/{}", v.picture.id), format!("{name}.png")),
            }
        }
        if ["Saved to", "Could not save"].iter().any(|w| self.notice.starts_with(w)) {
            let words = line(&top, &self.notice, font(13.), DIM, inner.width() - 260.);
            top.painter().galley(pos2(inner.left(), top.max_rect().center().y - words.size().y / 2.), words, DIM);
        }
        let mut used = None;
        if let Some(k) = &v.kept {
            if let Some(chat) = k.thread.clone() && icon_button_in(&mut top, icons::CHAT, "Open its chat", 36., RAISED, TEXT).clicked() {
                self.open(&chat);
                return;
            }
            if !in_chat && icon_button_in(&mut top, icons::ADD, "Use in chat", 36., RAISED, TEXT).clicked() {
                used = Some(k.clone());
            }
            // the newer server takes pictures that are already in a chat
            if in_chat && self.pins.is_some() && icon_button_in(&mut top, icons::ADD, "Use in chat", 36., RAISED, TEXT).clicked() {
                self.use_media(&k.id);
                return;
            }
        }
        if let Some(w) = &v.web {
            if icon_button_in(&mut top, icons::LIBRARY, "Save to the Library", 36., RAISED, TEXT).clicked() {
                self.send(serde_json::json!({"op": "librarySave", "media": w.media}));
            }
            if (w.link.starts_with("https://") || w.link.starts_with("http://")) && icon_button_in(&mut top, icons::GLOBE, &format!("Open the page: {}", w.link), 36., RAISED, TEXT).clicked() {
                top.ctx().open_url(egui::OpenUrl::new_tab(&w.link));
            }
        }
        if let Some(k) = used {
            self.use_kept(&k);
            return;
        }
        let comments = v.kept.as_ref().is_none_or(|k| k.made);

        // the pictures before and after it
        let row = self.row(&v);
        let mut step = 0_isize;
        if let Some(now) = row.iter().position(|(p, _)| p.id == v.picture.id) && row.len() > 1 && v.closing.is_none() {
            let words = line(&area, &format!("{} of {}", now + 1, row.len()), font(13.), DIM, 120.);
            area.painter().galley(pos2(inner.center().x - words.size().x / 2., inner.top() + 20. - words.size().y / 2.), words, DIM);
            // with comments on it, it stays
            if v.marks.is_empty() && v.chosen.is_none() {
                for (way, icon, tip, x) in [(-1, icons::CHEVRON_LEFT, "Previous picture (←)", inner.left()), (1, icons::CHEVRON_RIGHT, "Next picture (→)", inner.right() - 40.)] {
                    if row.get(now.wrapping_add_signed(way)).is_some() {
                        let spot = Rect::from_min_size(pos2(x, inner.center().y - 20.), vec2(40., 40.));
                        let mut side = area.new_child(UiBuilder::new().id_salt(tip).max_rect(spot));
                        if icon_button_in(&mut side, icon, tip, 40., RAISED, TEXT).clicked() {
                            step = way;
                        }
                    }
                }
                let typing = area.ctx().memory(|m| m.focused().is_some()) && !v.overall.is_empty();
                if step == 0 && !typing && self.panel.is_none() && self.removing.is_none() {
                    let (left, right) = area.input_mut(|i| (i.consume_key(Modifiers::NONE, Key::ArrowLeft), i.consume_key(Modifiers::NONE, Key::ArrowRight)));
                    step = isize::from(right) - isize::from(left);
                }
                // two fingers to the side on a touchpad, one picture for each swipe
                let push = area.input(|i| i.smooth_scroll_delta.x);
                if step == 0 && push.abs() > 6. && v.turned.is_none_or(|t| t.elapsed() > Duration::from_millis(450)) {
                    step = if push < 0. { 1 } else { -1 };
                }
            }
            if step != 0 && let Some((picture, kept)) = row.get(now.wrapping_add_signed(step)).cloned() {
                let far = pos2(all.center().x + step as f32 * 90., all.center().y);
                let mut next = Viewer::new(picture, kept, Rect::from_center_size(far, inner.size() * 0.6));
                (next.turned, next.opened) = (Some(Instant::now()), Instant::now() - Duration::from_millis(90));
                area.ctx().request_repaint();
                self.viewer = Some(next);
                return;
            }
        }

        let place = Rect::from_min_max(inner.min + vec2(0., 50.), inner.max - vec2(0., if comments { 104. } else { 0. }));
        let shape = v.picture.width / v.picture.height.max(1.);
        let size = if place.width() / place.height() > shape { vec2(place.height() * shape, place.height()) } else { vec2(place.width(), place.width() / shape) };
        let target = Rect::from_center_size(place.center(), size);
        let rect = Rect::from_min_max(v.from.min.lerp(target.min, t), v.from.max.lerp(target.max, t));
        if v.kept.is_some() && let Some((id, _)) = self.shot(&format!("{mini}/{}", v.picture.id), if in_chat { 640 } else { 320 }) {
            area.painter().add(RectShape::filled(rect, 12, Color32::WHITE).with_texture(id, Rect::from_min_max(pos2(0., 0.), pos2(1., 1.))));
        }
        let name = if v.kept.is_some() { format!("{whole}/{}", v.picture.id) } else { v.picture.id.clone() };
        if let Some((id, _)) = self.shot(&name, LONGEST) {
            area.painter().add(RectShape::filled(rect, 12, Color32::WHITE).with_texture(id, Rect::from_min_max(pos2(0., 0.), pos2(1., 1.))));
        }
        if !comments {
            if close && v.closing.is_none() {
                v.closing = Some(Instant::now());
            }
            self.viewer = Some(v);
            return;
        }
        let commit = |v: &mut Viewer| {
            if let Some(n) = v.chosen.take() {
                let words = std::mem::take(&mut v.words).trim().to_owned();
                if words.is_empty() { drop(v.marks.remove(n)) } else { v.marks[n].text = words }
            }
        };
        let click = area.interact(rect, egui::Id::unique("canvas"), Sense::click()).on_hover_cursor(egui::CursorIcon::Crosshair);
        if click.clicked() && let Some(at) = click.interact_pointer_pos() {
            let hit = v.marks.iter().position(|m| (rect.min + vec2(m.x, m.y) * rect.size()).distance(at) < 15.);
            // a comment left empty disappears, so the one that was hit is found again by its spot
            let spot = hit.map(|n| (v.marks[n].x, v.marks[n].y));
            commit(&mut v);
            match spot {
                Some(s) => v.chosen = v.marks.iter().position(|m| (m.x, m.y) == s),
                None => {
                    let to = (at - rect.min) / rect.size();
                    v.marks.push(Mark { x: to.x.clamp(0., 1.), y: to.y.clamp(0., 1.), text: String::new() });
                    v.chosen = Some(v.marks.len() - 1);
                }
            }
            v.words = v.chosen.map(|n| v.marks[n].text.clone()).unwrap_or_default();
            v.focus = true;
        }
        for (n, m) in v.marks.iter().enumerate() {
            let at = rect.min + vec2(m.x, m.y) * rect.size();
            let grow = area.ctx().animate_bool_with_time(egui::Id::unique(("mark", n, &v.picture.id)), v.chosen == Some(n), 0.14);
            area.painter().circle(at, 13. + 3. * grow, accent, Stroke::new(2., Color32::from_black_alpha(120)));
            area.painter().text(at, Align2::CENTER_CENTER, n + 1, bold(13.), Color32::BLACK);
        }

        let ready = v.marks.iter().any(|m| !m.text.is_empty());
        let words = if v.marks.is_empty() { "Click the picture to comment on a spot" } else { "Click again for another comment" };
        area.painter().text(pos2(inner.center().x, inner.bottom() - 76.), Align2::CENTER_CENTER, words, font(13.), DIM);
        let col = column(inner);
        let bottom = Rect::from_min_max(pos2(col.left(), inner.bottom() - 54.), pos2(col.right(), inner.bottom()));
        area.painter().rect_filled(bottom, 14, RAISED);
        outline(&area, bottom, 14, LINE);
        let mut bar = area.new_child(UiBuilder::new().id_salt("bar").max_rect(bottom.shrink2(vec2(10., 0.))).layout(Layout::right_to_left(egui::Align::Center)));
        let has_words = |s: &str| !s.trim().is_empty();
        let enter;
        if let Some(n) = v.chosen {
            let keep = icon_button_in(&mut bar, icons::CHECK, "Keep comment", 34., if has_words(&v.words) { accent } else { RAISED2 }, Color32::BLACK).clicked();
            let drop_it = icon_button_in(&mut bar, icons::DELETE, "Delete comment", 34., Color32::TRANSPARENT, WARN).clicked();
            let r = bar.add(egui::TextEdit::singleline(&mut v.words).id(egui::Id::unique("mark words")).hint_text(RichText::new("What should change here?").color(DIM)).font(font(15.)).frame(egui::Frame::NONE).desired_width(bar.available_width()));
            if std::mem::take(&mut v.focus) {
                r.request_focus();
            }
            enter = r.lost_focus() && bar.input(|i| i.key_pressed(Key::Enter));
            if drop_it {
                v.marks.remove(n);
                v.chosen = None;
                v.words.clear();
            } else if keep || enter {
                commit(&mut v);
            }
        } else {
            let can = ready || has_words(&v.overall);
            let go = round_button(&mut bar, Act::Send, "Make the changes", if can { accent } else { RAISED2 }, if can { Color32::BLACK } else { DIM }).clicked();
            let hint = if ready { "Anything else? (optional)" } else { "Change the whole picture" };
            let r = bar.add(egui::TextEdit::singleline(&mut v.overall).id(egui::Id::unique("whole words")).hint_text(RichText::new(hint).color(DIM)).font(font(15.)).frame(egui::Frame::NONE).desired_width(bar.available_width()));
            enter = r.lost_focus() && bar.input(|i| i.key_pressed(Key::Enter));
            if (go || enter) && can {
                let known = self.pictures.iter().any(|p| p.id == v.picture.id);
                let library = if known { vec![] } else { vec![v.picture.id.clone()] };
                if self.imagine(&v.overall, known.then_some(v.picture.id.as_str()), &v.marks, None, library) {
                    self.page = Page::Images;
                    close = true;
                }
            }
        }
        if close && v.closing.is_none() {
            v.closing = Some(Instant::now());
        }
        self.viewer = Some(v);
    }
}
