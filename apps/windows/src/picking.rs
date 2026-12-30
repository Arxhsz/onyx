//! Which model Chat, Coding and Images use. The PC says what is there; the loaded one makes room for the one that is chosen.
use crate::{app::{App, Panel}, icons, look::*, more::choose, panels::modal};
use eframe::egui::{self, Color32, Rect, RichText, Sense, Ui, vec2};
use serde_json::{Value, json};

#[derive(Default)]
pub struct Models {
    kind: &'static str,
    /// One model for chat and coding. None until the PC has said how it is.
    both: Option<bool>,
    pub said: Value,
}

const KINDS: [(&str, &str); 3] = [("chat", "Chat"), ("coding", "Coding"), ("image", "Images")];

fn size(bytes: f64) -> String {
    let gb = bytes / 1_073_741_824.;
    if gb < 10. { format!("{gb:.1} GB") } else { format!("{gb:.0} GB") }
}

fn same(a: &Value, b: &Value) -> bool {
    matches!((a.as_str(), b.as_str()), (Some(a), Some(b)) if a.eq_ignore_ascii_case(b))
}

/// One model: its name, what is worth knowing, and whether it is in use.
fn row(ui: &mut Ui, name: &str, about: &str, right: &str, on: bool, able: bool, accent: Color32) -> bool {
    let wide = ui.available_width() - 110.;
    let color = if able || on { TEXT } else { DIM };
    let (name, about) = (ui.painter().layout(name.to_owned(), bold(14.), color, wide), ui.painter().layout(about.to_owned(), font(12.5), DIM, wide));
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), name.size().y + about.size().y + 20.), if able && !on { Sense::click() } else { Sense::hover() });
    if able && !on {
        ui.painter().rect_filled(rect.shrink2(vec2(0., 1.)), ROUND, tint(Color32::WHITE, 0.06 * hover(ui, &r)));
    }
    let dot = rect.left_center() + vec2(18., 0.);
    ui.painter().circle_stroke(dot, 8., egui::Stroke::new(1.5, if on { accent } else { LINE }));
    if on {
        ui.painter().circle_filled(dot, 4.5, accent);
    }
    let at = rect.min + vec2(38., 9.);
    let below = at + vec2(0., name.size().y + 2.);
    ui.painter().galley(at, name, color);
    ui.painter().galley(below, about, DIM);
    ui.painter().text(rect.right_center() - vec2(12., 0.), egui::Align2::RIGHT_CENTER, right, font(12.5), DIM);
    r.clicked()
}

impl App {
    pub fn open_models(&mut self) {
        self.picking = Models { kind: "chat", ..Models::default() };
        self.panel = Some(Panel::Models);
        self.send(json!({"op": "models"}));
    }

    pub fn models_said(&mut self, said: Value) {
        let (chat, coding) = (&said["now"]["chat"]["file"], &said["now"]["coding"]["file"]);
        if self.picking.both.is_none() {
            self.picking.both = Some(coding.is_null() || same(chat, coding));
        }
        self.picking.said = said;
    }

