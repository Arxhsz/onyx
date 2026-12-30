//! Settings, the folder picker, the stats card and small questions.
use crate::{
    more::Sheet,
    app::{App, Panel},
    host::Level,
    icons,
    look::*,
    model::last_part,
};
use eframe::egui::{self, Align2, Color32, Key, Rect, RichText, Sense, Stroke, Ui, vec2};
use serde_json::json;

pub const CALM: Color32 = Color32::from_gray(0xF4);

pub fn number(n: u64) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i) % 3 == 0 {
            out.push(',');
        }
        out.push(c);
    }
    out
}

fn short(n: u64) -> String {
    match n {
        1_000_000.. => format!("{:.1}M", n as f64 / 1e6),
        1_000.. => format!("{:.1}K", n as f64 / 1e3),
        _ => n.to_string(),
    }
}

fn heading(ui: &mut Ui, words: &str) {
    ui.add_space(10.);
    ui.label(RichText::new(words).font(bold(12.5)).color(DIM));
}

pub fn modal<R>(ctx: &egui::Context, name: &str, width: f32, content: impl FnOnce(&mut Ui) -> R) -> (bool, R) {
    let id = egui::Id::unique(name);
    let t = ctx.animate_bool_with_time_and_easing(id.with("in"), true, 0.18, ease);
    let frame = egui::Frame::new().fill(Color32::from_rgb(0x16, 0x16, 0x18)).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(20);
    let out = egui::Modal::new(id).frame(frame).backdrop_color(Color32::from_black_alpha((150. * t) as u8)).show(ctx, |ui| {
        ui.multiply_opacity(t);
        ui.set_width(width.min(ctx.content_rect().width() - 70.));
        content(ui)
    });
    (out.should_close(), out.inner)
}

