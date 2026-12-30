//! Everything that talks to the PC with the models. Runs on its own threads and hands finished values to the window.
use crate::{
    host::Host,
    model::{self, Incoming},
};
use eframe::egui;
use serde_json::{Value, json};
use std::{
    io::Read,
    net::TcpStream,
    sync::{Arc, Mutex, mpsc},
    time::{Duration, Instant},
};
use tungstenite::{Message, client::IntoClientRequest, stream::MaybeTlsStream};

const HERE: &str = "http://127.0.0.1:8787";
const HOME: &str = ""; // where Onyx runs; empty: the waiting page asks for it

fn given() -> std::path::PathBuf {
    crate::win::data_dir().join("server.txt")
}

/// The computer that Onyx runs on, as it was typed in or built in.
pub fn address() -> String {
    std::fs::read_to_string(given()).ok().map(|t| t.trim().to_owned()).filter(|t| !t.is_empty()).unwrap_or_else(|| HOME.to_owned())
}

/// After a restart of the PC nothing answers yet. On the PC itself this app can start the small program that does.
/// The installer writes down where it put everything.
pub fn installed() -> Option<std::path::PathBuf> {
    let folder = std::fs::read_to_string(std::path::PathBuf::from(std::env::var_os("USERPROFILE")?).join(".codex").join("onyx-root.txt")).ok()?;
    let folder = std::path::PathBuf::from(folder.trim());
    (folder.join("switch.py").is_file() && folder.join(PYTHON).is_file()).then_some(folder)
}

const PYTHON: &str = r"tools-venv\Scripts\pythonw.exe";

/// The same folder on a computer where Onyx was put by hand.
fn by_hand() -> Option<std::path::PathBuf> {
    let folder = std::path::PathBuf::from(std::env::var_os("USERPROFILE")?).join("llama.cpp");
    folder.join("switch.cmd").is_file().then_some(folder)
}

pub fn public() -> bool {
    HOME.is_empty()
}

pub fn is_here() -> bool {
    by_hand().or_else(installed).is_some()
}

/// Starts Onyx, or goes on with its setup when that was not finished.
fn start_here() -> bool {
    use std::os::windows::process::CommandExt;
    if let Some(folder) = by_hand() {
        return std::process::Command::new("cmd.exe").args(["/c", "switch.cmd", "--start"]).current_dir(folder).creation_flags(0x0800_0000).spawn().is_ok();
    }
    start_installed()
}

fn start_installed() -> bool {
    installed().is_some_and(|folder| std::process::Command::new(folder.join(PYTHON)).arg(folder.join("switch.py")).arg("--start").current_dir(folder).spawn().is_ok())
}

/// A picture as a JPEG of at most 1600 points, the right way up, and a preview of it. None for a kind that only the PC can read.
pub fn shrink(data: &[u8]) -> Option<(Vec<u8>, egui::ColorImage)> {
    use image::ImageDecoder;
    const MOST: u32 = 1600;
    let mut decoder = image::ImageReader::new(std::io::Cursor::new(data)).with_guessed_format().ok()?.into_decoder().ok()?;
    let turned = decoder.orientation().ok()?;
    let mut picture = image::DynamicImage::from_decoder(decoder).ok()?;
    if picture.width().max(picture.height()) > MOST {
        picture = picture.thumbnail(MOST, MOST);
    }
    picture.apply_orientation(turned);
    let clear = picture.color().has_alpha();
    let mini = picture.thumbnail(120, 120).to_rgba8();
    let mut plain = if clear {
        let mut page = picture.to_rgba8();
        for p in page.pixels_mut() {
            let a = p[3] as u32;
            for c in &mut p.0[..3] {
                *c = ((*c as u32 * a + 255 * (255 - a)) / 255) as u8;
            }
            p[3] = 255;
        }
        image::DynamicImage::ImageRgba8(page).to_rgb8()
    } else {
        picture.to_rgb8()
    };
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 85).encode_image(&mut plain).ok()?;
    Some((out, egui::ColorImage::from_rgba_unmultiplied([mini.width() as usize, mini.height() as usize], &mini)))
}

