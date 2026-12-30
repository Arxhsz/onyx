//! Colors, fonts, icons and the small drawn controls everything else is made of.
use eframe::egui::{self, Align2, Color32, CornerRadius, FontData, FontDefinitions, FontFamily, FontId, Rect, Response, Sense, Stroke, StrokeKind, Ui, Vec2, pos2, vec2};
use std::sync::Arc;

pub const SIDE: Color32 = Color32::from_rgb(0x0D, 0x0D, 0x0D);
pub const MAIN: Color32 = Color32::BLACK;
pub const RAISED: Color32 = Color32::from_rgb(0x1C, 0x1C, 0x1E);
pub const RAISED2: Color32 = Color32::from_rgb(0x2C, 0x2C, 0x2E);
pub const LINE: Color32 = Color32::from_rgb(0x2A, 0x2A, 0x2C);
pub const TEXT: Color32 = Color32::from_rgb(0xEC, 0xEC, 0xEC);
pub const DIM: Color32 = Color32::from_rgb(0x8E, 0x8E, 0x93);
pub const WARN: Color32 = Color32::from_rgb(0xFF, 0x5C, 0x4D);
pub const ROUND: u8 = 8; // Windows 11's own rounding

/// name, accent, message bubble
pub const THEMES: [(&str, Color32, Color32); 6] = [
    ("mono", Color32::from_rgb(0xF4, 0xF4, 0xF4), RAISED),
    ("blue", Color32::from_rgb(0x3B, 0x9D, 0xFF), Color32::from_rgb(0x0F, 0x2A, 0x47)),
    ("green", Color32::from_rgb(0x35, 0xD0, 0x7F), Color32::from_rgb(0x0F, 0x33, 0x22)),
    ("purple", Color32::from_rgb(0xA7, 0x8B, 0xFA), Color32::from_rgb(0x26, 0x1B, 0x47)),
    ("amber", Color32::from_rgb(0xF5, 0xB8, 0x3D), Color32::from_rgb(0x3A, 0x2A, 0x0A)),
    ("pink", Color32::from_rgb(0xF7, 0x83, 0xC6), Color32::from_rgb(0x3F, 0x17, 0x30)),
];

pub fn font(size: f32) -> FontId {
    FontId::proportional(size)
}
pub fn bold(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("bold".into()))
}
pub fn mono(size: f32) -> FontId {
    FontId::monospace(size)
}
pub fn icon_font(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("icons".into()))
}

/// Segoe sits a little low in its line, which shows next to icons.
fn tweak(name: &str) -> egui::FontTweak {
    let up = match name {
        "text" | "bold" => -0.06,
        "code" => 0.16, // onto the line of the words around it
        _ => 0.,
    };
    egui::FontTweak { y_offset_factor: up, ..Default::default() }
}

