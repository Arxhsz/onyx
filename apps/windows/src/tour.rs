//! A short walk through Onyx, after the first set-up and from the settings. The same pages as in the other apps.
use crate::{
    app::{App, Panel},
    icons,
    look::*,
    panels::modal,
};
use eframe::egui::{self, Align2, Color32, Key, Modifiers, RichText, Sense, vec2};

const PAGES: [(char, &str, &str); 7] = [
    (icons::CHAT, "Ask anything", "Write in the box, or press the microphone and talk. Everything runs on your own computer: no account, and no words that leave it unless the AI looks something up on the web."),
    (icons::LIBRARY, "Chat, Coding, Images", "The menu at the top of a chat changes what it is for. Chat talks and looks things up, Coding works in a folder on your computer, and Images draws and changes pictures."),
    (icons::FOLDER, "Folder or Full PC", "In Folder the AI only changes files in the folder of the chat and asks before anything else. Full PC lets it use the whole computer without asking. You choose that for each chat."),
    (icons::PAUSE, "Write while it works", "A message you send during a reply joins what it is doing. Press stop to end it, or hold stop to pause it. Three chats can run at once, and the rest wait in line."),
    (icons::CHECK, "Keep things tidy", "Put chats into projects with their own files and notes. Select marks many chats at once to rename, move, archive or delete them. Search also finds words from inside chats."),
    (icons::LOCK, "It remembers, and it keeps secrets", "Say \u{201C}remember that\u{2026}\u{201D} and it knows it in every chat; Memory shows and changes all of it. Passwords stay in the vault. The AI can use one when you allow it, but it never sees it."),
    (icons::PC, "On all your devices", "Your chats are the same on your phone, tablet and other computers. Any of them can also shut Onyx down or start it again, which gives your computer its memory back for games."),
];

impl App {
    /// Returns whether it is over.
    pub fn tour_panel(&mut self, ctx: &egui::Context, at: usize) -> bool {
        let accent = self.accent();
        let (picture, title, words) = PAGES[at.min(PAGES.len() - 1)];
        let last = at + 1 >= PAGES.len();
        let (shut, step) = modal(ctx, "tour", 420., |ui| {
            let t = ui.ctx().animate_value_with_time(egui::Id::unique("tour page"), at as f32, 0.22);
            ui.allocate_ui(vec2(ui.available_width(), 230.), |ui| {
                ui.set_min_height(230.);
                ui.multiply_opacity(1. - (at as f32 - t).abs().min(0.85));
                ui.add_space(8.);
                let (rect, _) = ui.allocate_exact_size(vec2(44., 44.), Sense::hover());
                ui.painter().text(rect.left_center(), Align2::LEFT_CENTER, picture, icon_font(36.), TEXT);
                ui.add_space(10.);
                ui.label(RichText::new(title).font(bold(21.)));
                ui.add_space(2.);
                ui.label(RichText::new(words).size(14.5).color(DIM));
            });
            let mut step = 0i32;
            ui.horizontal(|ui| {
                if button(ui, if at == 0 { "Skip" } else { "Back" }, Color32::TRANSPARENT, DIM, None).clicked() {
                    step = if at == 0 { 100 } else { -1 };
                }
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if button(ui, if last { "Start" } else { "Next" }, accent, Color32::BLACK, None).clicked() {
                        step = 1;
                    }
                    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 30.), Sense::hover());
                    let wide = |i: usize| if i == at { 18. } else { 6. };
                    let mut x = rect.center().x - (PAGES.len() as f32 * 12. + 6.) / 2.;
                    for i in 0..PAGES.len() {
                        ui.painter().rect_filled(egui::Rect::from_min_size(egui::pos2(x, rect.center().y - 3.), vec2(wide(i), 6.)), 3, if i == at { TEXT } else { tint(TEXT, 0.25) });
                        x += wide(i) + 6.;
                    }
                });
            });
            ui.input_mut(|i| {
                if i.consume_key(Modifiers::NONE, Key::Enter) || i.consume_key(Modifiers::NONE, Key::ArrowRight) && !last {
                    step = 1;
                } else if i.consume_key(Modifiers::NONE, Key::ArrowLeft) && at > 0 {
                    step = -1;
                }
            });
            step
        });
        let next = at as i32 + step;
        if shut || next as usize >= PAGES.len() {
            return true;
        }
        self.panel = Some(Panel::Tour(next as usize));
        false
    }
}
