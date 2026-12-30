//! The coder's browser next to the chat: live pictures of the page on the PC, and mouse and keyboard while you have the controls.
//! The messages are in DELIGHT.md, 17. The pane only knows how to draw itself; what it wants to say comes back from `show`.
use crate::{icons, look::*};
use eframe::egui::{self, Align2, Color32, Event, Key, Modifiers, PointerButton, Pos2, Rect, Sense, Ui, UiBuilder, pos2, vec2};
use serde_json::{Value, json};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering::Relaxed},
    },
    time::{Duration, Instant},
};

const FORWARD: char = '\u{E72A}';
const RELOAD: char = '\u{E72C}';
const LOCK: char = '\u{E72E}';

/// How to reach the PC: `Net::watch` gives it.
#[derive(Clone)]
pub struct Watch {
    pub agent: ureq::Agent,
    pub base: String,
    pub cookie: String,
}

/// What the thread that fetches the pictures shares with the window.
#[derive(Default)]
struct Feed {
    shown: AtomicBool, // the pane is on screen; without that the PC stops making pictures
    ended: AtomicBool,
    picture: Mutex<Option<egui::ColorImage>>,
}

impl Feed {
    fn run(&self, watch: Watch, path: String, ctx: egui::Context) {
        let (mut after, mut first) = (0u64, true);
        while !self.ended.load(Relaxed) {
            if !self.shown.load(Relaxed) {
                std::thread::sleep(Duration::from_millis(150));
                continue;
            }
            let reply = watch.agent.get(format!("{}{path}&after={after}", watch.base)).header("Cookie", &watch.cookie).config().http_status_as_error(false).timeout_global(Some(Duration::from_secs(30))).build().call();
            let mut wait = true;
            if let Ok(mut reply) = reply {
                let number = reply.headers().get("X-Frame").and_then(|v| v.to_str().ok()?.parse().ok());
                match (reply.status().as_u16(), number) {
                    (200, Some(n)) => {
                        let picture = reply.body_mut().read_to_vec().ok().and_then(|d| image::load_from_memory(&d).ok());
                        if let Some(p) = picture {
                            let p = p.into_rgba8();
                            *self.picture.lock().unwrap() = Some(egui::ColorImage::from_rgba_unmultiplied([p.width() as usize, p.height() as usize], &p));
                            ctx.request_repaint();
                            (after, wait, first) = (n, false, false);
                        }
                    }
                    (204, _) => wait = false,
                    _ => after = 0,
                }
            }
            if wait {
                std::thread::sleep(Duration::from_millis(if first { 300 } else { 1000 }));
            }
        }
    }
}

#[derive(Default)]
pub struct Pane {
    pub desk: crate::desk::Desk,
    thread: String,
    state: Value,
    feed: Option<Arc<Feed>>,
    texture: Option<egui::TextureHandle>,
    address: String,
    typing: bool, // in the address field
    held: bool,
    hint: Option<Instant>, // when somebody clicked without having the controls
    moved: Option<Instant>,
    last: Pos2,
    wheel: egui::Vec2,
    wheeled: Option<Instant>,
    sized: (u32, u32),
    resized: Option<Instant>,
}

impl Drop for Pane {
    fn drop(&mut self) {
        self.leave();
    }
}

impl Pane {
    /// A message of type "browser". Messages about other chats than the one on screen may come in too.
    pub fn receive(&mut self, message: &Value) {
        if message["threadId"].as_str() != Some(&self.thread) {
            self.leave();
            self.thread = message["threadId"].as_str().unwrap_or_default().to_owned();
        }
        if message["open"] != true {
            let thread = std::mem::take(&mut self.thread);
            self.leave();
            self.thread = thread;
            self.state = Value::Null;
            return;
        }
        if !self.typing {
            self.address = message["url"].as_str().unwrap_or_default().to_owned();
        }
        self.state = message.clone();
    }

    /// Whether this chat has a browser on the PC.
    pub fn open(&self, thread: &str) -> bool {
        self.thread == thread && self.state["open"] == true
    }

    /// The AI is doing something in the browser right now, or waits for it: a reason to point at the pane while it is closed.
    pub fn busy(&self, thread: &str) -> bool {
        self.open(thread) && (self.is("wants") || !self.words("doing").is_empty())
    }