pub fn setup(ctx: &egui::Context) {
    let mut fonts = FontDefinitions::default();
    // Windows' own fonts are read from the system, so none have to be shipped
    let mut add = |name: &str, files: &[&str], family: FontFamily, copy: Option<FontFamily>| {
        let rest = copy.and_then(|c| fonts.families.get(&c).cloned()).unwrap_or_default();
        let found = files.iter().find_map(|f| std::fs::read(format!("{}\\Fonts\\{f}", std::env::var("WINDIR").unwrap_or("C:\\Windows".into()))).ok());
        let mut order = Vec::new();
        if let Some(data) = found {
            fonts.font_data.insert(name.to_owned(), Arc::new(FontData::from_owned(data).tweak(tweak(name))));
            order.push(name.to_owned());
        }
        order.extend(rest);
        fonts.families.insert(family, order);
    };
    add("symbols", &["seguisym.ttf"], FontFamily::Name("symbols".into()), None);
    add("bold", &["seguisb.ttf", "segoeuib.ttf"], FontFamily::Name("bold".into()), Some(FontFamily::Proportional));
    add("text", &["SegUIVar.ttf", "segoeui.ttf"], FontFamily::Proportional, Some(FontFamily::Proportional));
    add("code", &["consola.ttf", "CascadiaCode.ttf"], FontFamily::Monospace, Some(FontFamily::Monospace));
    add("icons", &["SegoeIcons.ttf", "segmdl2.ttf"], FontFamily::Name("icons".into()), Some(FontFamily::Proportional));
    for family in [FontFamily::Proportional, FontFamily::Monospace, FontFamily::Name("bold".into())] {
        fonts.families.entry(family).or_default().push("symbols".into());
    }
    ctx.set_fonts(fonts);
    ctx.set_theme(egui::Theme::Dark);
    ctx.all_styles_mut(|s| {
        s.animation_time = 0.16;
        s.spacing.item_spacing = vec2(8., 8.);
        s.spacing.scroll = egui::style::ScrollStyle::floating();
        s.text_styles.insert(egui::TextStyle::Body, font(15.));
        s.text_styles.insert(egui::TextStyle::Button, font(14.));
        s.text_styles.insert(egui::TextStyle::Small, font(12.));
        s.text_styles.insert(egui::TextStyle::Monospace, mono(13.));
        let v = &mut s.visuals;
        v.override_text_color = Some(TEXT);
        v.panel_fill = SIDE;
        v.window_fill = RAISED;
        v.extreme_bg_color = RAISED;
        v.window_stroke = Stroke::new(1., LINE);
        v.menu_corner_radius = CornerRadius::same(ROUND);
        v.selection.bg_fill = Color32::from_rgb(0x26, 0x4F, 0x78);
        v.selection.stroke = Stroke::new(1., TEXT);
        v.popup_shadow = egui::Shadow { offset: [0, 8], blur: 24, spread: 0, color: Color32::from_black_alpha(160) };
        for w in [&mut v.widgets.inactive, &mut v.widgets.hovered, &mut v.widgets.active, &mut v.widgets.open, &mut v.widgets.noninteractive] {
            w.corner_radius = CornerRadius::same(6);
            w.bg_stroke = Stroke::NONE;
            w.expansion = 0.;
        }
        v.widgets.noninteractive.bg_stroke = Stroke::new(1., LINE);
    });
}

pub fn ease(t: f32) -> f32 {
    1. - (1. - t).powi(3)
}

/// 0 to 1 while hovered, so backgrounds fade instead of switching.
pub fn hover(ui: &Ui, r: &Response) -> f32 {
    let t = ui.ctx().animate_bool_with_time(r.id.with("hover"), r.hovered(), 0.13);
    if r.is_pointer_button_down_on() { t * 0.65 } else { t }
}

pub fn tint(color: Color32, share: f32) -> Color32 {
    color.gamma_multiply(share.clamp(0., 1.))
}

pub fn icon_button(ui: &mut Ui, icon: char, tip: &str) -> Response {
    icon_button_in(ui, icon, tip, 34., Color32::TRANSPARENT, TEXT)
}

pub fn icon_button_in(ui: &mut Ui, icon: char, tip: &str, size: f32, fill: Color32, color: Color32) -> Response {
    let (rect, r) = ui.allocate_exact_size(Vec2::splat(size), Sense::click());
    let t = hover(ui, &r);
    let round = if fill == Color32::TRANSPARENT { ROUND } else { (size / 2.) as u8 };
    ui.painter().rect_filled(rect, round, fill);
    ui.painter().rect_filled(rect, round, tint(Color32::WHITE, 0.09 * t));
    ui.painter().text(rect.center(), Align2::CENTER_CENTER, icon, icon_font(size * 0.47), if ui.is_enabled() { color } else { tint(color, 0.35) });
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, tip));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text(tip)
}

/// What the big round button of a message box does. Its signs are drawn here: the letters of the icon font are thin and sit off the middle.
#[derive(Clone, Copy, PartialEq)]
pub enum Act {
    Send,
    Stop,
    Play,
    Talk,
}