impl App {
    pub fn panels(&mut self, ctx: &egui::Context) {
        if self.stats_open {
            self.stats_card(ctx);
        }
        if let Some(id) = self.removing.clone() {
            let kept = id.strip_prefix("library/");
            let title = if kept.is_some() { "Remove from the Library?" } else { "Remove this picture?" };
            let (shut, answer) = ask(ctx, title, "The file stays on your PC in the 'removed' folder.", "Remove", CALM);
            if answer == Some(true) {
                self.send(match kept {
                    Some(id) => json!({"op": "libraryRemove", "id": id}),
                    None => json!({"op": "imageRemove", "id": id}),
                });
                self.viewer = None;
            }
            if shut || answer.is_some() {
                self.removing = None;
            }
        }
        let Some(panel) = self.panel.clone() else { return };
        let shut;
        match panel {
            Panel::Settings => shut = self.settings_panel(ctx),
            Panel::Tour(at) => shut = self.tour_panel(ctx, at),
            Panel::Folders => shut = self.folder_panel(ctx),
            Panel::More(sheet) => shut = self.more_panel(ctx, sheet),
            Panel::Many(what) => shut = self.many_panel(ctx, what),
            Panel::Memory => shut = self.memory_panel(ctx),
            Panel::MemoryClear => shut = self.clear_memory(ctx),
            Panel::Pictures => shut = self.pictures_panel(ctx),
            Panel::Personal => shut = self.personal_panel(ctx),
            Panel::Vault => {
                let accent = self.accent();
                let (closed, done) = modal(ctx, "vault", 560., |ui| self.vault.ui(ui, accent));
                shut = closed || done;
                if shut {
                    self.vault.leave();
                }
            }
            Panel::Rename { id, mut name } => {
                let (closed, done) = modal(ctx, "rename", 340., |ui| {
                    ui.label(RichText::new("Rename chat").font(bold(17.)));
                    let r = ui.add(egui::TextEdit::singleline(&mut name).font(font(15.)).background_color(MAIN).margin(vec2(12., 10.)).desired_width(ui.available_width()));
                    let enter = r.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter));
                    if ui.memory(|m| m.focused().is_none()) {
                        r.request_focus();
                    }
                    ui.add_space(4.);
                    two_buttons(ui, "Save", self.accent()).or(enter.then_some(true))
                });
                if done == Some(true) && !name.trim().is_empty() {
                    self.send(json!({"op": "rename", "threadId": id, "name": name.trim()}));
                }
                shut = closed || done.is_some();
                self.panel = Some(Panel::Rename { id, name });
            }
            Panel::Archive { id, name } => {
                let (closed, done) = ask(ctx, "Archive this chat?", &format!("\"{name}\" leaves the list on every device but is not deleted."), "Archive", CALM);
                if done == Some(true) {
                    self.send(json!({"op": "archive", "threadId": id}));
                }
                shut = closed || done.is_some();
            }
            Panel::Delete { id, name } => {
                let (closed, done) = ask(ctx, "Delete this chat?", &format!("\"{name}\" is deleted on every device, with the older versions of its messages. This cannot be undone. Its pictures and files stay in the Library."), "Delete", WARN);
                if done == Some(true) {
                    self.delete(&id);
                }
                shut = closed || done.is_some();
            }
            Panel::StopToEdit(item) => {
                let (closed, done) = ask(ctx, "Stop the reply first?", "A message can be changed once nothing is being written.", "Stop", CALM);
                if done == Some(true) {
                    self.stop();
                    self.working = false;
                    self.edit(item);
                }
                shut = closed || done.is_some();
            }
            Panel::SignOut => {
                let (closed, done) = ask(ctx, "Sign out on this PC?", "You'll need your passcode to come back.", "Sign out", CALM);
                if done == Some(true) {
                    self.vault.close();
                    self.net.sign_out();
                    self.thread = None;
                    self.settings.thread = None;
                    self.settings.save();
                    self.entries.clear();
                    self.above.clear();
                    self.chats.clear();
                    self.pictures.clear();
                }
                shut = closed || done.is_some();
            }
        }
        if shut {
            self.panel = None;
            self.focus_draft = true;
        }
    }

    fn settings_panel(&mut self, ctx: &egui::Context) -> bool {
        let accent = if self.settings.theme == 0 { THEMES[2].1 } else { self.accent() };
        let mut changed = false;
        let (shut, done) = modal(ctx, "settings", 440., |ui| {
            let mut done = false;
            ui.horizontal(|ui| {
                ui.label(RichText::new("Settings").font(bold(19.)));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| done = icon_button(ui, icons::CLOSE, "Close").clicked());
            });
            let height = (ctx.content_rect().height() - 150.).max(200.);
            egui::ScrollArea::vertical().max_height(height).min_scrolled_height(height).auto_shrink([false, true]).show(ui, |ui| {
                ui.set_max_width(ui.available_width() - 24.);
                ui.spacing_mut().item_spacing.y = 4.;
                if self.personal.is_some() {
                    heading(ui, "Personal");
                    if row(ui, Some(icons::EDIT), "Your name and instructions", "", false, 38.).clicked() {
                        self.open_personal();
                    }
                }
                if let Some(m) = &self.memory {
                    let about = if m.on { format!("{} note{}", m.all.len(), if m.all.len() == 1 { "" } else { "s" }) } else { "Off".into() };
                    if row(ui, Some(icons::MEMORY), "Memory", &about, false, 38.).clicked() {
                        self.notice.clear();
                        self.panel = Some(Panel::Memory);
                    }
                }
                heading(ui, "Abilities");
                for (icon, name, sheet) in [(icons::WRENCH, "Skills", Sheet::Skills), (icons::GLOBE, "MCP servers", Sheet::Apps), (icons::CLOCK, "Scheduled", Sheet::Tasks)] {
                    if row(ui, Some(icon), name, "", false, 38.).clicked() {
                        self.show_more(sheet);
                    }
                }
                heading(ui, "Passwords");
                if row(ui, Some(icons::LOCK), "Passwords, tokens and keys", "", false, 38.).clicked() {
                    self.panel = Some(Panel::Vault);
                }
                heading(ui, "Color");
                ui.horizontal(|ui| {
                    for (n, (name, color, _)) in THEMES.iter().enumerate() {
                        let (rect, r) = ui.allocate_exact_size(vec2(44., 44.), Sense::click());
                        let on = ui.ctx().animate_bool_with_time(r.id.with("on"), self.settings.theme == n, 0.16);
                        ui.painter().circle_filled(rect.center(), 14. + hover(ui, &r), *color);
                        ui.painter().circle_stroke(rect.center(), 18.5, Stroke::new(2., tint(*color, on)));
                        ui.painter().text(rect.center(), Align2::CENTER_CENTER, icons::CHECK, icon_font(12.), tint(Color32::BLACK, on));
                        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, name));
                        if r.on_hover_cursor(egui::CursorIcon::PointingHand).on_hover_text(*name).clicked() {
                            self.settings.theme = n;
                            changed = true;
                        }
                    }
                });
                heading(ui, "Animations");
                if toggle(ui, &mut self.settings.motion, "Animations", accent) {
                    changed = true;
                    crate::win::set_calm(!self.settings.motion);
                }
                ui.label(RichText::new("Moving dots, the light on the working text and effects. They play even when Windows' own animation effects are off.").size(12.5).color(DIM));
                heading(ui, "Access");
                changed |= toggle(ui, &mut self.settings.new_full, "New chats start with Full PC", accent);
                ui.label(RichText::new("Folder asks before leaving the chat's folder. Full PC runs everything on your PC without asking.").size(12.5).color(DIM));
                if self.rights.is_object() {
                    let mut rights = self.rights.clone();
                    ui.add_space(6.);
                    ui.label(RichText::new("Ask before it buys, sends or deletes in its browser").size(14.));
                    if let Some(to) = crate::more::choose(ui, rights["browser"].as_str().unwrap_or("folder"), &[("folder", "Not in Full PC"), ("always", "Always"), ("never", "Never")], accent) {
                        rights["browser"] = serde_json::json!(to);
                    }
                    for (key, name) in [("web", "Search the web and open pages"), ("helpers", "Start sub-agents for parts of a task")] {
                        let mut on = rights[key] != false;
                        if toggle(ui, &mut on, name, accent) {
                            rights[key] = serde_json::json!(on);
                        }
                    }
                    ui.label(RichText::new("These apply on all your devices, from the next message on.").size(12.5).color(DIM));
                    if rights["admin"].is_string() {
                        heading(ui, "Full PC does without asking");
                        for (key, name) in [("delete", "Delete files"), ("install", "Install and remove programs"), ("system", "Change Windows settings"), ("close", "Close programs, restart, shut down"), ("control", "Use the mouse and keyboard")] {
                            let mut on = rights[key] != false;
                            if toggle(ui, &mut on, name, accent) {
                                rights[key] = serde_json::json!(on);
                            }
                        }
                        ui.label(RichText::new("Switched off, it asks you first. A command is judged by its words, so this does not stop a script that does it later. For chats on the PC.").size(12.5).color(DIM));
                        ui.add_space(6.);
                        ui.label(RichText::new("Administrator rights in Full PC").size(14.));
                        let now = rights["admin"].as_str().unwrap_or("off").to_owned();
                        let give = |app: &mut Self, to: &str| {
                            app.send(serde_json::json!({"op": "settings", "rights": {"admin": to}}));
                            app.admin_wanted = None;
                        };
                        if let Some(to) = crate::more::choose(ui, &now, &[("off", "Off"), ("ask", "Ask each time"), ("free", "Without asking")], accent) {
                            if to == "off" || now == "free" { give(self, &to) } else { self.admin_wanted = Some(to) }
                        }
                        ui.label(RichText::new("The AI runs commands as administrator without a Windows prompt. Turning off protection, erasing disks and changing accounts always asks. Every command is written down on the PC.").size(12.5).color(DIM));
                        if let Some(to) = self.admin_wanted.clone() {
                            egui::Frame::new().fill(crate::look::RAISED2).corner_radius(12).inner_margin(12).show(ui, |ui| {
                                ui.label(RichText::new(format!("The AI can then change everything on the PC, and a web page or file that tricks it could too. Programs that run under your account could also use the helper.{}",
                                    if now == "off" { " Windows asks once on the PC. Click Yes there." } else { "" })).size(13.));
                                ui.horizontal(|ui| {
                                    if crate::look::button(ui, if to == "free" { "Allow without asking" } else { "Allow, ask each time" }, accent, Color32::BLACK, None).clicked() { give(self, &to); }
                                    if crate::look::button(ui, "Cancel", Color32::TRANSPARENT, DIM, None).clicked() { self.admin_wanted = None; }
                                });
                            });
                        }
                    }
                    if rights != self.rights {
                        let mut send = rights.clone();
                        send.as_object_mut().map(|r| r.remove("admin")); // has its own question
                        self.send(serde_json::json!({"op": "settings", "rights": send}));
                        self.rights = rights;
                    }
                }
                heading(ui, "Location");
                if toggle(ui, &mut self.settings.location, "Share this PC's location", accent) {
                    changed = true;
                    self.send(crate::place::share(self.settings.location));
                }
                ui.label(RichText::new("The AI can look up where you are when a question needs it, such as the weather. Windows has to allow it too, under Privacy & security, Location. The position is forgotten after six hours, but what the AI looked up stays in that chat.").size(12.5).color(DIM));
                heading(ui, "Let Onyx control this computer");
                let (host, level) = (self.net.host.clone(), self.net.host.level());
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 6.;
                    for (to, name) in [(Level::Off, "Off"), (Level::Ask, "Ask"), (Level::Full, "Full")] {
                        let on = level == to;
                        if button(ui, name, if on { self.accent() } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, None).clicked() && !on {
                            self.full_control = to == Level::Full; // explained first
                            if to != Level::Full {
                                host.set_level(to);
                            }
                        }
                    }
                });
                let words = if self.full_control {
                    "Full lets every chat with full access run commands, read and change files, and use the mouse and keyboard on this computer without asking."
                } else {
                    match level {
                        Level::Off => "No chat can use this computer.",
                        Level::Ask => "You approve every action first, on any of your devices. A sign with a Stop button shows while it is used.",
                        Level::Full => "Chats with full access use this computer without asking. A sign with a Stop button shows while it is used.",
                    }
                };
                ui.label(RichText::new(words).size(12.5).color(if self.full_control { TEXT } else { DIM }));
                if self.full_control {
                    ui.horizontal(|ui| {
                        if button(ui, "Switch on Full", RAISED2, WARN, None).clicked() {
                            host.set_level(Level::Full);
                            self.full_control = false;
                        }
                        if button(ui, "Cancel", RAISED2, TEXT, None).clicked() {
                            self.full_control = false;
                        }
                    });
                }
                if let Some(doing) = host.doing() {
                    ui.horizontal(|ui| {
                        if button(ui, "Stop", RAISED2, WARN, None).clicked() {
                            host.stop();
                        }
                        ui.add(egui::Label::new(RichText::new(doing).size(12.5).color(DIM)).truncate());
                    });
                }
                heading(ui, "Models and help");
                ui.horizontal(|ui| {
                    if button(ui, "Models and setup", RAISED2, TEXT, None).clicked()
                        && let Err(problem) = crate::host::show_setup(&self.net.address())
                    {
                        self.notice = problem;
                    }
                    if button(ui, "Tour", RAISED2, TEXT, None).clicked() {
                        self.panel = Some(Panel::Tour(0));
                    }
                    if crate::update::possible() && self.release.is_none() && button(ui, "Look for updates", RAISED2, TEXT, None).clicked() {
                        self.net.look_for_update();
                        self.panel = None;
                    }
                });
                if self.release.is_some() {
                    self.update_card(ui);
                }
                heading(ui, "Alerts while another window is in front");
                changed |= toggle(ui, &mut self.settings.approvals, "Approvals and questions", accent);
                changed |= toggle(ui, &mut self.settings.replies, "Finished replies and pictures", accent);
                changed |= toggle(ui, &mut self.settings.details, "Show what it says", accent);
                heading(ui, "Onyx on your PC");
                match self.at_work.clone() {
                    None if self.online => {
                        ui.horizontal(|ui| {
                            for (name, color, restart) in [("Restart Onyx", TEXT, true), ("Shut down Onyx", WARN, false)] {
                                if button(ui, name, RAISED2, color, None).clicked() {
                                    self.restarting = restart;
                                    self.net.at_work();
                                }
                            }
                        });
                        ui.label(RichText::new("Restart helps when the model stands still. Shutting down frees the memory and the graphics card, for games for example. Any device can start it again.").size(12.5).color(DIM));
                    }
                    None => {
                        if button(ui, "Start Onyx", self.accent(), Color32::BLACK, None).clicked() {
                            self.net.set_power(true, "now", false);
                        }
                    }
                    Some(names) => {
                        let ask = if names.is_empty() { if self.restarting { "Restart Onyx? It comes back by itself, usually in less than a minute." } else { "Shut down Onyx on all your devices?" }.to_owned() } else { format!("Still working: {}", names.join(", ")) };
                        ui.label(RichText::new(ask).size(14.));
                        ui.horizontal(|ui| {
                            let mut shut = None;
                            if !names.is_empty() && button(ui, "When they finish", RAISED2, TEXT, None).clicked() {
                                shut = Some("done");
                            }
                            if button(ui, match (names.is_empty(), self.restarting) { (true, false) => "Shut down", (true, true) => "Restart", (false, false) => "Stop them and shut down", _ => "Stop them and restart" }, RAISED2, WARN, None).clicked() {
                                shut = Some("now");
                            }
                            if let Some(when) = shut {
                                self.net.set_power(false, when, self.restarting);
                            }
                            if button(ui, "Cancel", RAISED2, TEXT, None).clicked() || shut.is_some() {
                                self.at_work = None;
                            }
                        });
                    }
                }
                heading(ui, "Sounds");
                changed |= toggle(ui, &mut self.settings.sounds, "Alert sounds", accent);
                if self.settings.sounds {
                    for (sound, name) in crate::alerts::SOUNDS {
                        let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 38.), Sense::hover());
                        let place = |min| egui::UiBuilder::new().max_rect(egui::Rect::from_min_max(min, rect.max));
                        let mut part = ui.new_child(place(rect.min + vec2(14., 0.)).id_salt(name));
                        changed |= toggle(&mut part, &mut self.settings.each[sound as usize], name, accent);
                        let mut part = ui.new_child(place(rect.right_top() + vec2(-86., 4.)).id_salt((name, "play")));
                        if icon_button_in(&mut part, icons::PLAY, "Hear it", 30., Color32::TRANSPARENT, DIM).clicked() {
                            crate::alerts::play(sound, false);
                        }
                    }
                    changed |= toggle(ui, &mut self.settings.in_app, "Quiet sounds for the chat on screen", accent);
                }
                changed |= toggle(ui, &mut self.settings.voice_sounds, "When the microphone opens and closes", accent);
                if let Some(chosen) = self.default_model.clone() {
                    heading(ui, "Default model");
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 6.;
                        for (id, name) in [("last", "Last used"), ("chat", "Chat"), ("coding", "Coding")] {
                            let on = chosen == id;
                            if button(ui, name, if on { self.accent() } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, None).clicked() {
                                self.default_model = Some(id.into());
                                self.send(json!({"op": "settings", "defaultModel": id}));
                            }
                        }
                    });
                    ui.label(RichText::new("New chats use it, on all your devices.").size(12.5).color(DIM));
                }
                if let Some(chosen) = self.voice.clone() {
                    heading(ui, "Voice");
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 6.;
                        for (id, name) in [("female", "Female"), ("male", "Male")] {
                            let on = chosen == id;
                            if button(ui, name, if on { self.accent() } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, None).clicked() {
                                self.voice = Some(id.into());
                                self.send(json!({"op": "settings", "voice": id}));
                            }
                        }
                    });
                    ui.label(RichText::new("Reads the answers in voice mode, on all your devices.").size(12.5).color(DIM));
                }
                if let Some(chosen) = self.think_default.clone() {
                    heading(ui, "Thinking in Chat");
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 6.;
                        for (id, name, _) in crate::chat::THINK {
                            let on = chosen == id;
                            if button(ui, name, if on { self.accent() } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, None).clicked() {
                                self.think_default = Some(id.into());
                                self.send(json!({"op": "settings", "think": id}));
                            }
                        }
                    });
                    ui.label(RichText::new("For chats without a choice of their own. You can switch in the message box.").size(12.5).color(DIM));
                }
                heading(ui, "Typing");
                if toggle(ui, &mut self.settings.spelling, "Check and correct spelling", accent) {
                    changed = true;
                    self.spell.off();
                }
                ui.label(RichText::new("Windows' own spelling, on this computer. Right-click a marked word for other words.").size(12.5).color(DIM));
                heading(ui, "Keys");
                for (keys, about) in [("Ctrl N", "New chat"), ("Ctrl K", "Search chats"), ("Ctrl B", "Show or hide the chats"), ("Ctrl +  Ctrl -", "Bigger or smaller"), ("Shift Enter", "New line"), ("Esc", "Stop the reply")] {
                    ui.horizontal(|ui| {
                        let (rect, _) = ui.allocate_exact_size(vec2(110., 20.), Sense::hover());
                        ui.painter().text(rect.left_center(), Align2::LEFT_CENTER, keys, font(13.), TEXT);
                        ui.label(RichText::new(about).size(13.).color(DIM));
                    });
                }
                heading(ui, "Your PC");
                let state = if self.online { "Connected" } else { "Not reachable" };
                ui.label(RichText::new(format!("{state} at {}", self.net.address())).size(13.));
                ui.add_space(6.);
                if button(ui, "Sign out", RAISED2, WARN, None).clicked() {
                    self.panel = Some(Panel::SignOut);
                }
            });
            done
        });
        if changed {
            self.settings.save();
        }
        (shut || done) && self.panel == Some(Panel::Settings)
    }

    fn personal_panel(&mut self, ctx: &egui::Context) -> bool {
        let (shut, done) = modal(ctx, "personal", 520., |ui| {
            ui.label(RichText::new("Personal").font(bold(19.)));
            ui.label(RichText::new("All of it is optional. It is kept on your PC, the same on every device, and counts from your next message on.").size(12.5).color(DIM));
            let height = (ctx.content_rect().height() - 220.).max(180.);
            let p = &mut self.personal_draft;
            egui::ScrollArea::vertical().max_height(height).auto_shrink([false, true]).show(ui, |ui| {
                ui.set_max_width(ui.available_width() - 24.);
                ui.spacing_mut().item_spacing.y = 6.;
                let fields = [
                    ("Your name", "", &mut p.name, 60, 1),
                    ("About you", "What it should know about you", &mut p.about, 1000, 3),
                    ("Instructions for every chat", "How it should answer", &mut p.all, 8000, 4),
                    ("Only in Chat", "", &mut p.chat, 8000, 2),
                    ("Only in Coding", "", &mut p.coding, 8000, 2),
                ];
                for (name, hint, text, most, rows) in fields {
                    let used = text.chars().count();
                    heading(ui, &if used * 10 > most * 8 { format!("{name}  ·  {} of {}", number(used as u64), number(most as u64)) } else { name.to_owned() });
                    let edit = if rows == 1 { egui::TextEdit::singleline(text) } else { egui::TextEdit::multiline(text).desired_rows(rows) };
                    ui.add(edit.id_salt(name).char_limit(most).hint_text(RichText::new(hint).color(DIM)).font(font(14.)).background_color(MAIN).margin(vec2(12., 9.)).desired_width(f32::INFINITY));
                }
            });
            ui.add_space(8.);
            two_buttons(ui, "Save", self.accent())
        });
        if done == Some(true) {
            if !self.online {
                self.notice = "Not connected to your PC, so it was not saved.".into();
            } else if self.personal.as_ref() != Some(&self.personal_draft) {
                let p = self.personal_draft.clone();
                self.send(json!({"op": "personalSet", "name": p.name.trim(), "about": p.about.trim(), "all": p.all.trim(), "chat": p.chat.trim(), "coding": p.coding.trim()}));
                self.personal = Some(p);
            }
        }
        // a click beside it does not throw away what was typed
        done.is_some() || (shut && !ctx.input(|i| i.pointer.any_click()))
    }

    fn folder_panel(&mut self, ctx: &egui::Context) -> bool {
        let (mut go, mut start, mut pin) = (None, None, None);
        let pinned = self.pins.as_ref().map(|p| p.folders.clone());
        let before = self.folders.as_ref().and_then(|f| f.home.clone());
        let mut home = before.clone();
        let (shut, done) = modal(ctx, "folders", 480., |ui| {
            let mut done = false;
            ui.horizontal(|ui| {
                ui.label(RichText::new("Where should it work?").font(bold(19.)));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| done = icon_button(ui, icons::CLOSE, "Close").clicked());
            });
            if !self.homes.is_empty() {
                ui.horizontal_wrapped(|ui| {
                    ui.spacing_mut().item_spacing.x = 6.;
                    let others = self.homes.iter().map(|h| (Some(h.id.clone()), h.name.as_str(), h.online));
                    for (id, name, online) in [(None, "PC with the models", true)].into_iter().chain(others) {
                        let on = home == id;
                        let words = if online { name.to_owned() } else { format!("{name} (offline)") };
                        let r = ui.add_enabled_ui(online, |ui| button(ui, &words, if on { self.accent() } else { RAISED2 }, if on { Color32::BLACK } else { TEXT }, None)).inner;
                        if r.clicked() {
                            home = id;
                        }
                    }
                });
            }
            let height = (ctx.content_rect().height() - 300.).clamp(120., 380.);
            let Some(here) = &self.folders else {
                let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), height), Sense::hover());
                spinner(ui, rect.center(), 10., DIM);
                return done;
            };
            egui::ScrollArea::vertical().id_salt(&here.path).max_height(height).min_scrolled_height(height).auto_shrink([false, false]).show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 0.;
                let arrive = ui.ctx().animate_bool_with_time(egui::Id::unique(("folder", &here.path)), true, 0.18);
                ui.multiply_opacity(arrive);
                if let Some(parent) = &here.parent && row(ui, Some(icons::LEFT), "Back", "", false, 38.).clicked() {
                    go = Some(parent.clone());
                }
                // pinned ones first; they are folders of the PC with the models
                let pinned = pinned.as_deref().filter(|_| here.home.is_none());
                let mut pins = |ui: &mut Ui, r: &egui::Response, f: &String| -> bool {
                    let Some(pinned) = pinned else { return false };
                    let on = pinned.contains(f);
                    let clicked = row_end(ui, r, if on { icons::PINNED } else { icons::PIN }, if on { "Unpin" } else { "Pin" }, on);
                    if clicked {
                        pin = Some((f.clone(), !on));
                    }
                    clicked
                };
                let top = here.path.is_empty();
                for f in pinned.into_iter().flatten().filter(|_| top) {
                    let r = row(ui, Some(icons::FOLDER), last_part(f), f, false, 38.);
                    if !pins(ui, &r, f) && r.clicked() {
                        go = Some(f.clone());
                    }
                }
                for f in here.shortcuts.iter().filter(|f| !pinned.is_some_and(|p| p.contains(f))) {
                    if row(ui, Some(icons::STAR), last_part(f), f, false, 38.).clicked() {
                        go = Some(f.clone());
                    }
                }
                for f in &here.folders {
                    let r = row(ui, Some(if top { icons::DRIVE } else { icons::FOLDER }), if top { f } else { last_part(f) }, "", false, 38.);
                    if !(!top && pins(ui, &r, f)) && r.clicked() {
                        go = Some(f.clone());
                    }
                }
            });
            ui.add(egui::Label::new(RichText::new(if here.path.is_empty() { "Pick a folder" } else { &here.path }).size(12.5).color(DIM)).truncate());
            let ready = !here.path.is_empty();
            ui.add_enabled_ui(ready, |ui| {
                if button(ui, "Start chat here", self.accent(), Color32::BLACK, Some(ui.available_width())).clicked() {
                    start = Some(here.path.clone());
                }
            });
            done
        });
        if let Some((path, on)) = pin {
            self.pin("folder", &path, on);
        }
        if home != before {
            self.folders = Some(crate::app::Folders { home: home.clone(), ..Default::default() });
            go = Some(String::new());
        }
        if let Some(path) = go {
            let mut message = json!({"op": "dirs", "path": path});
            if let Some(h) = &home {
                message["home"] = json!(h);
            }
            self.send(message);
        }
        if let Some(path) = &start {
            self.new_chat_on(Some(path), home.as_deref());
        }
        shut || done || start.is_some()
    }

    fn stats_card(&mut self, ctx: &egui::Context) {
        let t = ctx.animate_bool_with_time_and_easing(egui::Id::unique("stats in"), true, 0.18, ease);
        let mut shut = false;
        egui::Area::new(egui::Id::unique("stats")).anchor(Align2::RIGHT_TOP, vec2(-12., 54. + crate::frame::BAR)).order(egui::Order::Foreground).show(ctx, |ui| {
            egui::Frame::new().fill(Color32::from_rgb(0x16, 0x16, 0x18)).corner_radius(12).stroke(Stroke::new(1., LINE)).inner_margin(14).show(ui, |ui| {
                ui.multiply_opacity(t);
                ui.set_width(270.);
                ui.spacing_mut().item_spacing.y = 7.;
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Stats").font(bold(15.)));
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| shut = icon_button_in(ui, icons::CLOSE, "Close", 26., Color32::TRANSPARENT, DIM).clicked());
                });
                let accent = self.accent();
                let detailed = context_rows(ui, &self.context);
                match &self.usage {
                    Some(u) => {
                        if !detailed {
                            stat(ui, "Context", format!("{} / {}", short(u.context), short(u.window)), Some(u.context as f64 / u.window.max(1) as f64), accent);
                        }
                        stat(ui, "Last reply", format!("{} tokens", number(u.last_out)), None, accent);
                        stat(ui, "Chat total", format!("{} in · {} out", short(u.total_in), short(u.total_out)), None, accent);
                    }
                    None if !detailed => stat(ui, "Tokens", "after the next reply".into(), None, accent),
                    None => {}
                }
                ui.separator();
                let s = &self.stats;
                let n = |k: &str| s[k].as_f64();
                let speed = if s["busy"] != true { "Idle".into() } else { self.speed.map_or("Reading…".into(), |v| format!("{v:.1} tokens/s")) };
                stat(ui, "Writing speed", speed, None, accent);
                if let Some(v) = n("gpu") {
                    stat(ui, "GPU", format!("{v:.0}%"), Some(v / 100.), accent);
                }
                if let (Some(a), Some(b)) = (n("vramUsed"), n("vramTotal")) {
                    stat(ui, "GPU memory", format!("{:.1} of {:.1} GB", a / 1024., b / 1024.), Some(a / b), accent);
                }
                if let Some(v) = n("temperature") {
                    stat(ui, "GPU temperature", format!("{v:.0} °C"), None, accent);
                }
                if let Some(v) = n("cpu") {
                    stat(ui, "CPU", format!("{v:.0}%"), Some(v / 100.), accent);
                }
                if let (Some(a), Some(b)) = (n("ramUsed"), n("ramTotal")) {
                    stat(ui, "Memory", format!("{a:.1} of {b:.1} GB"), Some(a / b), accent);
                }
            });
        });
        if shut {
            self.stats_open = false;
        }
    }
}