    /// Call this whenever the pane is not drawn.
    pub fn hide(&mut self) {
        if let Some(feed) = &self.feed {
            feed.shown.store(false, Relaxed);
        }
    }

    fn leave(&mut self) {
        if let Some(feed) = self.feed.take() {
            feed.ended.store(true, Relaxed);
        }
        (self.texture, self.held, self.typing, self.sized) = (None, false, false, (0, 0));
    }

    fn is(&self, key: &str) -> bool {
        self.state[key] == true
    }

    fn words(&self, key: &str) -> &str {
        self.state[key].as_str().unwrap_or_default()
    }

    /// Draws the pane for this chat and returns the messages to send. `closed` becomes true when the user puts it away.
    pub fn show(&mut self, ui: &mut Ui, thread: &str, accent: Color32, working: bool, agents: &[Value], watch: impl Fn() -> Watch, closed: &mut bool) -> Vec<Value> {
        let mut out = Vec::new();
        if self.thread != thread {
            self.leave();
            (self.thread, self.state, self.address) = (thread.to_owned(), Value::Null, String::new());
            out.push(json!({"op": "browser", "threadId": thread, "do": "state"}));
        }
        self.desk.chat(thread);
        let all = ui.max_rect();
        ui.painter().rect_filled(all, 0, SIDE);
        ui.painter().vline(all.left(), all.y_range(), egui::Stroke::new(1., LINE));
        self.desk.tabs(ui, Rect::from_min_size(all.min + vec2(10., 8.), vec2(all.width() - 16., 34.)), &self.state, working, agents.iter().filter(|h| crate::desk::runs(h)).count(), closed, &mut out);
        let all = Rect::from_min_max(all.min + vec2(0., 40.), all.max);
        if self.desk.shown != crate::desk::Tab::Page {
            self.hide();
            self.typing = false;
            self.desk.body(ui, Rect::from_min_max(all.min + vec2(10., 10.), all.max - vec2(10., 10.)), working, agents, watch, &mut out);
            return out;
        }
        let say = |what: &str| json!({"op": "browser", "threadId": thread, "do": what});
        let open = self.is("open");
        if open && self.feed.is_none() {
            let (feed, ctx, path) = (Arc::new(Feed::default()), ui.ctx().clone(), format!("/browser/frame?threadId={}", encode(thread)));
            let (worker, watch) = (feed.clone(), watch());
            std::thread::spawn(move || worker.run(watch, path, ctx));
            self.feed = Some(feed);
        }
        if let Some(feed) = &self.feed {
            feed.shown.store(true, Relaxed);
            if let Some(picture) = feed.picture.lock().unwrap().take() {
                match &mut self.texture {
                    Some(t) => t.set(picture, egui::TextureOptions::LINEAR),
                    None => self.texture = Some(ui.ctx().load_texture("browser", picture, egui::TextureOptions::LINEAR)),
                }
            }
        }

        let mine = self.is("yours");
        let mut top = ui.new_child(UiBuilder::new().id_salt("browser bar").max_rect(Rect::from_min_size(all.min + vec2(10., 8.), vec2(all.width() - 20., 36.))));
        top.horizontal_centered(|ui| {
            ui.spacing_mut().item_spacing.x = 0.;
            for (icon, tip, what, on) in [(icons::LEFT, "Back", "back", self.is("canBack")), (FORWARD, "Forward", "forward", self.is("canForward"))] {
                if ui.add_enabled_ui(on, |ui| icon_button_in(ui, icon, tip, 32., Color32::TRANSPARENT, if on { TEXT } else { DIM })).inner.clicked() {
                    out.push(say(what));
                }
            }
            ui.add_space(6.);
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.spacing_mut().item_spacing.x = 6.;
                // one field like the message box: a lock, the address, and reload at its end
                let (rect, over) = ui.allocate_exact_size(vec2(ui.available_width(), 34.), Sense::hover());
                let lit = ui.ctx().animate_bool_with_time(over.id.with("lit"), self.typing, 0.15);
                ui.painter().rect(rect, 12, RAISED, egui::Stroke::new(1., LINE.lerp_to_gamma(Color32::from_gray(0x55), lit)), egui::StrokeKind::Inside);
                let safe = self.words("url").starts_with("https://");
                ui.painter().text(pos2(rect.left() + 18., rect.center().y), Align2::CENTER_CENTER, if safe { LOCK } else { icons::GLOBE }, icon_font(12.), DIM);
                let mut end = ui.new_child(UiBuilder::new().id_salt("reload").max_rect(Rect::from_center_size(pos2(rect.right() - 18., rect.center().y), vec2(28., 28.))));
                if ui.is_enabled() && open && icon_button_in(&mut end, RELOAD, "Reload", 28., Color32::TRANSPARENT, DIM).clicked() {
                    out.push(say("reload"));
                }
                let field = Rect::from_min_max(rect.min + vec2(34., 0.), rect.max - vec2(36., 0.));
                let id = egui::Id::unique("browser address");
                let edit = egui::TextEdit::singleline(&mut self.address).id(id).hint_text(egui::RichText::new("Search or type an address").color(DIM));
                let was = self.typing;
                // while nobody types only the site is named, without the long rest
                let edit = edit.font(font(13.5)).text_color(if was { TEXT } else { Color32::TRANSPARENT });
                let r = ui.put(field, edit.frame(egui::Frame::NONE).align(Align2::LEFT_CENTER).min_size(field.size()).desired_width(field.width()));
                if !was && !self.address.is_empty() {
                    let bare = self.address.trim_start_matches("https://").trim_start_matches("http://").trim_start_matches("www.");
                    let (host, path) = bare.split_at(bare.find('/').unwrap_or(bare.len()));
                    let g = line(ui, host, font(13.5), TEXT, field.width());
                    let used = g.size().x;
                    ui.painter().galley(pos2(field.left(), field.center().y - g.size().y / 2.), g, TEXT);
                    if path.len() > 1 && field.width() - used > 30. {
                        let g = line(ui, path, font(13.5), DIM, field.width() - used);
                        ui.painter().galley(pos2(field.left() + used, field.center().y - g.size().y / 2.), g, DIM);
                    }
                }
                self.typing = r.has_focus();
                if r.lost_focus() {
                    if ui.input(|i| i.key_pressed(Key::Enter)) && !self.address.trim().is_empty() {
                        out.push(json!({"op": "browser", "threadId": thread, "do": if open { "go" } else { "open" }, "url": self.address.trim()}));
                    } else {
                        self.address = self.words("url").to_owned();
                    }
                }
                if self.is("loading") {
                    let t = (ui.input(|i| i.time) * 0.8).fract() as f32;
                    let x = rect.left() + 12. + (rect.width() - 24.) * t * 0.7;
                    ui.painter().hline(x..=x + rect.width() * 0.25, rect.bottom() - 1., egui::Stroke::new(2., accent));
                    ui.ctx().request_repaint_after(Duration::from_millis(33));
                }
            });
        });

        // one line about what is going on
        let (note, color) = if !open {
            ("", DIM)
        } else if self.is("wants") {
            ("The AI is waiting. Press Give back when you are done.", TEXT)
        } else if mine {
            ("You have the controls. The AI cannot see or touch the page.", DIM)
        } else if self.words("control") == "user" {
            ("The controls are on another device.", DIM)
        } else if !self.words("problem").is_empty() {
            (self.words("problem"), WARN)
        } else if self.hint.is_some_and(|h| h.elapsed().as_secs() < 3) {
            ("Press Take over to use the page yourself.", TEXT)
        } else if !self.words("doing").is_empty() {
            (self.words("doing"), TEXT)
        } else {
            (self.words("title"), DIM)
        };
        // the foot: what happens there, and who has the controls
        let foot = Rect::from_min_max(pos2(all.left() + 10., all.bottom() - 54.), all.max - vec2(10., 10.));
        if open {
            let live = mine || self.is("wants") || !self.words("doing").is_empty();
            ui.painter().rect(foot, 14, RAISED, egui::Stroke::new(1., if mine || self.is("wants") { accent } else { LINE }), egui::StrokeKind::Inside);
            let at = pos2(foot.left() + 21., foot.center().y);
            if !self.words("doing").is_empty() && !mine && !self.is("wants") {
                spinner(ui, at, 7., TEXT);
            } else {
                ui.painter().circle_filled(at, 4., if live { accent } else { DIM });
            }
            let taken = self.words("control") == "user";
            let g = line(ui, note, font(13.), color, foot.width() - 150.);
            ui.painter().galley(pos2(foot.left() + 38., foot.center().y - g.size().y / 2.), g, color);
            let place = Rect::from_min_max(pos2(foot.right() - 104., foot.top() + 5.), foot.max - vec2(5., 5.));
            let mut end = ui.new_child(UiBuilder::new().id_salt("controls").max_rect(place).layout(egui::Layout::right_to_left(egui::Align::Center)));
            let (words, fill, color) = if taken { ("Give back", accent, if accent.g() > 140 { Color32::BLACK } else { TEXT }) } else { ("Take over", RAISED2, TEXT) };
            if button(&mut end, words, fill, color, Some(98.)).clicked() {
                out.push(say(if taken { "give" } else { "take" }));
            }
        }

        let mut space = Rect::from_min_max(pos2(all.left() + 10., all.top() + 54.), pos2(all.right() - 10., if open { foot.top() - 10. } else { all.bottom() - 10. }));
        // Some sites turn a browser away that a program steers. An ordinary window on the PC takes over then.
        let sign = self.words("signin").to_owned();
        if open && !sign.is_empty() {
            let google = sign == "google";
            let bar = Rect::from_min_max(pos2(space.left(), space.bottom() - 44.), space.max);
            space.max.y -= 52.;
            ui.painter().rect_filled(bar, 12, RAISED);
            let g = line(ui, if google { "Google needs an ordinary window." } else { "Refused here? Use an ordinary window." }, font(13.), DIM, bar.width() - 170.);
            ui.painter().galley(pos2(bar.left() + 14., bar.center().y - g.size().y / 2.), g, DIM);
            let mut end = ui.new_child(UiBuilder::new().id_salt("sign in window").max_rect(Rect::from_min_max(pos2(bar.right() - 146., bar.top() + 4.), bar.max - vec2(4., 4.))).layout(egui::Layout::right_to_left(egui::Align::Center)));
            if button(&mut end, "Sign in in a window", if google { TEXT } else { RAISED2 }, if google { Color32::BLACK } else { TEXT }, Some(142.)).clicked() {
                out.push(if google { json!({"op": "signin", "id": "google"}) } else { json!({"op": "signin", "url": self.words("url")}) });
            }
        }
        ui.painter().rect(space, 14, MAIN, egui::Stroke::new(1., LINE), egui::StrokeKind::Inside);
        let Some(texture) = self.texture.as_ref().filter(|_| open) else {
            let (big, small) = if open { ("Opening\u{2026}", "") } else { ("No page open", "Type an address, or ask the AI to look something up.") };
            let round = space.center() - vec2(0., 62.);
            ui.painter().circle_filled(round, 26., RAISED);
            if open { spinner(ui, round, 10., TEXT) } else { ui.painter().text(round, Align2::CENTER_CENTER, icons::GLOBE, icon_font(20.), TEXT); }
            ui.painter().text(space.center() - vec2(0., 14.), Align2::CENTER_CENTER, big, bold(18.), TEXT);
            ui.painter().text(space.center() + vec2(0., 12.), Align2::CENTER_CENTER, small, font(13.5), DIM);
            return out;
        };
        let size = texture.resolution_vec2();
        let page = Rect::from_min_size(space.min, size * (space.width() / size.x).min(space.height() / size.y));
        let page = page.translate(vec2((space.width() - page.width()) / 2., 0.));
        egui::Image::new((texture.id(), page.size())).corner_radius(13).paint_at(ui, page);
        outline(ui, page.expand(1.), 14, if mine { accent } else { LINE });
        self.hands(ui, page, thread, mine, &mut out);
        if mine {
            self.fit(ui, space, thread, &mut out);
        }
        out
    }

    /// While you have the controls the page gets the shape of the pane, a moment after that has stopped changing.
    fn fit(&mut self, ui: &Ui, space: Rect, thread: &str, out: &mut Vec<Value>) {
        let want = (space.width().round().clamp(320., 1920.) as u32, space.height().round().clamp(320., 1600.) as u32);
        if want != self.sized {
            (self.sized, self.resized) = (want, Some(Instant::now()));
        }
        if let Some(at) = self.resized {
            let pause = Duration::from_millis(350);
            if at.elapsed() < pause {
                ui.ctx().request_repaint_after(pause);
            } else {
                self.resized = None;
                out.push(json!({"op": "browser", "threadId": thread, "do": "size", "width": want.0, "height": want.1}));
            }
        }
    }

    fn hands(&mut self, ui: &mut Ui, page: Rect, thread: &str, mine: bool, out: &mut Vec<Value>) {
        let id = egui::Id::unique("browser page");
        let r = ui.interact(page, id, Sense::click_and_drag());
        r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Image, true, "The page in the AI's browser"));
        if !mine {
            (self.held, self.sized) = (false, (0, 0));
            if r.clicked() {
                self.hint = Some(Instant::now());
                ui.ctx().request_repaint_after(Duration::from_secs(3));
            }
            return;
        }
        let mut say = |kind: &str, at: Option<Pos2>, more: Value| {
            let mut m = json!({"op": "browserInput", "threadId": thread, "kind": kind});
            if let Some(p) = at {
                m["x"] = json!(((p.x - page.left()) / page.width()).clamp(0., 1.));
                m["y"] = json!(((p.y - page.top()) / page.height()).clamp(0., 1.));
            }
            for (k, v) in more.as_object().into_iter().flatten() {
                m[k] = v.clone();
            }
            out.push(m);
        };
        let at = r.interact_pointer_pos().or(r.hover_pos());
        if r.clicked() || r.secondary_clicked() || r.drag_started() {
            r.request_focus();
        }
        // a press that moves becomes down, move, up; anything else is a tap
        if r.drag_started_by(PointerButton::Primary) {
            self.held = true;
            say("down", ui.input(|i| i.pointer.press_origin()).or(at), json!({}));
        }
        if r.drag_stopped() && self.held {
            self.held = false;
            say("up", at, json!({}));
        } else if r.clicked() {
            say("tap", at, json!({"count": if r.triple_clicked() { 3 } else if r.double_clicked() { 2 } else { 1 }}));
        } else if r.secondary_clicked() {
            say("tap", at, json!({"button": "right"}));
        }
        if let Some(p) = at.filter(|p| *p != self.last && (self.held || r.hovered()) && self.moved.is_none_or(|m| m.elapsed().as_millis() > 40)) {
            (self.last, self.moved) = (p, Some(Instant::now()));
            say("move", Some(p), json!({"held": self.held}));
        }
        if r.hovered() {
            self.wheel -= ui.input(|i| i.smooth_scroll_delta());
            if self.wheel.length() > 1. && self.wheeled.is_none_or(|w| w.elapsed().as_millis() > 40) {
                say("wheel", r.hover_pos(), json!({"dx": self.wheel.x.round(), "dy": self.wheel.y.round()}));
                (self.wheel, self.wheeled) = (egui::Vec2::ZERO, Some(Instant::now()));
            } else if self.wheel != egui::Vec2::ZERO {
                ui.ctx().request_repaint_after(Duration::from_millis(45));
            }
        }
        if !r.has_focus() {
            return;
        }
        ui.memory_mut(|m| m.set_focus_lock_filter(id, egui::EventFilter { tab: true, horizontal_arrows: true, vertical_arrows: true, escape: true }));
        // what is typed here is meant for the page, not for the app
        let mut text = String::new();
        let events = ui.input_mut(|i| {
            let (ours, rest) = std::mem::take(&mut i.events).into_iter().partition(|e| matches!(e, Event::Text(_) | Event::Paste(_) | Event::Key { .. } | Event::Copy | Event::Cut));
            i.events = rest;
            ours
        });
        let events: Vec<Event> = events;
        for event in events {
            match event {
                Event::Text(t) | Event::Paste(t) => text += &t,
                Event::Key { key, pressed: true, modifiers: Modifiers { alt, ctrl, shift, .. }, .. } => {
                    let name = match key {
                        Key::ArrowUp | Key::ArrowDown | Key::ArrowLeft | Key::ArrowRight => format!("{key:?}"),
                        Key::Enter | Key::Escape | Key::Tab | Key::Backspace | Key::Delete | Key::Home | Key::End | Key::PageUp | Key::PageDown => format!("{key:?}"),
                        k if ctrl && !alt && k.name().len() == 1 => k.name().to_lowercase(),
                        _ => continue, // letters come as text
                    };
                    if !text.is_empty() {
                        say("text", None, json!({"text": std::mem::take(&mut text)}));
                    }
                    say("key", None, json!({"key": name, "ctrl": ctrl, "shift": shift, "alt": alt}));
                }
                _ => {}
            }
        }
        if !text.is_empty() {
            say("text", None, json!({"text": text}));
        }
    }
}

fn encode(text: &str) -> String {
    text.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-_.".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}