pub fn round_button(ui: &mut Ui, act: Act, tip: &str, fill: Color32, color: Color32) -> Response {
    let (rect, r) = ui.allocate_exact_size(Vec2::splat(34.), Sense::click());
    let ctx = ui.ctx().clone();
    let held = ctx.animate_bool_with_time(r.id.with("held"), r.is_pointer_button_down_on(), 0.09);
    let dot = 1. / ctx.pixels_per_point();
    let mid = pos2((rect.center().x / dot).round() * dot, (rect.center().y / dot).round() * dot); // on whole pixels: sharp and really in the middle
    let size = 1. - 0.06 * held;
    let paint = ui.painter();
    paint.circle_filled(mid, 17. * size, fill);
    let glow = if fill.r() as u32 + fill.g() as u32 + fill.b() as u32 > 380 { Color32::BLACK } else { Color32::WHITE };
    paint.circle_filled(mid, 17. * size, tint(glow, 0.1 * hover(ui, &r)));
    for one in [Act::Send, Act::Stop, Act::Play, Act::Talk] {
        // one sign grows out of the other
        let t = ctx.animate_bool_with_time(r.id.with(("sign", one as u8)), one == act, 0.16);
        if t > 0. {
            sign(paint, one, mid, size * (0.6 + 0.4 * t), tint(color, t));
        }
    }
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, tip));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text(tip)
}

/// The plus of the message box: as big and as strong as the round button at the other end of the row.
pub fn plus_button(ui: &mut Ui, tip: &str) -> Response {
    let (rect, r) = ui.allocate_exact_size(Vec2::splat(34.), Sense::click());
    let dot = 1. / ui.ctx().pixels_per_point();
    let mid = pos2((rect.center().x / dot).round() * dot, (rect.center().y / dot).round() * dot);
    let paint = ui.painter();
    paint.circle_filled(mid, 17., RAISED2);
    paint.circle_filled(mid, 17., tint(Color32::WHITE, 0.1 * hover(ui, &r)));
    for way in [vec2(6.5, 0.), vec2(0., 6.5)] {
        paint.line_segment([mid - way, mid + way], Stroke::new(2.4, TEXT));
        for end in [mid - way, mid + way] {
            paint.circle_filled(end, 1.2, TEXT);
        }
    }
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, tip));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text(tip)
}

fn sign(paint: &egui::Painter, act: Act, mid: egui::Pos2, k: f32, color: Color32) {
    let at = |x: f32, y: f32| mid + vec2(x, y) * k;
    // lines with round ends
    let line = |points: Vec<egui::Pos2>, wide: f32| {
        for end in [points[0], points[points.len() - 1]] {
            paint.circle_filled(end, wide / 2., color);
        }
        paint.add(egui::Shape::line(points, Stroke::new(wide, color)));
    };
    match act {
        Act::Send => {
            line(vec![at(0., 6.), at(0., -5.6)], 2.4 * k);
            line(vec![at(-5.2, -0.8), at(0., -6.), at(5.2, -0.8)], 2.4 * k);
        }
        Act::Stop => {
            paint.rect_filled(Rect::from_center_size(mid, Vec2::splat(12.) * k), 3, color);
        }
        Act::Play => {
            paint.add(egui::Shape::convex_polygon(vec![at(-4., -6.2), at(6.4, 0.), at(-4., 6.2)], color, Stroke::new(1.6 * k, color)));
        }
        Act::Talk => {
            for (x, tall) in [(-7., 2.), (-3.5, 5.), (0., 7.), (3.5, 4.), (7., 2.)] {
                line(vec![at(x, -tall), at(x, tall)], 2.2 * k);
            }
        }
    }
}

/// A rounded button with words.
pub fn button(ui: &mut Ui, words: &str, fill: Color32, color: Color32, width: Option<f32>) -> Response {
    let galley = ui.painter().layout_no_wrap(words.to_owned(), bold(14.), color);
    let (rect, r) = ui.allocate_exact_size(vec2(width.unwrap_or(galley.size().x + 28.), 36.), Sense::click());
    let t = hover(ui, &r);
    let fade = if ui.is_enabled() { 1. } else { 0.4 };
    ui.painter().rect_filled(rect, ROUND, tint(fill, fade));
    ui.painter().rect_filled(rect, ROUND, tint(if fill.r() > 128 { Color32::BLACK } else { Color32::WHITE }, 0.1 * t));
    ui.painter().galley(rect.center() - galley.size() / 2., galley, color);
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    r.on_hover_cursor(egui::CursorIcon::PointingHand)
}