    pub fn models_panel(&mut self, ctx: &egui::Context) -> bool {
        let accent = if self.settings.theme == 0 { THEMES[2].1 } else { self.accent() };
        let (mut out, mut get) = (None, false);
        let p = &mut self.picking;
        let (shut, done) = modal(ctx, "models", 600., |ui| {
            let done = ui.horizontal(|ui| {
                ui.label(RichText::new("Models").font(bold(19.)));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| icon_button(ui, icons::CLOSE, "Close").clicked()).inner
            }).inner;
            if let Some(kind) = choose(ui, p.kind, &KINDS, accent) {
                p.kind = KINDS.iter().find(|k| k.0 == kind).map_or("chat", |k| k.0);
            }
            let image = p.kind == "image";
            let loading = p.said["loading"]["name"].as_str().map(str::to_owned);
            ui.label(RichText::new(if image { "It is loaded when a picture is made." } else { "Press one. The loaded model makes room for it, and your chats stay." }).size(12.5).color(DIM));
            if let Some(name) = &loading {
                let share = p.said["loading"]["percent"].as_f64().unwrap_or(0.) as f32;
                ui.label(RichText::new(format!("Loading {name} {share:.0}%")).font(bold(14.)));
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 5.), Sense::hover());
                ui.painter().rect_filled(rect, 2.5, RAISED2);
                ui.painter().rect_filled(Rect::from_min_size(rect.min, vec2(rect.width() * share / 100., rect.height())), 2.5, accent);
            }
            if let Some(problem) = p.said["problem"].as_str().filter(|w| !w.is_empty()) {
                ui.add(egui::Label::new(RichText::new(problem).size(13.).color(WARN)).wrap());
            }
            if !image && let Some(both) = &mut p.both {
                toggle(ui, both, "One model for chat and coding. Changing between them then takes no time", accent);
            }
            let both = p.both.unwrap_or(true);
            let now = &p.said["now"];
            let empty = vec![];
            let all = p.said[if image { "images" } else { "models" }].as_array().unwrap_or(&empty);
            let height = (ctx.content_rect().height() - 380.).clamp(150., 420.);
            egui::ScrollArea::vertical().max_height(height).min_scrolled_height(height).auto_shrink([false, false]).show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 0.;
                let mine = &now[p.kind];
                if let Some(name) = mine["name"].as_str().filter(|_| !all.iter().any(|m| same(&m["file"], &mine["file"]))) {
                    row(ui, name, "In use now", "", true, true, accent);
                }
                for m in all {
                    let on = same(&m["file"], &mine["file"]) && (image || !both || same(&now["chat"]["file"], &now["coding"]["file"]));
                    let why = m["why"].as_str();
                    let speed = match m["how"].as_str() { Some("fast") => "Fast here", Some("good") => "Good speed here", Some("slow") => "Slow here", _ => "" };
                    let about = why.map_or_else(|| {
                        let parts = [if on { "In use now" } else { "" }, if m["normal"] == true { "Normal model, not abliterated: it can refuse things" } else { "" }, speed, m["file"].as_str().unwrap_or_default()];
                        parts.into_iter().filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" · ")
                    }, str::to_owned);
                    if row(ui, m["name"].as_str().unwrap_or_default(), &about, &size(m["size"].as_f64().unwrap_or(0.)), on, why.is_none() && loading.is_none(), accent) {
                        let kinds = if image { json!(["image"]) } else if both { json!(["chat", "coding"]) } else { json!([p.kind]) };
                        out = Some(json!({"op": "models", "do": "use", "kinds": kinds, "file": m["file"]}));
                    }
                }
                if p.said["looking"] == true || p.said.is_null() {
                    ui.add_space(12.);
                    ui.label(RichText::new(if p.said["everywhere"] == true { "Looking through all drives. This can take a minute or two." } else { "Looking for models on your PC…" }).size(13.).color(DIM));
                } else if all.is_empty() {
                    ui.add_space(12.);
                    ui.label(RichText::new(if image { "No other picture model is here. Onyx draws with FLUX.2 klein 4B." } else { "No model was found in the usual places." }).size(13.).color(DIM));
                }
            });
            ui.horizontal(|ui| {
                let free = loading.is_none();
                if button(ui, "Search all drives", RAISED2, TEXT, None).clicked() && free {
                    out = Some(json!({"op": "models", "do": "everywhere"}));
                }
                if !image && button(ui, "Choose a file", RAISED2, TEXT, None).clicked() && free {
                    out = Some(json!({"op": "models", "do": "choose"}));
                }
                get = button(ui, "Download another", RAISED2, TEXT, None).clicked();
            });
            done
        });
        if get && let Err(problem) = crate::host::show_setup(&self.net.address()) {
            self.notice = problem;
        }
        if let Some(message) = out {
            self.send(message);
        }
        if shut || done {
            self.send(json!({"op": "models", "do": "shut"}));
        }
        shut || done
    }
}