fn stat(ui: &mut Ui, label: &str, value: String, part: Option<f64>, accent: Color32) {
    ui.horizontal(|ui| {
        ui.label(RichText::new(label).size(13.).color(DIM));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| ui.label(RichText::new(value).size(13.)));
    });
    if let Some(p) = part {
        let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 4.), Sense::hover());
        let p = ui.ctx().animate_value_with_time(r.id, p.clamp(0., 1.) as f32, 0.5);
        ui.painter().rect_filled(rect, 2, RAISED2);
        ui.painter().rect_filled(Rect::from_min_size(rect.min, vec2(rect.width() * p, 4.)), 2, accent);
    }
}

fn part_color(id: &str) -> Color32 {
    match id {
        "system" => Color32::from_rgb(0x8A, 0x8F, 0x98),
        "tools" => Color32::from_rgb(0xA7, 0x8B, 0xFA),
        "files" => Color32::from_rgb(0xF5, 0xB8, 0x3D),
        "user" => Color32::from_rgb(0x3B, 0x9D, 0xFF),
        "replies" => Color32::from_rgb(0x35, 0xD0, 0x7F),
        "results" => Color32::from_rgb(0xF2, 0x7F, 0x5B),
        "images" => Color32::from_rgb(0xF7, 0x83, 0xC6),
        "summary" => Color32::from_rgb(0x4F, 0xC9, 0xD4),
        _ => Color32::from_rgb(0xC9, 0xC9, 0xB0),
    }
}