/// A full-width row for lists and menus: icon, words, optional quieter words. All of it takes the click;
/// the light behind it is a little smaller, so that rows can touch without looking glued together.
pub fn row(ui: &mut Ui, icon: Option<char>, words: &str, quiet: &str, chosen: bool, height: f32) -> Response {
    colored_row(ui, icon, words, quiet, chosen, height, TEXT)
}

/// For Delete and Remove in menus: icon and words are red.
pub fn red_row(ui: &mut Ui, words: &str) -> Response {
    colored_row(ui, Some(crate::icons::DELETE), words, "", false, 34., WARN)
}

fn colored_row(ui: &mut Ui, icon: Option<char>, words: &str, quiet: &str, chosen: bool, height: f32, color: Color32) -> Response {
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), height), Sense::click());
    if ui.is_rect_visible(rect) {
        let on = ui.ctx().animate_bool_with_time(r.id.with("on"), chosen, 0.16);
        let t = hover(ui, &r);
        ui.painter().rect_filled(rect.shrink2(vec2(0., 1.)), ROUND, tint(Color32::WHITE, 0.10 * on + 0.06 * t * (1. - on)));
        let mut x = rect.left() + 10.;
        if let Some(icon) = icon {
            ui.painter().text(egui::pos2(x + 9., rect.center().y), Align2::CENTER_CENTER, icon, icon_font(15.), color);
            x += 30.;
        }
        let room = rect.right() - x - 8.;
        let main = line(ui, words, font(14.), color, room);
        let used = main.size().x;
        ui.painter().galley(egui::pos2(x, rect.center().y - main.size().y / 2.), main, color);
        if !quiet.is_empty() && room - used > 40. {
            let g = line(ui, quiet, font(12.5), DIM, room - used - 14.);
            ui.painter().galley(egui::pos2(x + used + 12., rect.center().y - g.size().y / 2.), g, DIM);
        }
    }
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, words));
    r
}

/// A small button at the end of a row, seen while the mouse is on the row or always.
pub fn row_end(ui: &Ui, row: &Response, icon: char, tip: &str, always: bool) -> bool {
    let r = ui.interact(Rect::from_center_size(egui::pos2(row.rect.right() - 20., row.rect.center().y), vec2(30., 30.)), row.id.with("end"), Sense::click());
    let t = ui.ctx().animate_bool_with_time(r.id.with("seen"), always || row.contains_pointer(), 0.13);
    if t > 0. {
        ui.painter().rect_filled(r.rect, 6, tint(Color32::WHITE, 0.1 * hover(ui, &r)));
        ui.painter().text(r.rect.center(), Align2::CENTER_CENTER, icon, icon_font(13.), tint(if icon == crate::icons::DELETE { WARN } else if r.hovered() { TEXT } else { DIM }, t));
    }
    r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, tip));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text(tip).clicked()
}

