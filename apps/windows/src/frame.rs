//! Onyx's own title bar: it has the colors of what lies under it, moves the window, and holds the three window buttons.
use crate::look::{DIM, LINE, MAIN, SIDE, TEXT, bold, hover, icon_font, line, tint};
use eframe::egui::{self, Align2, Color32, CursorIcon, Order, Rect, Sense, Stroke, Ui, ViewportCommand, pos2, vec2};
use egui::{emath::GuiRounding, viewport::ResizeDirection as Way};

pub const BAR: f32 = 36.;
const BUTTON: f32 = 46.; // as wide as Windows' own
const EDGE: f32 = 5.;
const LOGO: f32 = 18.;

/// The mark from the app's icon without its black tile, in exactly as many pixels as the screen shows.
fn logo(ctx: &egui::Context) -> egui::TextureHandle {
    let size = (LOGO * ctx.pixels_per_point()).round() as u32;
    let id = egui::Id::unique(("logo", size));
    if let Some(known) = ctx.data(|d| d.get_temp(id)) {
        return known;
    }
    let icon = image::load_from_memory(include_bytes!("../onyx.png")).expect("built-in icon").to_luma8();
    let edge = icon.width() * 18 / 100;
    let mark = image::imageops::crop_imm(&icon, edge, edge, icon.width() - 2 * edge, icon.height() - 2 * edge).to_image();
    let mark = image::imageops::resize(&mark, size, size, image::imageops::FilterType::Lanczos3);
    let picture = egui::ColorImage::new([size as usize; 2], mark.pixels().map(|p| Color32::from_white_alpha(p.0[0])).collect());
    let texture = ctx.load_texture("logo", picture, egui::TextureOptions::LINEAR);
    ctx.data_mut(|d| d.insert_temp(id, texture.clone()));
    texture
}

/// Which edge or corner of the window lies under the pointer.
pub fn edge(all: Rect, at: egui::Pos2) -> Option<(Way, CursorIcon)> {
    let (left, right) = (at.x < all.left() + EDGE, at.x > all.right() - EDGE);
    let (top, bottom) = (at.y < all.top() + EDGE, at.y > all.bottom() - EDGE);
    Some(match (left, right, top, bottom) {
        (true, _, true, _) => (Way::NorthWest, CursorIcon::ResizeNorthWest),
        (_, true, true, _) => (Way::NorthEast, CursorIcon::ResizeNorthEast),
        (true, _, _, true) => (Way::SouthWest, CursorIcon::ResizeSouthWest),
        (_, true, _, true) => (Way::SouthEast, CursorIcon::ResizeSouthEast),
        (true, ..) => (Way::West, CursorIcon::ResizeWest),
        (_, true, ..) => (Way::East, CursorIcon::ResizeEast),
        (_, _, true, _) => (Way::North, CursorIcon::ResizeNorth),
        (_, _, _, true) => (Way::South, CursorIcon::ResizeSouth),
        _ => return None,
    })
}