/// What fills the chat's memory, part by part. False when the PC did not say.
fn context_rows(ui: &mut Ui, context: &serde_json::Value) -> bool {
    let parts: Vec<(&str, &str, u64)> = context["parts"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|p| Some((p["id"].as_str()?, p["name"].as_str().or(p["id"].as_str())?, p["tokens"].as_f64()? as u64)))
        .filter(|p| p.2 > 0)
        .collect();
    let window = context["window"].as_f64().unwrap_or(0.) as u64;
    if parts.is_empty() || window == 0 {
        return false;
    }
    let used = context["used"].as_f64().map_or_else(|| parts.iter().map(|p| p.2).sum(), |u| u as u64);
    let share = |n: u64| n as f64 / window as f64;
    let percent = |n: u64| if n > 0 && share(n) < 0.01 { "<1%".into() } else { format!("{:.0}%", share(n) * 100.) };
    ui.horizontal(|ui| {
        ui.label(RichText::new("Context").size(13.).color(DIM));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| ui.label(RichText::new(format!("{} of {}  ·  {}", short(used), short(window), percent(used))).size(13.)));
    });
    let (rect, r) = ui.allocate_exact_size(vec2(ui.available_width(), 10.), Sense::hover());
    let grow = ui.ctx().animate_bool_with_time_and_easing(r.id.with("grow"), true, 0.45, ease);
    ui.painter().rect_filled(rect, 5, RAISED2);
    let mut x = rect.left();
    for (id, _, tokens) in &parts {
        // even a tiny part stays visible
        let wide = (rect.width() * share(*tokens) as f32 * grow).max(2.).min(rect.right() - x);
        ui.painter().with_clip_rect(Rect::from_min_size(egui::pos2(x, rect.top()), vec2((wide - 1.).max(0.), 10.))).rect_filled(rect, 5, part_color(id));
        x += wide;
    }
    let free = window.saturating_sub(used);
    ui.scope(|ui| {
        ui.spacing_mut().item_spacing.y = 3.;
        for (id, name, tokens) in parts.iter().copied().chain([("", "Free space", free)]) {
            let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 18.), Sense::hover());
            let color = if id.is_empty() { RAISED2 } else { part_color(id) };
            ui.painter().rect_filled(Rect::from_center_size(egui::pos2(rect.left() + 5., rect.center().y), vec2(10., 10.)), 3, color);
            let g = line(ui, name, font(13.), if id.is_empty() { DIM } else { TEXT }, rect.width() - 120.);
            ui.painter().galley(egui::pos2(rect.left() + 18., rect.center().y - g.size().y / 2.), g, TEXT);
            ui.painter().text(rect.right_center() - vec2(44., 0.), Align2::RIGHT_CENTER, short(tokens), font(13.), DIM);
            ui.painter().text(rect.right_center(), Align2::RIGHT_CENTER, percent(tokens), font(13.), TEXT);
        }
    });
    if let Some(limit) = context["compactsAt"].as_f64() {
        let left = (limit as u64).saturating_sub(used);
        let words = if left == 0 { "Gets summarized with the next message".into() } else { format!("{} left until it is summarized", short(left)) };
        ui.label(RichText::new(words).size(12.5).color(DIM));
    }
    true
}

pub fn two_buttons(ui: &mut Ui, yes: &str, fill: Color32) -> Option<bool> {
    let mut out = None;
    ui.horizontal(|ui| {
        let half = (ui.available_width() - 8.) / 2.;
        if button(ui, "Cancel", RAISED2, TEXT, Some(half)).clicked() {
            out = Some(false);
        }
        if button(ui, yes, fill, Color32::BLACK, Some(half)).clicked() {
            out = Some(true);
        }
    });
    out
}

pub fn ask(ctx: &egui::Context, title: &str, words: &str, yes: &str, fill: Color32) -> (bool, Option<bool>) {
    modal(ctx, title, 340., |ui| {
        ui.label(RichText::new(title).font(bold(17.)));
        ui.label(RichText::new(words).size(14.).color(DIM));
        ui.add_space(6.);
        two_buttons(ui, yes, fill)
    })
}