pub enum Event {
    SignIn { setup: bool },
    Update(Option<crate::update::Release>),
    Updating(Result<f32, String>), // how much of it is there
    Updated(String), // the new version is up and running: the card can say so, not sit on "Installing" forever
    SignInFailed(String),
    AddressTaken,
    Progress { ticket: u64, share: f32 },
    Connected,
    Lost,
    Power { state: String, problem: String, percent: Option<u8>, restart: bool }, // Onyx on the PC is off, starting or closing
    AtWork(Vec<String>),                      // what a shutdown would cut off
    PowerSet(Result<String, String>),
    Message(Incoming),
    Preview { ticket: u64, image: egui::ColorImage }, // a picture that is on its way to the PC
    Uploaded { ticket: u64, name: Result<String, String> },
    Image { name: String, image: Option<egui::ColorImage>, gone: bool },
    Saved(Result<String, String>),
    Heard(Result<String, String>),
    Stats(Value),
    Context(String, Value),
}

enum Out {
    Send(String),
    Restart,
}

#[derive(Clone)]
pub struct Net {
    events: mpsc::Sender<Event>,
    out: mpsc::Sender<Out>,
    shared: Arc<Mutex<Shared>>,
    agent: ureq::Agent,
    ctx: egui::Context,
    #[cfg(test)]
    pub sent: Arc<Mutex<Vec<Value>>>,
    pub host: Host, // this computer, as far as the AI may use it
}

struct Shared {
    base: String,
    token: Option<String>,
}

fn agent() -> ureq::Agent {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    ureq::Agent::config_builder()
        .tls_config(TlsConfig::builder().provider(TlsProvider::NativeTls).root_certs(RootCerts::PlatformVerifier).build())
        .http_status_as_error(false)
        .timeout_connect(Some(Duration::from_secs(4)))
        .timeout_global(Some(Duration::from_secs(300)))
        .build()
        .into()
}

/// What is read from it is on its way to the PC.
struct Counted<'a, R: Read> {
    from: R,
    net: &'a Net,
    ticket: u64,
    size: u64,
    gone: u64,
    told: u64,
}

impl<R: Read> Read for Counted<'_, R> {
    fn read(&mut self, into: &mut [u8]) -> std::io::Result<usize> {
        let n = self.from.read(into)?;
        self.gone += n as u64;
        let percent = self.gone * 100 / self.size.max(1);
        if percent > self.told {
            self.told = percent;
            self.net.emit(Event::Progress { ticket: self.ticket, share: percent as f32 / 100. });
        }
        Ok(n)
    }
}