/// Draws the bar over the top of `all`; the rest of the window goes below it. `side` is how much of the chat list shows.
pub fn bar(ui: &mut Ui, all: Rect, side: f32, update: &crate::win::Update) {
    let ctx = ui.ctx().clone();
    let big = ctx.input(|i| i.viewport().maximized.unwrap_or(false));
    let rect = Rect::from_min_size(all.min, vec2(all.width(), BAR));
    ui.painter().rect_filled(rect, 0, MAIN);
    if side > 0. {
        ui.painter().rect_filled(Rect::from_min_size(rect.min, vec2(side, BAR)), 0, SIDE);
    }
    // on top of everything, so that the window can also be moved and closed while a panel is open
    egui::Area::new(egui::Id::unique("title bar")).order(Order::Tooltip).fixed_pos(rect.min).constrain(false).show(&ctx, |ui| {
        let (rect, drag) = ui.allocate_exact_size(rect.size(), Sense::click_and_drag());
        let mark = pos2(rect.left() + 20., rect.center().y);
        let place = Rect::from_center_size(mark, vec2(LOGO, LOGO)).round_to_pixels(ui.pixels_per_point());
        ui.painter().image(logo(&ctx).id(), place, Rect::from_min_max(pos2(0., 0.), pos2(1., 1.)), Color32::WHITE);
        let words = line(ui, "Onyx", bold(12.5), DIM, 80.);
        ui.painter().galley(pos2(rect.left() + 36., rect.center().y - words.size().y / 2.), words, DIM);

        let at = ctx.input(|i| i.pointer.interact_pos());
        let resizing = !big && at.is_some_and(|p| edge(all, p).is_some());
        if drag.double_clicked() {
            ctx.send_viewport_cmd(ViewportCommand::Maximized(!big));
        } else if drag.drag_started_by(egui::PointerButton::Primary) && !resizing {
            ctx.send_viewport_cmd(ViewportCommand::StartDrag);
        }
        if update.ready {
            let g = line(ui, "Update", bold(12.), Color32::BLACK, 80.);
            let place = Rect::from_center_size(pos2(rect.right() - BUTTON * 3. - 12. - (g.size().x + 22.) / 2., rect.center().y), vec2(g.size().x + 22., 22.));
            let r = ui.interact(place, egui::Id::unique("update"), Sense::click()).on_hover_text("A newer Onyx is on this PC. This restarts the app; your chats go on.");
            r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Update"));
            ui.painter().rect_filled(place, 11, if r.hovered() { Color32::WHITE } else { Color32::from_gray(0xD8) });
            ui.painter().galley(place.center() - g.size() / 2., g, Color32::BLACK);
            if r.clicked() {
                update.start();
            }
        }
        let buttons = [('\u{E8BB}', "Close"), (if big { '\u{E923}' } else { '\u{E922}' }, if big { "Restore" } else { "Maximize" }), ('\u{E921}', "Minimize")];
        for (n, (icon, name)) in buttons.into_iter().enumerate() {
            let place = Rect::from_min_size(pos2(rect.right() - BUTTON * (n + 1) as f32, rect.top()), vec2(BUTTON, BAR));
            let r = ui.interact(place, egui::Id::unique(("window button", n)), Sense::click());
            r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, name));
            let t = hover(ui, &r);
            let fill = if n == 0 { Color32::from_rgb(0xC4, 0x2B, 0x1C) } else { Color32::from_gray(0x2A) };
            ui.painter().rect_filled(place, 0, tint(fill, t));
            ui.painter().text(place.center(), Align2::CENTER_CENTER, icon, icon_font(10.), if r.hovered() { Color32::WHITE } else { TEXT });
            if r.on_hover_text(name).clicked() && !resizing {
                ctx.send_viewport_cmd(match n {
                    0 => ViewportCommand::Close,
                    1 => ViewportCommand::Maximized(!big),
                    _ => ViewportCommand::Minimized(true),
                });
            }
        }
    });
    if side <= 0. {
        ui.painter().hline(rect.x_range(), rect.bottom(), Stroke::new(1., tint(LINE, 0.6)));
    }
}

/// Without Windows' frame the edges have to be offered for resizing here. Before anything else sees the click.
pub fn edges(ctx: &egui::Context, raw: &mut egui::RawInput) {
    let big = ctx.input(|i| i.viewport().maximized.unwrap_or(false));
    let all = ctx.content_rect();
    if big || all.width() < 50. {
        return;
    }
    let mut start = None;
    raw.events.retain(|e| match e {
        egui::Event::PointerButton { pos, button: egui::PointerButton::Primary, pressed: true, .. } => {
            start = edge(all, *pos).map(|e| e.0).or(start);
            edge(all, *pos).is_none()
        }
        _ => true,
    });
    if let Some(way) = start {
        ctx.send_viewport_cmd(ViewportCommand::BeginResize(way));
    }
}

/// The right arrow over an edge, after everything else has chosen its own.
pub fn cursor(ctx: &egui::Context, all: Rect) {
    let (at, big, down) = ctx.input(|i| (i.pointer.hover_pos(), i.viewport().maximized.unwrap_or(false), i.pointer.any_down()));
    if !big && !down && let Some((_, icon)) = at.and_then(|p| edge(all, p)) {
        ctx.set_cursor_icon(icon);
    }
}