/// The menu of the right mouse button for every text box: cut, copy, paste, select all.
pub fn edit_menu(ctx: &egui::Context, taken: bool) {
    let menu = egui::Id::unique("edit menu");
    // the right mouse button takes the selection away, which Cut and Copy need: it is put back
    let (marked, right) = (menu.with("marked"), ctx.input(|i| i.pointer.secondary_down() || i.pointer.secondary_clicked()));
    if let Some(id) = ctx.memory(|m| m.focused()) && let Some(mut state) = egui::text_edit::TextEditState::load(ctx, id) {
        if !right {
            ctx.data_mut(|d| d.insert_temp(marked, (id, state.cursor.char_range())));
        } else if let Some((old, range)) = ctx.data(|d| d.get_temp::<(egui::Id, Option<egui::text::CCursorRange>)>(marked)) && old == id && range.is_some_and(|r| !r.is_empty()) {
            state.cursor.set_char_range(range);
            state.store(ctx, id);
        }
    }
    if ctx.input(|i| i.pointer.secondary_clicked()) {
        let boxes: Vec<egui::Id> = ctx.interaction_snapshot(|s| s.contains_pointer.iter().copied().collect());
        let hit = boxes.into_iter().find(|id| egui::text_edit::TextEditState::load(ctx, *id).is_some());
        if let (Some(id), Some(at), false) = (hit, ctx.pointer_interact_pos(), taken) {
            let range = egui::text_edit::TextEditState::load(ctx, id).and_then(|s| s.cursor.char_range());
            ctx.data_mut(|d| d.insert_temp(menu, (id, at, range)));
            ctx.memory_mut(|m| m.request_focus(id));
            egui::Popup::open_id(ctx, menu);
        }
    }
    let Some((id, at, range)) = ctx.data(|d| d.get_temp::<(egui::Id, egui::Pos2, Option<egui::text::CCursorRange>)>(menu)) else { return };
    let layer = egui::LayerId::new(egui::Order::Foreground, menu);
    egui::Popup::new(menu, ctx.clone(), at, layer).open_memory(None).kind(egui::PopupKind::Menu).width(170.).show(|ui| {
        ui.set_width(170.);
        ui.spacing_mut().item_spacing.y = 0.;
        let some = range.is_some_and(|r| !r.is_empty());
        let mut all = |words: &str, quiet: &str, on: bool| ui.add_enabled_ui(on, |ui| row(ui, None, words, quiet, false, 32.).clicked()).inner;
        let todo = if all("Cut", "Ctrl+X", some) {
            Some(egui::ViewportCommand::RequestCut)
        } else if all("Copy", "Ctrl+C", some) {
            Some(egui::ViewportCommand::RequestCopy)
        } else if all("Paste", "Ctrl+V", true) {
            Some(egui::ViewportCommand::RequestPaste)
        } else {
            None
        };
        let every = all("Select all", "Ctrl+A", true);
        if todo.is_some() && let Some(mut state) = egui::text_edit::TextEditState::load(ctx, id) {
            state.cursor.set_char_range(range); // the click on the menu took it away
            state.store(ctx, id);
        }
        if every && let Some(mut state) = egui::text_edit::TextEditState::load(ctx, id) {
            let end = egui::text::CCursor::new(usize::MAX / 2); // the box brings it back to its real end
            state.cursor.set_char_range(Some(egui::text::CCursorRange::two(egui::text::CCursor::new(0), end)));
            state.store(ctx, id);
        }
        if every || todo.is_some() {
            ctx.memory_mut(|m| m.request_focus(id)); // the click on the menu took it away
            ui.close();
        }
        if let Some(todo) = todo {
            ctx.send_viewport_cmd(todo);
        }
    });
}

/// One line, shortened with "…" to fit.
pub fn line(ui: &Ui, words: &str, font: FontId, color: Color32, width: f32) -> Arc<egui::Galley> {
    let mut job = egui::text::LayoutJob::simple_singleline(words.replace(['\n', '\r'], " "), font, color);
    job.wrap = egui::text::TextWrapping::truncate_at_width(width.max(10.));
    ui.painter().layout_job(job)
}

pub fn toggle(ui: &mut Ui, on: &mut bool, words: &str, accent: Color32) -> bool {
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 38.), Sense::click());
    if r.clicked() {
        *on = !*on;
    }
    let g = line(ui, words, font(14.), TEXT, rect.width() - 60.);
    ui.painter().galley(egui::pos2(rect.left(), rect.center().y - g.size().y / 2.), g, TEXT);
    let t = ui.ctx().animate_bool_with_time_and_easing(r.id.with("on"), *on, 0.18, ease);
    let knob = Rect::from_center_size(egui::pos2(rect.right() - 21., rect.center().y), vec2(40., 22.));
    ui.painter().rect_filled(knob, 11, RAISED2.lerp_to_gamma(accent, t));
    let dot = if accent.r() > 200 && accent.g() > 200 { TEXT.lerp_to_gamma(Color32::BLACK, t) } else { TEXT };
    ui.painter().circle_filled(egui::pos2(knob.left() + 11. + 18. * t, knob.center().y), 7.5, dot);
    r.widget_info(|| egui::WidgetInfo::selected(egui::Role::CheckBox, true, *on, words));
    r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked()
}

pub use crate::mark::spinner;

pub fn outline(ui: &Ui, rect: Rect, round: u8, color: Color32) {
    ui.painter().rect_stroke(rect, round, Stroke::new(1., color), StrokeKind::Inside);
}
