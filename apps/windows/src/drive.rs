//! Only in test builds (`--features drive`): a script on this PC can click, type and take pictures of the window,
//! without touching the real mouse or keyboard. The app people use does not contain this.
use eframe::egui::{self, Event, Key, Modifiers, PointerButton, pos2, vec2};
use std::{
    io::{BufRead, BufReader, Write},
    net::TcpListener,
    sync::mpsc,
};

pub struct Drive {
    inbox: mpsc::Receiver<(String, mpsc::Sender<String>)>,
    late: Vec<Event>,
    frames: Vec<f32>, // milliseconds
    from: std::time::Instant,
    entries: usize,
    shown: Option<f32>, // milliseconds until the chat was on screen
    pub fed: Vec<String>, // messages as if they came from the PC
}

impl Drive {
    pub fn start(ctx: &egui::Context) -> Self {
        let (tell, inbox) = mpsc::channel();
        let ctx = ctx.clone();
        let port = std::env::var("ONYX_DRIVE").unwrap_or("8899".into());
        std::thread::spawn(move || {
            let server = TcpListener::bind(format!("127.0.0.1:{port}")).expect("drive port");
            for stream in server.incoming().flatten() {
                let mut out = &stream;
                for line in BufReader::new(&stream).lines().map_while(Result::ok) {
                    let (back, reply) = mpsc::channel();
                    let _ = tell.send((line, back));
                    ctx.request_repaint();
                    let _ = writeln!(out, "{}", reply.recv().unwrap_or_default());
                }
            }
        });
        Drive { inbox, late: vec![], frames: vec![], from: std::time::Instant::now(), entries: 0, shown: None, fed: vec![] }
    }

    /// How long the last frame took, and how many messages are loaded.
    pub fn frame(&mut self, seconds: Option<f32>, entries: usize) {
        self.frames.extend(seconds.map(|s| s * 1000.));
        if entries > 0 && self.entries == 0 && self.shown.is_none() {
            self.shown = Some(self.from.elapsed().as_secs_f32() * 1000.);
        }
        self.entries = entries;
    }

    pub fn input(&mut self, ctx: &egui::Context, raw: &mut egui::RawInput) {
        raw.focused = true;
        raw.events.retain(|e| !matches!(e, Event::PointerMoved(_) | Event::PointerGone | Event::PointerButton { .. } | Event::WindowFocused(false)));
        if !self.late.is_empty() {
            raw.events.append(&mut self.late);
            ctx.request_repaint();
        }
        while let Ok((line, back)) = self.inbox.try_recv() {
            let (name, rest) = line.split_once(' ').unwrap_or((&line, ""));
            let n: Vec<f32> = rest.split(' ').filter_map(|w| w.parse().ok()).collect();
            let button = |button, pressed| Event::PointerButton { pos: pos2(n[0], n[1]), button, pressed, modifiers: Modifiers::NONE };
            let mut wait = false;
            match name {
                "move" => raw.events.push(Event::PointerMoved(pos2(n[0], n[1]))),
                "click" | "rclick" => {
                    let which = if name == "click" { PointerButton::Primary } else { PointerButton::Secondary };
                    raw.events.push(Event::PointerMoved(pos2(n[0], n[1])));
                    raw.events.push(button(which, true));
                    self.late.push(button(which, false));
                }
                "feed" => self.fed.push(rest.into()),
                "text" => raw.events.push(Event::Text(rest.into())),
                "paste" => raw.events.push(Event::Paste(rest.replace("\\n", "\n"))),
                "pasteimage" => {
                    let i = image::open(rest).expect("picture").to_rgba8();
                    let i = egui::ColorImage::from_rgba_unmultiplied([i.width() as usize, i.height() as usize], &i);
                    raw.events.push(Event::PasteImage(std::sync::Arc::new(i)));
                }
                "key" => {
                    let mut modifiers = Modifiers::NONE;
                    let mut key = None;
                    for part in rest.split('+') {
                        match part {
                            "Ctrl" => modifiers = modifiers | Modifiers::CTRL | Modifiers::COMMAND,
                            "Shift" => modifiers = modifiers | Modifiers::SHIFT,
                            other => key = Key::from_name(other),
                        }
                    }
                    let key = key.expect("key name");
                    for pressed in [true, false] {
                        raw.events.push(Event::Key { key, physical_key: None, pressed, repeat: false, modifiers });
                    }
                }
                "scroll" => {
                    raw.events.push(Event::PointerMoved(pos2(n[0], n[1])));
                    raw.events.push(Event::MouseWheel { unit: egui::MouseWheelUnit::Point, delta: vec2(0., n[2]), phase: egui::TouchPhase::Move, source: egui::MouseWheelSource::Unknown, modifiers: Modifiers::NONE });
                }
                "size" => ctx.send_viewport_cmd(egui::ViewportCommand::InnerSize(vec2(n[0], n[1]))),
                "zoom" => ctx.set_zoom_factor(n[0]),
                "begin" => (self.frames, self.from, self.shown) = (vec![], std::time::Instant::now(), None),
                "where" => {
                    let (offset, below) = ctx.data(|d| d.get_temp::<(f32, f32)>(egui::Id::unique("where"))).unwrap_or_default();
                    let _ = back.send(format!("{offset:.0} {below:.0}"));
                    wait = true;
                }
                "frames" => {
                    let mut f = std::mem::take(&mut self.frames);
                    f.sort_by(f32::total_cmp);
                    let at = |p: f32| f.get((f.len() as f32 * p) as usize).or(f.last()).copied().unwrap_or(0.);
                    let _ = back.send(format!("frames {} in {:.0} ms, ms each: median {:.2} p95 {:.2} most {:.2}; first shown after {:?} ms; entries {}", f.len(), self.from.elapsed().as_secs_f32() * 1000., at(0.5), at(0.95), at(1.), self.shown, self.entries));
                    wait = true;
                }
                "shot" => {
                    let (path, back) = (rest.to_owned(), back.clone());
                    ctx.request_screenshot(move |image| {
                        let [w, h] = image.resolution();
                        let ok = image::RgbaImage::from_raw(w as u32, h as u32, image.as_raw().to_vec()).map(|i| i.save(&path));
                        let _ = back.send(format!("{w}x{h} {}", matches!(ok, Some(Ok(_)))));
                    });
                    wait = true;
                }
                _ => {}
            }
            ctx.request_repaint();
            if !wait {
                let _ = back.send("ok".into());
            }
        }
    }
}