impl Net {
    pub fn start(ctx: egui::Context) -> (Self, mpsc::Receiver<Event>) {
        let (events, inbox) = mpsc::channel();
        let (out, outbox) = mpsc::channel();
        let shared = Arc::new(Mutex::new(Shared { base: HERE.into(), token: crate::win::load_token() }));
        let (link, wake) = (out.clone(), ctx.clone());
        let send = move |v: Value| {
            let _ = link.send(Out::Send(v.to_string()));
        };
        let host = Host::new(crate::win::data_dir(), send, move || wake.request_repaint());
        let net = Net { events, out, shared, agent: agent(), ctx, #[cfg(test)] sent: Default::default(), host };
        let worker = net.clone();
        std::thread::spawn(move || worker.run(outbox));
        std::thread::spawn(tidy);
        (net, inbox)
    }

    fn emit(&self, event: Event) {
        let _ = self.events.send(event);
        self.ctx.request_repaint();
    }

    pub fn context(&self) -> egui::Context {
        self.ctx.clone()
    }

    pub fn send(&self, message: Value) {
        #[cfg(test)]
        self.sent.lock().unwrap().push(message.clone());
        let _ = self.out.send(Out::Send(message.to_string()));
    }

    fn locate(&self, message: &Value) -> bool {
        let out = self.out.clone();
        crate::place::handle(message, move |answer| drop(out.send(Out::Send(answer.to_string()))))
    }

    pub fn address(&self) -> String {
        self.shared.lock().unwrap().base.clone()
    }

    fn cookie(&self) -> String {
        self.shared.lock().unwrap().token.as_ref().map(|t| format!("session={t}")).unwrap_or_default()
    }

    /// For the live pictures of the AI's browser.
    pub fn watch(&self) -> crate::browser::Watch {
        crate::browser::Watch { agent: self.agent.clone(), base: self.address(), cookie: self.cookie() }
    }

    fn get(&self, path: &str) -> Result<Vec<u8>, String> {
        let mut reply = self.agent.get(format!("{}/{path}", self.address())).header("Cookie", self.cookie()).call().map_err(|e| e.to_string())?;
        if reply.status() != 200 {
            return Err(format!("The PC answered {}", reply.status()));
        }
        let mut data = Vec::new();
        reply.body_mut().as_reader().read_to_end(&mut data).map_err(|e| e.to_string())?;
        Ok(data)
    }

    fn post(&self, path: &str, kind: &str, body: &[u8]) -> Result<(Value, Option<String>), String> {
        let mut reply = self
            .agent
            .post(format!("{}/{path}", self.address()))
            .header("Cookie", self.cookie())
            .header("Content-Type", kind)
            .send(body)
            .map_err(|e| e.to_string())?;
        let cookie = reply.headers().get("set-cookie").and_then(|v| v.to_str().ok()).map(str::to_owned);
        let text = reply.body_mut().read_to_string().map_err(|e| e.to_string())?;
        let value: Value = serde_json::from_str(&text).map_err(|_| "The PC sent an unreadable answer.".to_string())?;
        match value["error"].as_str() {
            Some(problem) => Err(problem.to_owned()),
            None => Ok((value, cookie)),
        }
    }

    fn post_file(&self, path: &str, ticket: u64, from: &std::path::Path) -> Result<String, String> {
        let file = std::fs::File::open(from).map_err(|e| e.to_string())?;
        let size = file.metadata().map_err(|e| e.to_string())?.len();
        self.post_bits(path, ticket, std::io::BufReader::new(file), size)
    }

    /// Sends it bit by bit and tells how much is there. Returns its name on the PC.
    fn post_bits(&self, path: &str, ticket: u64, from: impl Read, size: u64) -> Result<String, String> {
        let ask = self.agent.post(format!("{}/{path}", self.address())).config().timeout_global(Some(std::time::Duration::from_secs(3600))).build();
        let ask = ask.header("Cookie", self.cookie()).header("Content-Type", "application/octet-stream").header("Content-Length", size.to_string());
        let mut reply = ask.send(ureq::SendBody::from_reader(&mut Counted { from, net: self, ticket, size, gone: 0, told: 0 })).map_err(|e| e.to_string())?;
        let text = reply.body_mut().read_to_string().map_err(|e| e.to_string())?;
        let value: Value = serde_json::from_str(&text).map_err(|_| "The PC sent an unreadable answer.".to_string())?;
        value["error"].as_str().map_or(Ok(value["name"].as_str().unwrap_or_default().to_owned()), |p| Err(p.to_owned()))
    }

    /// A sentence in the voice that the PC makes. Nothing when the PC cannot, or takes too long to be a conversation.
    pub fn voice(&self, words: &str) -> Option<Vec<u8>> {
        let wait = Some(std::time::Duration::from_secs(12));
        let ask = self.agent.post(format!("{}/say", self.address())).config().timeout_global(wait).build().header("Cookie", self.cookie()).header("Content-Type", "application/json");
        let mut reply = ask.send(json!({"text": words}).to_string().as_bytes()).ok().filter(|r| r.status() == 200)?;
        let mut sound = Vec::new();
        reply.body_mut().as_reader().read_to_end(&mut sound).ok()?;
        Some(sound)
    }

    fn background(&self, work: impl FnOnce(&Net) -> Event + Send + 'static) {
        let net = self.clone();
        std::thread::spawn(move || {
            let event = work(&net);
            net.emit(event);
        });
    }

    /// Looks for a new version soon after the start and every few hours.
    pub fn watch_updates(&self) {
        let net = self.clone();
        std::thread::spawn(move || {
            crate::update::tidy();
            std::thread::sleep(Duration::from_secs(8));
            loop {
                if let Some(release) = crate::update::look() {
                    net.emit(Event::Update(Some(release)));
                }
                std::thread::sleep(Duration::from_secs(6 * 3600));
            }
        });
    }

    /// Asked for in the settings: says as well when there is nothing new.
    pub fn look_for_update(&self) {
        self.background(|_| Event::Update(crate::update::look()));
    }

    pub fn update(&self, release: crate::update::Release) {
        self.background(move |net| {
            if release.server {
                // Nothing else asks Onyx to close on its own, so the installer used to sit waiting on a
                // shutdown nobody had requested. This starts it now; open chats still finish first.
                let _ = net.post("power", "application/json", br#"{"on":false,"when":"done"}"#);
            }
            let shown = std::cell::Cell::new(0.);
            let done = crate::update::install(&release, |share| {
                if share - shown.get() > 0.01 {
                    shown.set(share);
                    net.emit(Event::Updating(Ok(share.min(0.99))));
                }
            });
            if done.is_ok() && release.server {
                // The server's own installer runs in its own window from here on; this app has no way to
                // know when it is done except by watching for the new version to actually come up, which
                // used to leave the card saying "Installing" forever even once it had long finished.
                net.watch_installed(release.version.clone());
            }
            Event::Updating(done.map(|()| 1.))
        });
    }

    /// Waits for the server to come back at the version just installed, then says so instead of leaving
    /// the update card on "Installing" forever.
    fn watch_installed(&self, version: String) {
        let net = self.clone();
        std::thread::spawn(move || {
            for _ in 0..600 {  // up to 20 minutes, the same generous window the installer itself allows
                std::thread::sleep(Duration::from_secs(2));
                if crate::update::server().as_deref() == Some(&*version) && net.get("status").is_ok() {
                    return net.emit(Event::Updated(version));
                }
            }
        });
    }

    /// Tries another computer. Its address is only kept when Onyx answers there.
    pub fn use_address(&self, typed: &str) {
        let (net, mut to) = (self.clone(), typed.trim().trim_end_matches('/').to_owned());
        std::thread::spawn(move || {
            if !to.contains("://") {
                to = format!("https://{to}");
            }
            let near = ["http://127.0.0.1", "http://localhost"].iter().any(|a| to.starts_with(a));
            let reply = (near || to.starts_with("https://")).then(|| net.agent.get(format!("{to}/status")).config().timeout_global(Some(Duration::from_secs(12))).build().call());
            let fine = reply.and_then(|r| r.ok()).and_then(|mut r| r.body_mut().read_to_string().ok()).and_then(|t| serde_json::from_str::<Value>(&t).ok()).is_some_and(|v| v["loggedIn"].is_boolean());
            if !fine {
                return net.emit(Event::SignInFailed("Onyx does not answer there. Is that computer on, and is Tailscale connected here?".into()));
            }
            if to != address() {
                crate::win::save_token(None); // the sign-in of one computer is never shown to another
                net.shared.lock().unwrap().token = None;
            }
            let _ = std::fs::write(given(), &to);
            net.emit(Event::AddressTaken);
            let _ = net.out.send(Out::Restart); // the sign-in page may be waiting already
        });
    }

    pub fn sign_in(&self, code: String, passcode: String) {
        let net = self.clone();
        std::thread::spawn(move || {
            let body = json!({"code": code, "passcode": passcode}).to_string();
            let token = net.post("login", "application/json", body.as_bytes()).and_then(|(_, cookie)| {
                let cookie = cookie.unwrap_or_default();
                let token = cookie.split(';').find_map(|p| p.trim().strip_prefix("session=")).map(str::to_owned);
                token.ok_or_else(|| "The PC did not sign you in.".to_string())
            });
            match token {
                Ok(token) => {
                    crate::win::save_token(Some(&token));
                    net.shared.lock().unwrap().token = Some(token);
                    let _ = net.out.send(Out::Restart);
                }
                Err(problem) => net.emit(Event::SignInFailed(problem)),
            }
        });
    }

    pub fn sign_out(&self) {
        self.host.disconnected();
        crate::win::save_token(None);
        let _ = std::fs::remove_dir_all(cache());
        self.shared.lock().unwrap().token = None;
        let _ = self.out.send(Out::Restart);
    }

    /// Pictures are sent as pictures; anything else keeps its file name.
    /// Shows it small at once, and sends it in the size that the PC keeps.
    pub fn upload_picture(&self, ticket: u64, data: Arc<Vec<u8>>) {
        self.background(move |net| {
            let small = shrink(&data).map(|(small, image)| {
                net.emit(Event::Preview { ticket, image });
                small
            });
            let body = small.as_ref().unwrap_or(&data);
            let name = net.post_bits("upload", ticket, body.as_slice(), body.len() as u64);
            Event::Uploaded { ticket, name }
        });
    }

    pub fn upload(&self, ticket: u64, data: Arc<Vec<u8>>, name: Option<String>) {
        self.background(move |net| {
            let path = name.map(|n| format!("upload?name={}", encode(&n))).unwrap_or_else(|| "upload".into());
            let name = net.post_bits(&path, ticket, data.as_slice(), data.len() as u64);
            Event::Uploaded { ticket, name }
        });
    }

    /// A video or recording, read bit by bit while it is sent.
    pub fn upload_file(&self, ticket: u64, path: std::path::PathBuf, name: String) {
        self.background(move |net| Event::Uploaded { ticket, name: net.post_file(&format!("upload?name={}", encode(&name)), ticket, &path) });
    }

    pub fn image(&self, name: String, longest: u32) {
        self.background(move |net| {
            let id = name.split('@').next().unwrap_or_default().to_owned();
            // pictures of chats stay on this device for the next time
            let (path, kept) = match id.split_once('/') {
                Some(("thumb", id)) => (format!("library/{}?thumb=1", encode(id)), None),
                Some(("library", id)) => (format!("library/{}", encode(id)), None),
                Some(("mini", id)) => (format!("media/{}?thumb=1", encode(id)), Some(cache().join(format!("{}-mini", encode(id))))),
                Some(("media", id)) => (format!("media/{}", encode(id)), Some(cache().join(encode(id)))),
                _ => (format!("image/{id}"), None),
            };
            let stored = kept.as_ref().and_then(|f| std::fs::read(f).ok());
            let fresh = stored.is_none();
            let data = stored.map_or_else(|| net.get(&path), Ok);
            if let (true, Ok(d), Some(f)) = (fresh, &data, &kept) {
                let _ = std::fs::write(f, d);
            }
            let gone = data.as_ref().is_err_and(|e| e.ends_with("404 Not Found"));
            let image = data.ok().and_then(|d| image::load_from_memory(&d).ok()).map(|i| {
                let i = if i.width().max(i.height()) > longest { i.resize(longest, longest, image::imageops::FilterType::CatmullRom) } else { i };
                let rgba = i.to_rgba8();
                egui::ColorImage::from_rgba_unmultiplied([rgba.width() as usize, rgba.height() as usize], &rgba)
            });
            Event::Image { name, image, gone }
        });
    }

    /// Asks where to, then saves the original. The path is one the server gave out.
    pub fn save_as(&self, path: String, name: String) {
        let net = self.clone();
        std::thread::spawn(move || {
            if let Some(to) = rfd::FileDialog::new().set_file_name(name).save_file() {
                net.save(path, to);
            }
        });
    }

    fn save(&self, path: String, to: std::path::PathBuf) {
        self.background(move |net| {
            Event::Saved(net.get(&path).and_then(|d| std::fs::write(&to, d).map_err(|e| e.to_string())).map(|_| to.display().to_string()))
        });
    }

    /// Listens and writes down on this device; nothing of it goes over the network.
    pub fn listen(&self) -> Result<crate::speech::Session, String> {
        let (ctx, net) = (self.ctx.clone(), self.clone());
        crate::speech::Session::start(move || ctx.request_repaint(), move |text| net.emit(Event::Heard(text)))
    }

    pub fn stats(&self) {
        self.background(|net| Event::Stats(net.get("stats").ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or(Value::Null)));
    }

    /// What is running on the PC now; nothing ends.
    pub fn at_work(&self) {
        self.background(|net| {
            let names = net.post("power", "application/json", br#"{"on":false,"when":"ask"}"#).map(|(v, _)| v["busy"].clone()).unwrap_or(Value::Null);
            Event::AtWork(names.as_array().into_iter().flatten().filter_map(|n| n.as_str().map(str::to_owned)).collect())
        });
    }

    /// Starts Onyx on the PC, or shuts it down `now` or when what runs is `done`.
    pub fn set_power(&self, on: bool, when: &'static str, restart: bool) {
        self.background(move |net| {
            let asked = net.post("power", "application/json", json!({"on": on, "when": when, "restart": restart}).to_string().as_bytes());
            Event::PowerSet(asked.map(|(v, _)| v["power"].as_str().unwrap_or_default().to_owned()).or_else(|e| if on && start_here() { Ok("starting".into()) } else { Err(e) }))
        });
    }

    /// What fills the chat's memory. Null when the PC cannot tell.
    pub fn context_parts(&self, thread: String) {
        self.background(move |net| {
            let value = net.get(&format!("context?threadId={}", encode(&thread))).ok().and_then(|d| serde_json::from_slice(&d).ok());
            Event::Context(thread, value.unwrap_or(Value::Null))
        });
    }

    // The connection

    fn status(&self) -> Option<Value> {
        let own = std::env::var("ONYX_URL").ok();
        let choices: Vec<String> = own.map(|u| vec![u]).unwrap_or_else(|| [HERE.to_owned(), address()].into_iter().filter(|a| !a.is_empty()).collect());
        for base in choices {
            let reply = self.agent.get(format!("{base}/status")).header("Cookie", self.cookie()).config().timeout_global(Some(Duration::from_secs(6))).build().call();
            if let Ok(value) = reply.map_err(drop).and_then(|mut r| r.body_mut().read_to_string().map_err(drop)).and_then(|t| serde_json::from_str::<Value>(&t).map_err(drop)) {
                if value["loggedIn"].is_boolean() {
                    self.shared.lock().unwrap().base = base;
                    return Some(value);
                }
            }
        }
        None
    }

    fn run(self, outbox: mpsc::Receiver<Out>) {
        let mut begun = std::env::var_os("ONYX_URL").is_some(); // the app starts Onyx, or shows its setup, once by itself
        loop {
            match self.status() {
                Some(status) if status["power"] == "setup" => {
                    begun = begun || start_installed(); // its page opens in the browser
                    self.emit(Event::Lost);
                    std::thread::sleep(Duration::from_secs(2));
                }
                Some(status) if status["loggedIn"] == true && matches!(status["power"].as_str(), Some("off" | "starting" | "closing")) => {
                    let words = |k: &str| status[k].as_str().unwrap_or_default().to_owned();
                    self.emit(Event::Power { state: words("power"), problem: words("problem"), percent: status["percent"].as_u64().map(|p| p.min(100) as u8), restart: status["restart"] == true });
                    std::thread::sleep(Duration::from_secs(if status["power"] == "off" { 2 } else { 1 }));
                }
                Some(status) if status["loggedIn"] == true => {
                    while outbox.try_recv().is_ok() {} // nothing old may be sent on a new connection
                    let _ = self.talk(&outbox);
                    self.host.disconnected();
                    self.emit(Event::Lost);
                    std::thread::sleep(Duration::from_millis(700));
                }
                Some(status) if status["power"] == "starting" => {
                    begun = true; // nobody can sign in before it is there
                    self.emit(Event::Lost);
                    std::thread::sleep(Duration::from_secs(1));
                }
                Some(status) => {
                    begun = true;
                    self.emit(Event::SignIn { setup: status["needsSetup"] == true });
                    while !matches!(outbox.recv(), Ok(Out::Restart)) {}
                }
                None => {
                    begun = begun || start_installed();
                    self.emit(Event::Lost);
                    std::thread::sleep(Duration::from_secs(2));
                }
            }
        }
    }

    fn talk(&self, outbox: &mpsc::Receiver<Out>) -> Result<(), String> {
        let base = self.address();
        let mut request = format!("{}/ws", base.replacen("http", "ws", 1)).into_client_request().map_err(|e| e.to_string())?;
        request.headers_mut().insert("Cookie", self.cookie().parse().map_err(|_| "bad cookie")?);
        let config = tungstenite::protocol::WebSocketConfig::default().max_message_size(Some(256 << 20)).max_frame_size(Some(256 << 20));
        let (mut ws, _) = tungstenite::client::connect_with_config(request, Some(config), 0).map_err(|e| e.to_string())?;
        let stream: &TcpStream = match ws.get_ref() {
            MaybeTlsStream::Plain(s) => s,
            MaybeTlsStream::NativeTls(s) => s.get_ref(),
            _ => return Err("unsupported".into()),
        };
        stream.set_nodelay(true).ok();
        // reading gives way this often, so that messages can be sent on the same connection
        stream.set_read_timeout(Some(Duration::from_millis(25))).map_err(|e| e.to_string())?;
        self.emit(Event::Connected);
        self.host.connected();
        let (mut heard, mut pinged) = (Instant::now(), false);
        loop {
            match ws.read() {
                Ok(message) => {
                    (heard, pinged) = (Instant::now(), false);
                    match message {
                        Message::Text(text) => {
                            if let Some(incoming) = serde_json::from_str(&text).ok().filter(|v| !self.host.handle(v) && !self.locate(v)).and_then(|v| model::parse(&v)) {
                                self.emit(Event::Message(incoming));
                            }
                        }
                        Message::Close(_) => return Ok(()),
                        _ => {}
                    }
                }
                Err(tungstenite::Error::Io(e)) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
                Err(e) => return Err(e.to_string()),
            }
            loop {
                match outbox.try_recv() {
                    Ok(Out::Send(text)) => ws.send(Message::text(text)).map_err(|e| e.to_string())?,
                    Ok(Out::Restart) => return Ok(()),
                    Err(_) => break,
                }
            }
            if heard.elapsed() > Duration::from_secs(20) && !pinged {
                pinged = true;
                ws.send(Message::Ping(Default::default())).map_err(|e| e.to_string())?;
            }
            if heard.elapsed() > Duration::from_secs(35) {
                return Err("silent".into()); // the PC slept or the network changed
            }
        }
    }
}

fn cache() -> std::path::PathBuf {
    let dir = crate::win::data_dir().join("pictures");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// Keeps the stored pictures under 200 MB; the oldest go first.
fn tidy() {
    let mut all: Vec<_> = std::fs::read_dir(cache()).into_iter().flatten().flatten().filter_map(|f| f.metadata().ok().map(|m| (m.modified().ok(), m.len(), f.path()))).collect();
    all.sort_by_key(|f| std::cmp::Reverse(f.0));
    let mut sum = 0;
    for (_, size, path) in all {
        sum += size;
        if sum > 200 << 20 {
            let _ = std::fs::remove_file(path);
        }
    }
}

pub fn encode(text: &str) -> String {
    text.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-_.".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}
