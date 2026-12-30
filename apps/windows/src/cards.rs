//! Questions of the AI as a card: one after the other, each with options and a line for an own answer. And quick answers above the message box.
use crate::app::App;
use crate::look::*;
use crate::model::{Ask, Question};
use eframe::egui::{self, Color32, CursorIcon, Key, RichText, Sense, Stroke, Ui, pos2, vec2};
use serde_json::{Map, Value, json};

/// What has been picked so far on the card that is open.
#[derive(Default)]
pub struct Card {
    key: String,
    at: usize,
    picked: Vec<Option<usize>>, // the number of the option; one more than there are is the own answer
    own: Vec<String>,
}

impl Card {
    fn answer(&self, n: usize, q: &Question) -> Option<String> {
        let at = self.picked[n]?;
        q.options.get(at).map(|o| o.0.clone()).or_else(|| Some(self.own[n].trim().to_owned()).filter(|t| !t.is_empty()))
    }

    fn answers(&self, questions: &[Question]) -> Value {
        Value::Object(questions.iter().enumerate().map(|(n, q)| (q.id.clone(), json!(self.answer(n, q).into_iter().collect::<Vec<_>>()))).collect::<Map<_, _>>())
    }
}

impl App {
    pub fn question_card(&mut self, ui: &mut Ui, ask: &Ask) {
        let count = ask.questions.len();
        if self.card.key != ask.key {
            self.card = Card { key: ask.key.clone(), at: 0, picked: vec![None; count], own: vec![String::new(); count] };
        }
        let Some(q) = ask.questions.get(self.card.at) else { return };
        let (n, accent) = (self.card.at, self.accent());
        let (mut next, mut send, mut skip) = (false, false, false);
        ui.horizontal(|ui| {
            ui.label(RichText::new(if q.header.is_empty() { "Question" } else { &q.header }).font(font(12.5)).color(DIM));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if count > 1 {
                    ui.label(RichText::new(format!("{} of {count}", n + 1)).font(font(12.5)).color(DIM));
                }
            });
        });
        ui.add(egui::Label::new(RichText::new(&q.words).font(bold(15.))).wrap());
        egui::ScrollArea::vertical().id_salt((&ask.key, n)).max_height(260.).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing.y = 6.;
            for (at, (label, about)) in q.options.iter().enumerate() {
                if option(ui, label, about, self.card.picked[n] == Some(at), accent) {
                    self.card.picked[n] = Some(at);
                    next = n + 1 < count;
                }
            }
            let own = q.options.len();
            let chosen = self.card.picked[n] == Some(own);
            let words = if own == 0 { "Your answer" } else { "Other: write your own answer" };
            let edit = egui::TextEdit::singleline(&mut self.card.own[n]).id(egui::Id::unique((&ask.key, n, "own"))).password(q.secret).hint_text(RichText::new(words).color(DIM));
            let r = ui.scope(|ui| {
                ui.visuals_mut().widgets.inactive.bg_stroke = Stroke::new(1., if chosen { accent } else { LINE });
                ui.add(edit.font(font(14.)).background_color(MAIN).margin(vec2(12., 10.)).desired_width(ui.available_width()))
            });
            let r = r.inner;
            if r.changed() || r.gained_focus() {
                self.card.picked[n] = Some(own);
            }
            if r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter)) && self.card.answer(n, q).is_some() {
                (next, send) = (n + 1 < count, n + 1 == count);
            }
        });
        ui.horizontal(|ui| {
            if n > 0 && button(ui, "Back", RAISED2, TEXT, None).clicked() {
                self.card.at -= 1;
            }
            skip = button(ui, "Skip", RAISED2, DIM, None).clicked();
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let last = n + 1 == count;
                ui.add_enabled_ui(self.card.answer(n, q).is_some(), |ui| {
                    if button(ui, if last { "Submit" } else { "Next" }, accent, Color32::BLACK, Some(92.)).clicked() {
                        (next, send) = (!last, last);
                    }
                });
            });
        });
        if skip {
            self.card.picked[n] = None;
            (next, send) = (n + 1 < count, n + 1 == count);
        }
        if next {
            self.card.at += 1;
        }
        if send {
            let answers = self.card.answers(&ask.questions);
            self.answer_with(&ask.key, true, json!({"answers": answers}));
        }
    }

    /// Short answers to a reply that wants something. A click sends one.
    pub fn quick_line(&mut self, ui: &mut Ui) {
        if self.working || !self.draft.is_empty() || !self.attachments.is_empty() || !self.asks.is_empty() || self.speech.is_some() {
            return;
        }
        let Some((_, answers)) = self.quick.clone().filter(|(chat, _)| self.thread.as_ref() == Some(chat)) else { return };
        let t = ui.ctx().animate_bool_with_time_and_easing(egui::Id::unique(("quick", &answers)), true, 0.22, ease);
        ui.scope(|ui| {
            ui.multiply_opacity(t);
            ui.horizontal_wrapped(|ui| {
                ui.spacing_mut().item_spacing = vec2(8., 8.);
                for (n, words) in answers.iter().enumerate() {
                    let (fill, color) = if n == 0 { (self.accent(), Color32::BLACK) } else { (RAISED2, TEXT) };
                    if button(ui, words, fill, color, None).clicked() {
                        self.draft = words.clone();
                        self.submit();
                    }
                }
            });
        });
    }
}

/// One answer to choose: its name, what it means, and a ring that fills.
fn option(ui: &mut Ui, label: &str, about: &str, on: bool, accent: Color32) -> bool {
    let width = ui.available_width();
    let name = ui.painter().layout(label.to_owned(), bold(14.), TEXT, width - 54.);
    let more = (!about.is_empty()).then(|| ui.painter().layout(about.to_owned(), font(12.5), DIM, width - 54.));
    let tall = name.size().y + more.as_ref().map_or(0., |g| g.size().y + 2.) + 18.;
    let (rect, r) = ui.allocate_exact_size(vec2(width, tall), Sense::click());
    let (t, lit) = (hover(ui, &r), ui.ctx().animate_bool_with_time(r.id.with("on"), on, 0.16));
    let p = ui.painter();
    p.rect_filled(rect, ROUND, RAISED2);
    p.rect_filled(rect, ROUND, tint(Color32::WHITE, 0.06 * t));
    p.rect_stroke(rect, ROUND, Stroke::new(1.5, tint(accent, lit)), egui::StrokeKind::Inside);
    let ring = pos2(rect.left() + 20., rect.center().y);
    p.circle_stroke(ring, 7., Stroke::new(1.5, if on { accent } else { DIM }));
    p.circle_filled(ring, 4. * lit, accent);
    let top = pos2(rect.left() + 40., rect.top() + 9.);
    let below = top.y + name.size().y + 2.;
    p.galley(top, name, TEXT);
    if let Some(g) = more {
        p.galley(pos2(top.x, below), g, DIM);
    }
    r.widget_info(|| egui::WidgetInfo::selected(egui::Role::RadioButton, true, on, label));
    r.on_hover_cursor(CursorIcon::PointingHand).clicked()
}
