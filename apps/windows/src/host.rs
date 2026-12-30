//! Onyx Link: lets the AI use this computer over the app's own connection, only after it was switched on here.
//! Also carries out what Onyx Reflex understood. The rules are in LINK.md; everything done is written to link-log.txt.
//!
//! Nothing here answers a permission or password prompt: windows of Windows Security and of Onyx itself are off limits.
use crate::reflex::{self, Command, Control, Event, Matcher, Phase, Scene};
use base64::Engine;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    fs,
    io::{Read, Write},
    os::windows::{io::AsRawHandle, process::CommandExt},
    path::{Path, PathBuf},
    process::Stdio,
    sync::{
        Arc, Mutex, MutexGuard, OnceLock, Weak,
        atomic::{AtomicBool, Ordering::SeqCst},
        mpsc,
    },
    time::{Duration, Instant},
};
use windows::{
    Media::Control::{GlobalSystemMediaTransportControlsSession as Player, GlobalSystemMediaTransportControlsSessionManager as Players},
    Win32::{
        Foundation::{COLORREF, CloseHandle, HANDLE, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
        Graphics::{
            Dwm::{DWMWA_CLOAKED, DWMWA_WINDOW_CORNER_PREFERENCE, DwmGetWindowAttribute, DwmSetWindowAttribute},
            Gdi::*,
        },
        Media::Audio::{Endpoints::IAudioEndpointVolume, IMMDeviceEnumerator, MMDeviceEnumerator, eMultimedia, eRender},
        Security::Cryptography::{BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom},
        System::{
            Com::{CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree},
            LibraryLoader::GetModuleHandleW,
            SystemInformation::GetLocalTime,
            JobObjects::*,
            Threading::{OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION, QueryFullProcessImageNameW},
        },
        UI::{
            Accessibility::*,
            Input::KeyboardAndMouse::*,
            Shell::{BHID_EnumItems, FOLDERID_AppsFolder, IEnumShellItems, IShellItem, KF_FLAG_DEFAULT, SHGetKnownFolderItem, SIGDN, SIGDN_NORMALDISPLAY, SIGDN_PARENTRELATIVEPARSING, ShellExecuteW},
            WindowsAndMessaging::*,
        },
    },
    core::{BOOL, HSTRING, Interface, PCWSTR, PWSTR, w},
};

type Answer = Result<Vec<Value>, String>;
const NO_WINDOW: u32 = 0x0800_0000;
const MOST_TEXT: usize = 200_000;
/// Prompts only a person may answer, and Onyx, whose Approve button must never be pressed by the AI itself.
const OFF_LIMITS: [&str; 6] = ["consent.exe", "credentialuibroker.exe", "logonui.exe", "lockapp.exe", "sechealthui.exe", "onyx.exe"];

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Level {
    Off,
    Ask,
    Full,
}

impl Level {
    fn word(self) -> &'static str {
        match self {
            Level::Off => "off",
            Level::Ask => "ask",
            Level::Full => "full",
        }
    }
}

struct State {
    level: Level,
    id: String,
    secret: String,
    online: bool,
    calls: HashMap<String, Arc<AtomicBool>>, // running, with their "please stop" flag
    doing: String,
    last: Instant,
    reflex: Option<String>, // the session that listens now
    sign: bool,
    notes: Vec<Value>,
}

struct Inner {
    send: Box<dyn Fn(Value) + Send + Sync>,
    wake: Box<dyn Fn() + Send + Sync>,
    folder: PathBuf,
    state: Mutex<State>,
    scene: Mutex<Arc<Scene>>,
    apps: OnceLock<Vec<(String, String)>>, // name and Windows' id for it
    ui: mpsc::Sender<UiJob>,
    words: mpsc::Sender<Heard>,
    halt: AtomicBool, // Reflex was stopped, also in the middle of typing
}

struct Heard {
    session: String,
    text: String,
    last: bool,
    remote: bool,
    at: Instant,
    kind: HeardKind,
}
#[derive(PartialEq)]
enum HeardKind {
    Words,
    Confirm(bool),
    Look, // the names on the screen are known now
    Stop,
}

type UiJob = Box<dyn FnOnce(&mut Hands) + Send>;

#[derive(Clone)]
pub struct Host(Arc<Inner>);

fn locked<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

fn said(text: impl Into<String>) -> Answer {
    Ok(vec![json!({"type": "text", "text": text.into()})])
}

fn plain(e: windows::core::Error) -> String {
    e.message()
}

fn random() -> String {
    let mut data = [0u8; 16];
    let _ = unsafe { BCryptGenRandom(None, &mut data, BCRYPT_USE_SYSTEM_PREFERRED_RNG) };
    data.iter().map(|b| format!("{b:02x}")).collect()
}

impl Host {
    /// `send` puts a message on the app's signed-in connection, `wake` redraws the app, `folder` is the app's data folder.
    pub fn new(folder: PathBuf, send: impl Fn(Value) + Send + Sync + 'static, wake: impl Fn() + Send + Sync + 'static) -> Self {
        let saved: Value = fs::read(folder.join("link.json")).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or(Value::Null);
        let (ui, jobs) = mpsc::channel::<UiJob>();
        let (words, heard) = mpsc::channel();
        let state = State {
            level: match saved["control"].as_str() { Some("ask") => Level::Ask, Some("full") => Level::Full, _ => Level::Off },
            id: saved["id"].as_str().map_or_else(random, str::to_owned),
            secret: saved["secret"].as_str().map_or_else(random, str::to_owned),
            online: false,
            calls: HashMap::new(),
            doing: String::new(),
            last: Instant::now(),
            reflex: None,
            sign: false,
            notes: vec![],
        };
        let inner = Arc::new(Inner { send: Box::new(send), wake: Box::new(wake), folder, state: Mutex::new(state), scene: Mutex::default(), apps: OnceLock::new(), ui, words, halt: AtomicBool::new(false) });
        if saved.is_null() {
            inner.save(); // the id stays the same from now on
        }
        let (weak, first) = (Arc::downgrade(&inner), Arc::downgrade(&inner));
        std::thread::spawn(move || {
            let mut hands = Hands::new();
            if let Some(host) = first.upgrade() {
                host.apps(); // the first time takes about a second, too long for the first command
            }
            while let Ok(job) = jobs.recv() {
                job(&mut hands);
            }
        });
        std::thread::spawn(move || listen(weak, heard));
        Host(inner)
    }

    pub fn level(&self) -> Level {
        locked(&self.0.state).level
    }

    /// What is being done here for the AI at this moment, if anything.
    pub fn doing(&self) -> Option<String> {
        locked(&self.0.state).busy()
    }

    /// Only the switch in this computer's own settings calls this.
    pub fn set_level(&self, level: Level) {
        locked(&self.0.state).level = level;
        self.0.save();
        self.0.log(&format!("LINK {}", level.word()));
        if level == Level::Off {
            self.0.stop_calls();
        }
        self.0.register();
    }

    /// Call when the connection is up.
    pub fn connected(&self) {
        locked(&self.0.state).online = true;
        self.0.register();
    }

    /// Call when the connection is lost, on sign out, and when the app closes.
    pub fn disconnected(&self) {
        if std::mem::replace(&mut locked(&self.0.state).online, false) {
            self.0.stop_calls();
            self.0.stop_reflex("The connection was lost");
        }
    }

    /// The Stop button: ends what is running and switches control off, so the AI cannot simply go on.
    pub fn stop(&self) {
        self.0.stop_everything();
    }

    /// Words from this computer's own microphone. Works with control off: the person is right here.
    pub fn hear(&self, session: &str, text: &str, last: bool) {
        self.0.hear(session, text, last, false, HeardKind::Words);
    }
    pub fn confirm(&self, session: &str, ok: bool) {
        self.0.hear(session, "", false, false, HeardKind::Confirm(ok));
    }

    /// What Reflex did, for the screen: {"type":"reflexDid","session","state","words","ms"}, see LINK.md part 3.
    pub fn notes(&self) -> Vec<Value> {
        std::mem::take(&mut locked(&self.0.state).notes)
    }

    /// Give every message from the server to this first. True when it was meant for the host.
    pub fn handle(&self, m: &Value) -> bool {
        let text = |k: &str| m[k].as_str().unwrap_or_default().to_owned();
        match m["type"].as_str() {
            Some("deviceCall") => self.0.call(m),
            Some("deviceStop") => match m["call"].as_str() {
                Some(id) => {
                    if let Some(c) = locked(&self.0.state).calls.get(id) {
                        c.store(true, SeqCst);
                    }
                }
                None => self.0.stop_everything(),
            },
            Some("reflex") => {
                if self.level() != Level::Off {
                    self.0.hear(&text("session"), &text("text"), m["final"] == true, true, HeardKind::Words);
                } else {
                    (self.0.send)(json!({"op": "reflexDid", "session": text("session"), "state": "failed", "words": "Control is off on that computer"}));
                }
            }
            Some("reflexAnswer") => self.0.hear(&text("session"), "", false, true, HeardKind::Confirm(m["ok"] == true)),
            _ => return false,
        }
        true
    }
}

impl State {
    fn busy(&self) -> Option<String> {
        (!self.calls.is_empty() || (!self.doing.is_empty() && self.last.elapsed() < Duration::from_secs(12))).then(|| self.doing.clone())
    }
}

impl Inner {
    fn save(&self) {
        let v = {
            let s = locked(&self.state);
            json!({"id": s.id, "secret": s.secret, "control": s.level.word()})
        };
        let _ = fs::create_dir_all(&self.folder);
        let _ = fs::write(self.folder.join("link.json"), v.to_string());
    }

    fn register(&self) {
        let s = locked(&self.state);
        if s.online {
            let name = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows PC".into());
            (self.send)(json!({"op": "device", "id": s.id, "secret": s.secret, "name": name, "system": "windows", "home": false, "steer": false,
                "control": s.level.word(),
                "abilities": ["run", "read_file", "write_file", "list_files", "screenshot", "tree", "click", "move", "drag", "type", "keys", "scroll", "open", "reflex"]}));
        }
    }

    fn log(&self, line: &str) {
        let t = unsafe { GetLocalTime() };
        let line: String = line.chars().map(|c| if c.is_control() { ' ' } else { c }).take(1500).collect();
        let path = self.folder.join("link-log.txt");
        if fs::metadata(&path).is_ok_and(|m| m.len() > 5 << 20) {
            let _ = fs::rename(&path, self.folder.join("link-log-old.txt"));
        }
        if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(path) {
            let _ = writeln!(f, "{:04}-{:02}-{:02} {:02}:{:02}:{:02}  {line}", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
        }
    }

    fn stop_calls(&self) {
        for c in locked(&self.state).calls.values() {
            c.store(true, SeqCst);
        }
    }

    fn stop_reflex(&self, why: &str) {
        // cleared at once, so that nothing that is already decided still happens
        if locked(&self.state).reflex.take().is_some() {
            self.halt.store(true, SeqCst);
            let _ = self.words.send(Heard { session: String::new(), text: why.into(), last: false, remote: false, at: Instant::now(), kind: HeardKind::Stop });
        }
    }

    fn stop_everything(self: &Arc<Self>) {
        self.log("STOP by the user");
        self.stop_calls();
        self.stop_reflex("Stopped");
        if locked(&self.state).level != Level::Off {
            Host(self.clone()).set_level(Level::Off);
        }
        (self.wake)();
    }

    fn hear(self: &Arc<Self>, session: &str, text: &str, last: bool, remote: bool, kind: HeardKind) {
        let _ = self.words.send(Heard { session: session.into(), text: text.into(), last, remote, at: Instant::now(), kind });
    }

    /// Reads apps, windows and controls in the background, so that matching never waits for them.
    fn look(self: &Arc<Self>) {
        let me = self.clone();
        let _ = self.ui.send(Box::new(move |hands| {
            let seen = |scene: Scene| {
                *locked(&me.scene) = Arc::new(scene);
                let _ = me.words.send(Heard { session: String::new(), text: String::new(), last: false, remote: false, at: Instant::now(), kind: HeardKind::Look });
            };
            let apps: Vec<String> = me.apps().iter().map(|a| a.0.clone()).collect();
            let windows: Vec<String> = windows_list().into_iter().map(|w| w.1).collect();
            seen(Scene { apps: apps.clone(), windows: windows.clone(), controls: vec![] });
            let _ = hands.read_window(target()); // takes longer, so the rest is usable before
            let controls = hands.parts.iter().filter(|p| !p.name.is_empty()).map(|p| Control { name: p.name.clone(), harmless: ["Tab", "List item", "Tree item"].contains(&p.kind) }).collect();
            seen(Scene { apps, windows, controls });
        }));
    }

    fn apps(&self) -> &[(String, String)] {
        self.apps.get_or_init(|| installed_apps().unwrap_or_default())
    }

    fn call(self: &Arc<Self>, m: &Value) {
        let text = |k: &str| m[k].as_str().unwrap_or_default().to_owned();
        let (id, tool, args) = (text("call"), text("tool"), m["args"].clone());
        let refuse = {
            let s = locked(&self.state);
            match s.level {
                _ if !s.online => Some("This computer is not connected."),
                Level::Off => Some("Control is off on this computer. The user can switch it on in Onyx, on that computer."),
                Level::Ask if m["approved"] != true => Some("This computer asks before every action, and this one was not approved."),
                _ => None,
            }
        };
        let brief = brief(&tool, &args);
        self.log(&format!("{} | chat {} | {brief}", if refuse.is_some() { "REFUSED" } else { "START" }, text("chat")));
        if let Some(why) = refuse {
            (self.send)(json!({"op": "deviceResult", "call": id, "ok": false, "content": [{"type": "text", "text": why}]}));
            return;
        }
        let stop = Arc::new(AtomicBool::new(false));
        {
            let mut s = locked(&self.state);
            s.calls.insert(id.clone(), stop.clone());
            (s.doing, s.last) = (brief.clone(), Instant::now());
        }
        self.show_sign();
        (self.wake)();
        let (me, call) = (self.clone(), id.clone());
        let finish = move |answer: Answer| {
            {
                let mut s = locked(&me.state);
                s.calls.remove(&id);
                s.last = Instant::now();
            }
            let ok = answer.is_ok();
            let why = answer.as_ref().err().map(|e| format!(" | {e}")).unwrap_or_default();
            me.log(&format!("{} | {brief}{why}", if ok { "DONE" } else { "FAILED" }));
            let content = answer.unwrap_or_else(|e| vec![json!({"type": "text", "text": e})]);
            (me.send)(json!({"op": "deviceResult", "call": id, "ok": ok, "content": content}));
            (me.wake)();
        };
        let me = self.clone();
        if ["screenshot", "tree", "click", "move", "drag", "type", "keys", "scroll", "open"].contains(&tool.as_str()) {
            let _ = self.ui.send(Box::new(move |hands| finish(if stop.load(SeqCst) { Err("Stopped by the user.".into()) } else { hands.tool(&me, &tool, &args, &stop) })));
        } else {
            std::thread::spawn(move || {
                finish(match tool.as_str() {
                    "run" => run(&args, &stop, |text| (me.send)(json!({"op": "deviceOutput", "call": call, "text": text}))),
                    "read_file" => read_file(&args),
                    "write_file" => write_file(&args),
                    "list_files" => list_files(&args),
                    other => Err(format!("This computer has no tool named {other}.")),
                })
            });
        }
    }

    /// The sign that is on screen while this computer is being used.
    fn show_sign(self: &Arc<Self>) {
        if !std::mem::replace(&mut locked(&self.state).sign, true) {
            let me = self.clone();
            std::thread::spawn(move || {
                let _ = sign(&me);
                locked(&me.state).sign = false;
            });
        }
    }
}

fn brief(tool: &str, args: &Value) -> String {
    let a = |k: &str| args[k].as_str().unwrap_or_default();
    match tool {
        "run" => format!("Running: {}", a("command")),
        "read_file" => format!("Reading {}", a("path")),
        "write_file" => format!("Writing {} ({} characters)", a("path"), a("text").chars().count()),
        "list_files" => format!("Looking in {}", a("path")),
        "screenshot" => "Looking at the screen".into(),
        "tree" => "Reading a window".into(),
        "click" if args["name"].is_string() => format!("Clicking {}", a("name")),
        "click" if args["id"].is_u64() => format!("Clicking item {}", args["id"]),
        "click" => format!("Clicking at {}, {}", args["x"], args["y"]),
        "move" => "Moving the mouse".into(),
        "drag" => format!("Dragging to {}, {}", args["to_x"], args["to_y"]),
        "type" => format!("Typing: {}", a("text")),
        "keys" => format!("Pressing {}", a("keys")),
        "scroll" => "Scrolling".into(),
        "open" => format!("Opening {}", a("name")),
        other => other.into(),
    }
}

// Terminal and files

/// Holds a command and everything it starts. Windows ends them all when this app ends, even if it crashes.
struct Job(HANDLE);

impl Job {
    fn new(child: &std::process::Child) -> windows::core::Result<Self> {
        unsafe {
            let job = Job(CreateJobObjectW(None, PCWSTR::null())?);
            job.end_with_app(true)?;
            AssignProcessToJobObject(job.0, HANDLE(child.as_raw_handle()))?;
            Ok(job)
        }
    }

    fn end_with_app(&self, on: bool) -> windows::core::Result<()> {
        let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
        if on {
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        }
        unsafe { SetInformationJobObject(self.0, JobObjectExtendedLimitInformation, &info as *const _ as *const _, size_of_val(&info) as u32) }
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        let _ = unsafe { CloseHandle(self.0) };
    }
}

/// PowerShell as the signed-in user. Nothing can be typed into it, so a password question ends instead of waiting.
fn run(args: &Value, stop: &AtomicBool, live: impl Fn(&str)) -> Answer {
    let command = args["command"].as_str().filter(|c| !c.trim().is_empty()).ok_or("No command was given.")?;
    let limit = Duration::from_secs(args["timeout"].as_u64().unwrap_or(120).clamp(1, 1800));
    let folder = args["cwd"].as_str().filter(|c| !c.is_empty()).map(PathBuf::from).or_else(|| std::env::var_os("USERPROFILE").map(PathBuf::from)).unwrap_or_default();
    if !folder.is_dir() {
        return Err(format!("There is no folder {}", folder.display()));
    }
    // given as base64, so that no quote in the command can change its meaning
    let script = format!("$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)\n{command}\nif ($LASTEXITCODE) {{ exit $LASTEXITCODE }}");
    let coded = base64::engine::general_purpose::STANDARD.encode(script.encode_utf16().flat_map(u16::to_le_bytes).collect::<Vec<u8>>());
    let mut child = std::process::Command::new("powershell.exe")
        .args(["-NoLogo", "-NoProfile", "-NonInteractive", "-OutputFormat", "Text", "-EncodedCommand", &coded])
        .current_dir(folder)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .creation_flags(NO_WINDOW)
        .spawn()
        .map_err(|e| e.to_string())?;
    let job = Job::new(&child).map_err(|e| {
        let _ = child.kill(); // without it, Stop could not be kept
        plain(e)
    })?;
    let (tx, rx) = mpsc::channel::<Vec<u8>>();
    let readers: [Box<dyn Read + Send>; 2] = [Box::new(child.stdout.take().unwrap()), Box::new(child.stderr.take().unwrap())];
    for mut pipe in readers {
        let tx = tx.clone();
        std::thread::spawn(move || {
            let mut part = [0u8; 8192];
            while let Ok(n) = pipe.read(&mut part) {
                if n == 0 || tx.send(part[..n].to_vec()).is_err() {
                    break;
                }
            }
        });
    }
    drop(tx);
    let (begun, mut all, mut shown, mut sent) = (Instant::now(), Vec::new(), 0, Instant::now());
    let mut code = None;
    let ended = loop {
        let closed = match rx.recv_timeout(Duration::from_millis(60)) {
            Ok(part) => {
                if all.len() < MOST_TEXT {
                    all.extend(part);
                }
                false
            }
            Err(e) => e == mpsc::RecvTimeoutError::Disconnected,
        };
        if all.len() > shown && (closed || sent.elapsed() > Duration::from_millis(200)) {
            // a letter may be split between two parts, so only whole ones are shown
            let end = match std::str::from_utf8(&all[shown..]) {
                Err(e) if e.error_len().is_none() && !closed => shown + e.valid_up_to(),
                _ => all.len(),
            };
            live(&String::from_utf8_lossy(&all[shown..end]));
            (shown, sent) = (end, Instant::now());
        }
        if code.is_none() {
            code = child.try_wait().ok().flatten().map(|s| (s, Instant::now()));
        }
        // a program left running in the background may keep the pipe open
        if code.is_some_and(|c| closed || c.1.elapsed() > Duration::from_millis(800)) {
            break None;
        }
        let why = if stop.load(SeqCst) { "Stopped by the user." } else if begun.elapsed() > limit { "Stopped: it took longer than the time limit." } else { "" };
        if !why.is_empty() {
            let _ = unsafe { TerminateJobObject(job.0, 1) };
            let _ = child.wait();
            break Some(why);
        }
        if closed {
            std::thread::sleep(Duration::from_millis(20));
        }
    };
    if ended.is_none() {
        let _ = job.end_with_app(false); // a program it opened for the user stays open
    }
    let mut text = String::from_utf8_lossy(&all).trim_end().to_owned();
    if let Some(why) = ended {
        return Err(format!("{text}\n[{why}]"));
    }
    if text.is_empty() {
        text = "(no output)".into();
    }
    said(format!("{text}\n[exit code {}]", code.and_then(|c| c.0.code()).unwrap_or(-1)))
}

fn full_path(args: &Value) -> Result<PathBuf, String> {
    let path = PathBuf::from(args["path"].as_str().unwrap_or_default());
    if path.is_absolute() { Ok(path) } else { Err("Give a full path, such as C:\\Users\\name\\file.txt.".into()) }
}

fn read_file(args: &Value) -> Answer {
    let path = full_path(args)?;
    let size = fs::metadata(&path).map_err(|e| e.to_string())?.len();
    if size > 20 << 20 {
        return Err(format!("The file has {} MB. Read a part of it with run.", size >> 20));
    }
    let data = fs::read(&path).map_err(|e| e.to_string())?;
    let kind = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
    if ["png", "jpg", "jpeg"].contains(&kind.as_str()) {
        let img = image::load_from_memory(&data).map_err(|e| e.to_string())?;
        let img = if img.width().max(img.height()) > 1600 { img.thumbnail(1600, 1600) } else { img };
        return Ok(vec![picture(&img.to_rgb8())?]);
    }
    if data.contains(&0) {
        return Err("That is not a text file.".into());
    }
    let text = String::from_utf8_lossy(&data);
    let (from, total) = (args["offset"].as_u64().unwrap_or(0) as usize, text.chars().count());
    let part: String = text.chars().skip(from).take(18_000).collect();
    let end = from + part.chars().count();
    said(if end < total { format!("{part}\n[more: read again with offset {end}, {total} characters in all]") } else { part })
}

fn write_file(args: &Value) -> Answer {
    let path = full_path(args)?;
    let text = args["text"].as_str().ok_or("No text was given.")?;
    let old = fs::metadata(&path).map(|m| m.len()).ok();
    if let Some(folder) = path.parent() {
        fs::create_dir_all(folder).map_err(|e| e.to_string())?;
    }
    // complete or not at all
    let part = path.with_file_name(format!("{}.onyx-part", path.file_name().unwrap_or_default().to_string_lossy()));
    fs::write(&part, text).and_then(|_| fs::rename(&part, &path)).map_err(|e| {
        let _ = fs::remove_file(&part);
        e.to_string()
    })?;
    said(match old {
        Some(n) => format!("Replaced {} ({n} bytes before, {} now).", path.display(), text.len()),
        None => format!("Created {} ({} bytes).", path.display(), text.len()),
    })
}

fn list_files(args: &Value) -> Answer {
    let path = full_path(args)?;
    let mut rows: Vec<(bool, String)> = fs::read_dir(&path)
        .map_err(|e| e.to_string())?
        .flatten()
        .map(|e| {
            let (folder, size) = e.metadata().map(|m| (m.is_dir(), m.len())).unwrap_or_default();
            let name = e.file_name().to_string_lossy().into_owned();
            (!folder, if folder { format!("{name}\\") } else { format!("{name}  {size}") })
        })
        .collect();
    rows.sort();
    let more = rows.len().saturating_sub(500);
    let mut text: Vec<String> = rows.into_iter().take(500).map(|r| r.1).collect();
    if more > 0 {
        text.push(format!("[{more} more]"));
    }
    said(if text.is_empty() { "(empty folder)".into() } else { text.join("\n") })
}

fn picture(img: &image::RgbImage) -> Result<Value, String> {
    let mut data = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut data, 82).encode_image(img).map_err(|e| e.to_string())?;
    Ok(json!({"type": "image", "mimeType": "image/jpeg", "data": base64::engine::general_purpose::STANDARD.encode(data)}))
}

// Windows on the desktop

fn hwnd(value: isize) -> HWND {
    HWND(value as *mut _)
}

fn exe_of(h: HWND) -> String {
    unsafe {
        let mut pid = 0;
        GetWindowThreadProcessId(h, Some(&mut pid));
        if pid == std::process::id() {
            return "onyx.exe".into();
        }
        let Ok(process) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else { return String::new() };
        let (mut name, mut n) = ([0u16; 600], 600u32);
        let ok = QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, PWSTR(name.as_mut_ptr()), &mut n);
        let _ = CloseHandle(process);
        if ok.is_err() { String::new() } else { String::from_utf16_lossy(&name[..n as usize]).rsplit('\\').next().unwrap_or_default().to_lowercase() }
    }
}

/// The program a window really belongs to. Store apps, Windows Security too, are shown inside a window of another program.
fn owner(h: HWND) -> String {
    let root = unsafe { GetAncestor(h, GA_ROOT) };
    let root = if root.is_invalid() { h } else { root };
    let exe = exe_of(root);
    if exe != "applicationframehost.exe" {
        return exe;
    }
    unsafe { FindWindowExW(Some(root), None, w!("Windows.UI.Core.CoreWindow"), PCWSTR::null()) }.map(exe_of).unwrap_or_default()
}

fn allowed(h: HWND) -> Result<(), String> {
    match owner(h).as_str() {
        "" => Err("It is not clear which program that window belongs to, so it is left alone.".into()),
        "onyx.exe" => Err("Onyx's own window is off limits. The user decides there.".into()),
        exe if OFF_LIMITS.contains(&exe) => Err("That is a permission or security prompt. Only the user may answer it.".into()),
        _ => Ok(()),
    }
}

fn title(h: HWND) -> String {
    let mut text = [0u16; 512];
    let n = unsafe { GetWindowTextW(h, &mut text) };
    String::from_utf16_lossy(&text[..n.max(0) as usize])
}

/// Normal windows from front to back, without Onyx.
fn windows_list() -> Vec<(isize, String)> {
    unsafe extern "system" fn each(h: HWND, list: LPARAM) -> BOOL {
        unsafe {
            let list = &mut *(list.0 as *mut Vec<(isize, String)>);
            let mut cloaked = 0u32;
            let _ = DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut cloaked as *mut u32 as *mut _, 4);
            if IsWindowVisible(h).as_bool() && cloaked == 0 && GetWindowLongW(h, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW.0 == 0 {
                let name = title(h);
                if !name.is_empty() && name != "Program Manager" && exe_of(h) != "onyx.exe" {
                    list.push((h.0 as isize, name));
                }
            }
        }
        true.into()
    }
    let mut list: Vec<(isize, String)> = Vec::new();
    let _ = unsafe { EnumWindows(Some(each), LPARAM(&mut list as *mut _ as isize)) };
    list
}

/// The window the person means: the front one, or the one behind Onyx.
fn target() -> isize {
    let front = unsafe { GetForegroundWindow() };
    if !front.is_invalid() && exe_of(front) != "onyx.exe" && !title(front).is_empty() {
        return front.0 as isize;
    }
    windows_list().into_iter().find(|w| !unsafe { IsIconic(hwnd(w.0)) }.as_bool()).map_or(0, |w| w.0)
}

fn bring_front(value: isize) -> Result<(), String> {
    let h = hwnd(value);
    unsafe {
        if IsIconic(h).as_bool() {
            let _ = ShowWindow(h, SW_RESTORE);
            std::thread::sleep(Duration::from_millis(120)); // a minimized Store app does not show whose it is
        }
        allowed(h)?;
        if GetForegroundWindow() == h {
            return Ok(());
        }
        if !SetForegroundWindow(h).as_bool() || GetForegroundWindow() != h {
            // Windows lets a program change the front window only right after input; F24 does nothing anywhere
            send_keys(&[VK_F24])?;
            let _ = SetForegroundWindow(h);
        }
        for _ in 0..30 {
            if GetForegroundWindow() == h {
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
    Err(format!("Windows did not let \"{}\" come to the front.", title(h)))
}

fn installed_apps() -> windows::core::Result<Vec<(String, String)>> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let folder: IShellItem = SHGetKnownFolderItem(&FOLDERID_AppsFolder, KF_FLAG_DEFAULT, None)?;
        let items: IEnumShellItems = folder.BindToHandler(None, &BHID_EnumItems)?;
        let mut all = Vec::new();
        loop {
            let mut one = [None];
            if items.Next(&mut one, None).is_err() {
                break;
            }
            let [Some(item)] = one else { break };
            let name = |kind: SIGDN| {
                let p = item.GetDisplayName(kind).ok()?;
                let text = p.to_string().ok();
                CoTaskMemFree(Some(p.0 as *const _));
                text
            };
            if let (Some(n), Some(id)) = (name(SIGDN_NORMALDISPLAY), name(SIGDN_PARENTRELATIVEPARSING)) {
                all.push((n, id));
            }
        }
        Ok(all)
    }
}

/// A folder on a drive of this computer. Nothing on a network is looked at: only asking for it could already send the user's name there.
pub fn is_folder(path: &str) -> bool {
    path.as_bytes().get(1) == Some(&b':') && Path::new(path).is_dir()
}

/// Opens a folder in File Explorer. Never a file, which could be a program.
pub fn show_folder(path: &str) -> Result<(), String> {
    if is_folder(path) { start(path) } else { Err(format!("The folder {path} is not there any more.")) }
}

/// The page that chooses the models, in the person's own browser.
pub fn show_setup(address: &str) -> Result<(), String> {
    if address.starts_with("https://") || address.starts_with("http://127.0.0.1:") { start(&format!("{address}/setup")) } else { Err("Not connected to Onyx yet.".into()) }
}

/// Onyx on this PC, in the browser: while it is off, that page can choose another model.
pub fn show_here() -> Result<(), String> {
    start("http://127.0.0.1:8787")
}

fn start(what: &str) -> Result<(), String> {
    let code = unsafe { ShellExecuteW(None, w!("open"), &HSTRING::from(what), PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL) }.0 as isize;
    if code > 32 { Ok(()) } else { Err(format!("Windows could not open {what} (error {code}).")) }
}

/// An app's windows. Its name is the title, or stands after the last dash.
fn windows_of(app: &str) -> Vec<isize> {
    let full = reflex::normal(app);
    let short = full.split_once(' ').filter(|(v, _)| ["google", "microsoft", "adobe", "mozilla"].contains(v)).map_or(full.clone(), |(_, r)| r.to_owned());
    windows_list()
        .into_iter()
        .filter(|(_, t)| {
            let last = reflex::normal(t.replace(['—', '–'], "-").rsplit(" - ").next().unwrap_or(t));
            last == full || last == short || last.ends_with(&format!(" {full}"))
        })
        .map(|w| w.0)
        .collect()
}

// Keyboard and mouse

fn key_input(key: VIRTUAL_KEY, letter: u16, up: bool) -> INPUT {
    let mut flags = if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) };
    if letter != 0 {
        flags |= KEYEVENTF_UNICODE;
    }
    if [VK_LEFT, VK_RIGHT, VK_UP, VK_DOWN, VK_HOME, VK_END, VK_PRIOR, VK_NEXT, VK_INSERT, VK_DELETE, VK_LWIN].contains(&key) {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: key, wScan: letter, dwFlags: flags, time: 0, dwExtraInfo: 0 } } }
}

fn send_input(all: &[INPUT]) -> Result<(), String> {
    let n = unsafe { SendInput(all, size_of::<INPUT>() as i32) };
    if n as usize == all.len() { Ok(()) } else { Err("Windows blocked the input. The window in front probably runs as administrator.".into()) }
}

fn send_keys(keys: &[VIRTUAL_KEY]) -> Result<(), String> {
    let down = keys.iter().map(|k| key_input(*k, 0, false));
    send_input(&down.chain(keys.iter().rev().map(|k| key_input(*k, 0, true))).collect::<Vec<_>>())
}

fn key_named(name: &str) -> Option<VIRTUAL_KEY> {
    Some(match name {
        "ctrl" | "control" => VK_CONTROL,
        "shift" => VK_SHIFT,
        "alt" => VK_MENU,
        "win" | "windows" | "cmd" => VK_LWIN,
        "enter" | "return" => VK_RETURN,
        "esc" | "escape" => VK_ESCAPE,
        "tab" => VK_TAB,
        "space" => VK_SPACE,
        "backspace" => VK_BACK,
        "delete" | "del" => VK_DELETE,
        "insert" => VK_INSERT,
        "home" => VK_HOME,
        "end" => VK_END,
        "pageup" => VK_PRIOR,
        "pagedown" => VK_NEXT,
        "up" => VK_UP,
        "down" => VK_DOWN,
        "left" => VK_LEFT,
        "right" => VK_RIGHT,
        "plus" => VK_OEM_PLUS,
        "minus" => VK_OEM_MINUS,
        "comma" => VK_OEM_COMMA,
        "period" => VK_OEM_PERIOD,
        n if n.len() == 1 && n.as_bytes()[0].is_ascii_alphanumeric() => VIRTUAL_KEY(n.as_bytes()[0].to_ascii_uppercase() as u16),
        n => VIRTUAL_KEY(VK_F1.0 + n.strip_prefix('f')?.parse::<u16>().ok().filter(|f| (1..=12).contains(f))? - 1),
    })
}

fn type_text(text: &str, stop: &AtomicBool) -> Result<(), String> {
    let front = unsafe { GetForegroundWindow() };
    for part in text.replace("\r\n", "\n").chars().collect::<Vec<_>>().chunks(40) {
        let now = unsafe { GetForegroundWindow() };
        allowed(now)?;
        if now != front || stop.load(SeqCst) {
            return Err("Typing ended early, because the user stopped it or another window came to the front.".into());
        }
        let mut all = Vec::new();
        for c in part {
            if *c == '\n' {
                all.extend([key_input(VK_RETURN, 0, false), key_input(VK_RETURN, 0, true)]);
            } else {
                for u in c.encode_utf16(&mut [0u16; 2]) {
                    all.extend([key_input(VIRTUAL_KEY(0), *u, false), key_input(VIRTUAL_KEY(0), *u, true)]);
                }
            }
        }
        send_input(&all)?;
        std::thread::sleep(Duration::from_millis(12));
    }
    Ok(())
}

fn mouse_input(at: POINT, flags: MOUSE_EVENT_FLAGS) -> INPUT {
    let (x0, y0, w, h) = unsafe {
        (GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN), GetSystemMetrics(SM_CXVIRTUALSCREEN).max(2), GetSystemMetrics(SM_CYVIRTUALSCREEN).max(2))
    };
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx: ((at.x - x0) as i64 * 65535 / (w - 1) as i64) as i32,
                dy: ((at.y - y0) as i64 * 65535 / (h - 1) as i64) as i32,
                mouseData: 0,
                dwFlags: flags | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}

/// Moves the mouse where everybody can follow it: quick at first, slower near the goal.
fn glide(to: POINT, stop: &AtomicBool) -> Result<(), String> {
    let mut from = POINT::default();
    unsafe { GetCursorPos(&mut from) }.map_err(plain)?;
    let (dx, dy) = ((to.x - from.x) as f32, (to.y - from.y) as f32);
    let steps = (dx.hypot(dy) / 40.).clamp(1., 24.) as i32;
    for n in 1..=steps {
        if stop.load(SeqCst) {
            return Err("Stopped by the user.".into());
        }
        let t = 1. - (1. - n as f32 / steps as f32).powi(3);
        send_input(&[mouse_input(POINT { x: from.x + (dx * t).round() as i32, y: from.y + (dy * t).round() as i32 }, MOUSEEVENTF_MOVE)])?;
        std::thread::sleep(Duration::from_millis(14));
    }
    Ok(())
}

fn drag(from: POINT, to: POINT, stop: &AtomicBool) -> Result<(), String> {
    unsafe {
        allowed(WindowFromPoint(from))?;
        allowed(WindowFromPoint(to))?;
    }
    glide(from, stop)?;
    send_input(&[mouse_input(from, MOUSEEVENTF_MOVE), mouse_input(from, MOUSEEVENTF_LEFTDOWN)])?;
    std::thread::sleep(Duration::from_millis(60));
    let moved = glide(to, stop);
    std::thread::sleep(Duration::from_millis(60));
    let mut at = to;
    if moved.is_err() {
        let _ = unsafe { GetCursorPos(&mut at) };
    }
    send_input(&[mouse_input(at, MOUSEEVENTF_LEFTUP)])?; // the button never stays down
    moved
}

fn click_at(at: POINT, button: &str, twice: bool) -> Result<(), String> {
    unsafe {
        allowed(WindowFromPoint(at))?;
        let mouse = |flags| mouse_input(at, flags);
        let (down, up) = match button {
            "right" => (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
            "middle" => (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
            _ => (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
        };
        let mut all = vec![mouse(MOUSEEVENTF_MOVE), mouse(down), mouse(up)];
        if twice {
            all.extend([mouse(down), mouse(up)]);
        }
        send_input(&all)
    }
}

/// The wheel, sent to the window itself so that the mouse stays where it is. Without a point: the middle of the window.
fn wheel(value: isize, steps: i32, at: Option<POINT>) -> Result<(), String> {
    unsafe {
        let mut r = RECT::default();
        GetWindowRect(hwnd(value), &mut r).map_err(plain)?;
        let at = at.unwrap_or(POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 });
        let under = WindowFromPoint(at);
        let to = if GetAncestor(under, GA_ROOT) == hwnd(value) { under } else { hwnd(value) };
        allowed(to)?;
        let turn: i16 = if steps > 0 { -120 } else { 120 };
        for _ in 0..steps.abs() {
            PostMessageW(Some(to), WM_MOUSEWHEEL, WPARAM((turn as u16 as usize) << 16), LPARAM(((at.y & 0xFFFF) << 16 | at.x & 0xFFFF) as isize)).map_err(plain)?;
        }
    }
    Ok(())
}

// Screen and controls

struct Part {
    element: IUIAutomationElement,
    kind: &'static str,
    name: String,
    area: RECT,
}

/// Lives on one thread and holds what was last seen, so ids and picture positions keep their meaning.
struct Hands {
    ui: Option<IUIAutomation>,
    parts: Vec<Part>,
    window: isize,
    shot: (i32, i32, f64), // where the last screenshot began, and how much it was shrunk
}

#[allow(non_upper_case_globals)]
fn kind_name(id: UIA_CONTROLTYPE_ID) -> Option<&'static str> {
    Some(match id {
        UIA_ButtonControlTypeId | UIA_SplitButtonControlTypeId => "Button",
        UIA_EditControlTypeId => "Text field",
        UIA_DocumentControlTypeId => "Document",
        UIA_CheckBoxControlTypeId => "Checkbox",
        UIA_RadioButtonControlTypeId => "Option",
        UIA_ComboBoxControlTypeId => "Dropdown",
        UIA_HyperlinkControlTypeId => "Link",
        UIA_MenuItemControlTypeId => "Menu item",
        UIA_TabItemControlTypeId => "Tab",
        UIA_ListItemControlTypeId | UIA_DataItemControlTypeId => "List item",
        UIA_TreeItemControlTypeId => "Tree item",
        UIA_SliderControlTypeId => "Slider",
        UIA_TextControlTypeId => "Text",
        UIA_ImageControlTypeId => "Picture",
        _ => return None,
    })
}

impl Hands {
    fn new() -> Self {
        let ui: Option<IUIAutomation> = unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            CoCreateInstance(&CUIAutomation8, None, CLSCTX_ALL).ok()
        };
        if let Some(two) = ui.as_ref().and_then(|u| u.cast::<IUIAutomation2>().ok()) {
            unsafe {
                let _ = two.SetConnectionTimeout(1500); // a hung program must not hang us
                let _ = two.SetTransactionTimeout(2500);
            }
        }
        Hands { ui, parts: vec![], window: 0, shot: (0, 0, 1.) }
    }

    fn read_window(&mut self, window: isize) -> Result<(), String> {
        self.parts.clear();
        self.window = window;
        if window == 0 {
            return Err("There is no window.".into());
        }
        allowed(hwnd(window))?;
        let ui = self.ui.as_ref().ok_or("Reading windows is not available.")?;
        let parts = &mut self.parts;
        let mut read = || -> windows::core::Result<()> {
            unsafe {
                // everything is fetched in one go, which is many times faster than asking each control
                let cache = ui.CreateCacheRequest()?;
                for p in [UIA_NamePropertyId, UIA_ControlTypePropertyId, UIA_BoundingRectanglePropertyId, UIA_IsPasswordPropertyId] {
                    cache.AddProperty(p)?;
                }
                let shown = ui.CreatePropertyCondition(UIA_IsOffscreenPropertyId, &false.into())?;
                let all = ui.ElementFromHandle(hwnd(window))?.FindAllBuildCache(TreeScope_Descendants, &ui.CreateAndCondition(&shown, &ui.ControlViewCondition()?)?, &cache)?;
                for i in 0..all.Length()?.min(3000) {
                    let element = all.GetElement(i)?;
                    let Some(kind) = kind_name(element.CachedControlType()?) else { continue };
                    let name = element.CachedName().map(|n| n.to_string()).unwrap_or_default();
                    let mut name: String = name.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(160).collect();
                    let area = element.CachedBoundingRectangle()?;
                    if area.right <= area.left || (name.is_empty() && !["Text field", "Document", "Dropdown"].contains(&kind)) {
                        continue;
                    }
                    if element.CachedIsPassword().is_ok_and(|p| p.as_bool()) {
                        name += " (password: only the user fills this in)";
                    }
                    parts.push(Part { element, kind, name, area });
                    if parts.len() >= 600 {
                        break;
                    }
                }
                Ok(())
            }
        };
        read().map_err(|e| format!("The window could not be read: {}", e.message()))
    }

    /// The mouse goes to the control first, so that a person sees what is pressed.
    fn point_at(&self, n: usize, stop: &AtomicBool) -> Result<(), String> {
        let Some(part) = self.parts.get(n) else { return Ok(()) };
        let r = unsafe { part.element.CurrentBoundingRectangle() }.unwrap_or(part.area);
        if r.right > r.left && r.bottom > r.top { glide(POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 }, stop) } else { Ok(()) }
    }

    /// A point given in the last screenshot.
    fn spot(&self, args: &Value, x: &str, y: &str) -> Option<POINT> {
        let (x, y) = (args[x].as_f64()?, args[y].as_f64()?);
        Some(POINT { x: self.shot.0 + (x / self.shot.2) as i32, y: self.shot.1 + (y / self.shot.2) as i32 })
    }

    fn press(&self, n: usize) -> Result<String, String> {
        let part = self.parts.get(n).ok_or("There is no control with that id. Read the window again.")?;
        allowed(hwnd(self.window))?;
        unsafe {
            // the control's own action needs no mouse
            let e = &part.element;
            let done = match part.kind {
                "Tab" | "List item" | "Tree item" | "Option" => e.GetCurrentPatternAs::<IUIAutomationSelectionItemPattern>(UIA_SelectionItemPatternId).and_then(|p| p.Select()).is_ok(),
                "Checkbox" => e.GetCurrentPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId).and_then(|p| p.Toggle()).is_ok(),
                "Text field" | "Document" => e.SetFocus().is_ok(),
                _ => e.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId).and_then(|p| p.Invoke()).is_ok(),
            };
            if !done {
                bring_front(self.window)?;
                let r = e.CurrentBoundingRectangle().unwrap_or(part.area);
                click_at(POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 }, "left", false)?;
            }
        }
        Ok(format!("Clicked {}", if part.name.is_empty() { part.kind } else { &part.name }))
    }

    fn named(&self, name: &str, nth: usize) -> Option<usize> {
        let want = reflex::normal(name);
        let hits: Vec<usize> = (0..self.parts.len()).filter(|&i| reflex::normal(&self.parts[i].name) == want).collect();
        let useful: Vec<usize> = hits.iter().copied().filter(|&i| !["Text", "Picture"].contains(&self.parts[i].kind)).collect();
        let hits = if useful.is_empty() { hits } else { useful };
        hits.get(nth % hits.len().max(1)).copied()
    }

    fn screenshot(&mut self, screen: usize) -> Result<Value, String> {
        unsafe extern "system" fn each(_: HMONITOR, _: HDC, area: *mut RECT, list: LPARAM) -> BOOL {
            unsafe { (*(list.0 as *mut Vec<RECT>)).push(*area) };
            true.into()
        }
        unsafe {
            let mut screens: Vec<RECT> = Vec::new();
            let _ = EnumDisplayMonitors(None, None, Some(each), LPARAM(&mut screens as *mut _ as isize));
            screens.sort_by_key(|r| (r.left != 0 || r.top != 0, r.left)); // the main one first
            let r = *screens.get(screen).ok_or(format!("There are {} screens, counted from 0.", screens.len()))?;
            let (w, h) = (r.right - r.left, r.bottom - r.top);
            let from = GetDC(None);
            let to = CreateCompatibleDC(Some(from));
            let bitmap = CreateCompatibleBitmap(from, w, h);
            let old = SelectObject(to, bitmap.into());
            let copied = BitBlt(to, 0, 0, w, h, Some(from), r.left, r.top, SRCCOPY | CAPTUREBLT);
            let mut mouse = CURSORINFO { cbSize: size_of::<CURSORINFO>() as u32, ..Default::default() };
            if GetCursorInfo(&mut mouse).is_ok() && mouse.flags == CURSOR_SHOWING {
                let mut icon = ICONINFO::default();
                if GetIconInfo(mouse.hCursor.into(), &mut icon).is_ok() {
                    let (x, y) = (mouse.ptScreenPos.x - r.left - icon.xHotspot as i32, mouse.ptScreenPos.y - r.top - icon.yHotspot as i32);
                    let _ = DrawIconEx(to, x, y, mouse.hCursor.into(), 0, 0, 0, None, DI_NORMAL);
                    let _ = DeleteObject(icon.hbmMask.into());
                    let _ = DeleteObject(icon.hbmColor.into());
                }
            }
            SelectObject(to, old);
            let mut info = BITMAPINFO::default();
            info.bmiHeader = BITMAPINFOHEADER { biSize: size_of::<BITMAPINFOHEADER>() as u32, biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, ..Default::default() };
            let mut data = vec![0u8; (w * h * 4) as usize];
            let lines = GetDIBits(to, bitmap, 0, h as u32, Some(data.as_mut_ptr() as *mut _), &mut info, DIB_RGB_COLORS);
            let _ = DeleteObject(bitmap.into());
            let _ = DeleteDC(to);
            ReleaseDC(None, from);
            if copied.is_err() || lines == 0 {
                return Err("The screen cannot be captured now. It may be locked or showing a permission prompt.".into());
            }
            let rgb: Vec<u8> = data.chunks_exact(4).flat_map(|p| [p[2], p[1], p[0]]).collect();
            let img = image::RgbImage::from_raw(w as u32, h as u32, rgb).ok_or("The picture is damaged.")?;
            let scale = (1600. / w.max(h) as f64).min(1.);
            self.shot = (r.left, r.top, scale);
            picture(&if scale < 1. { image::imageops::thumbnail(&img, (w as f64 * scale) as u32, (h as f64 * scale) as u32) } else { img })
        }
    }

    fn tool(&mut self, host: &Arc<Inner>, tool: &str, args: &Value, stop: &AtomicBool) -> Answer {
        let text = |k: &str| args[k].as_str().unwrap_or_default();
        let window = || -> Result<isize, String> {
            let want = reflex::normal(text("window"));
            if want.is_empty() {
                return Ok(target());
            }
            windows_list().into_iter().find(|w| reflex::normal(&w.1).contains(&want)).map(|w| w.0).ok_or(format!("No window has \"{}\" in its title.", text("window")))
        };
        match tool {
            "screenshot" => {
                let shot = self.screenshot(args["screen"].as_u64().unwrap_or(0) as usize)?;
                Ok(vec![json!({"type": "text", "text": format!("Front window: {}", title(unsafe { GetForegroundWindow() }))}), shot])
            }
            "tree" => {
                let window = window()?;
                self.read_window(window)?;
                let rows: Vec<String> = self.parts.iter().enumerate().map(|(i, p)| format!("[{i}] {} \"{}\"", p.kind, p.name)).collect();
                let others: Vec<String> = windows_list().into_iter().map(|w| w.1).collect();
                said(format!("Window: {}\n{}\n\nAll windows: {}", title(hwnd(window)), if rows.is_empty() { "(it shows no readable controls; use a screenshot)".into() } else { rows.join("\n") }, others.join(" | ")))
            }
            "click" => {
                if let Some(id) = args["id"].as_u64() {
                    self.point_at(id as usize, stop)?;
                    return said(self.press(id as usize)?);
                }
                if args["name"].is_string() {
                    self.read_window(window()?)?;
                    let n = self.named(text("name"), 0).ok_or(format!("Nothing here is named \"{}\". Read the window to see the names.", text("name")))?;
                    self.point_at(n, stop)?;
                    return said(self.press(n)?);
                }
                let at = self.spot(args, "x", "y").ok_or("Give an id, a name, or x and y in the last screenshot.")?;
                allowed(unsafe { WindowFromPoint(at) })?;
                glide(at, stop)?;
                click_at(at, text("button"), args["double"] == true)?;
                said("Clicked.")
            }
            "move" => {
                glide(self.spot(args, "x", "y").ok_or("Give x and y in the last screenshot.")?, stop)?;
                said("Moved.")
            }
            "drag" => {
                let points = self.spot(args, "x", "y").zip(self.spot(args, "to_x", "to_y"));
                let (from, to) = points.ok_or("Give x, y, to_x and to_y in the last screenshot.")?;
                drag(from, to, stop)?;
                said("Dragged.")
            }
            "type" => {
                type_text(text("text"), stop)?;
                said(format!("Typed into \"{}\".", title(unsafe { GetForegroundWindow() })))
            }
            "keys" => {
                for combination in text("keys").split_whitespace() {
                    allowed(unsafe { GetForegroundWindow() })?;
                    let keys: Option<Vec<VIRTUAL_KEY>> = combination.to_lowercase().split('+').map(key_named).collect();
                    send_keys(&keys.ok_or(format!("Unknown key in \"{combination}\". Write it like ctrl+s, or enter."))?)?;
                    std::thread::sleep(Duration::from_millis(40));
                }
                said("Pressed.")
            }
            "scroll" => {
                let steps = args["steps"].as_i64().unwrap_or(5).clamp(-100, 100) as i32;
                if let Some(at) = self.spot(args, "x", "y") {
                    let under = unsafe { GetAncestor(WindowFromPoint(at), GA_ROOT) };
                    allowed(under)?;
                    glide(at, stop)?;
                    wheel(under.0 as isize, steps, Some(at))?;
                } else {
                    wheel(window()?, steps, None)?;
                }
                said("Scrolled.")
            }
            "open" => {
                let (name, want) = (text("name"), reflex::normal(text("name")));
                if name.starts_with("https://") || name.starts_with("http://") {
                    start(name)?;
                    return said("Opened in the browser.");
                }
                if Path::new(name).is_absolute() {
                    // a file could be a program; those are started with run, where the command is visible
                    return if Path::new(name).is_dir() { start(name).and_then(|_| said("Opened the folder.")) } else { Err("Only folders are opened by path. Start programs with run.".into()) };
                }
                let apps = host.apps();
                let app = apps.iter().find(|a| reflex::normal(&a.0) == want).or_else(|| apps.iter().find(|a| !want.is_empty() && reflex::normal(&a.0).contains(&want)));
                let (name, id) = app.ok_or(format!("No installed app is named \"{name}\"."))?;
                start(&format!("shell:AppsFolder\\{id}"))?;
                said(format!("Started {name}."))
            }
            _ => Err("Unknown tool.".into()),
        }
    }
}

// Onyx Reflex: what the matcher decided is done here

/// What is needed to take an action back.
enum Way {
    Window(isize),               // the window that was in front
    Started(String, Vec<isize>), // an app, and the windows it had before
    Volume(f32),
    Placed(isize, Box<WINDOWPLACEMENT>),
}

struct Doer {
    host: Arc<Inner>,
    ways: Vec<(Command, Way)>,
}

fn speaker() -> Result<IAudioEndpointVolume, String> {
    unsafe {
        let all: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).map_err(plain)?;
        all.GetDefaultAudioEndpoint(eRender, eMultimedia).and_then(|d| d.Activate(CLSCTX_ALL, None)).map_err(|_| "There is no speaker.".into())
    }
}

fn player() -> Result<Player, String> {
    Players::RequestAsync().and_then(|w| w.get()).and_then(|m| m.GetCurrentSession()).map_err(|_| "Nothing is playing.".into())
}

fn close_window(value: isize) -> Result<(), String> {
    allowed(hwnd(value))?;
    // like the X button: the program itself asks about unsaved work
    unsafe { PostMessageW(Some(hwnd(value)), WM_CLOSE, WPARAM(0), LPARAM(0)) }.map_err(plain)
}

impl Doer {
    fn remember(&mut self, c: &Command, way: Way) {
        self.ways.push((c.clone(), way));
        if self.ways.len() > 20 {
            self.ways.remove(0);
        }
    }

    fn act(&mut self, c: &Command) -> Result<String, String> {
        let window = target();
        if window == 0 && matches!(c, Command::Scroll { .. } | Command::Window("minimize" | "maximize" | "restore" | "left" | "right") | Command::CloseWindow | Command::Type(_)) {
            return Err("There is no window for that".into());
        }
        let keys = |keys: &[VIRTUAL_KEY], words: &str| bring_front(window).and_then(|_| send_keys(keys)).map(|_| words.to_owned());
        match c {
            Command::Open { name, nth } | Command::Switch { name, nth } => {
                let mut found = windows_of(name);
                if found.is_empty() && matches!(c, Command::Switch { .. }) {
                    let want = format!(" {} ", reflex::normal(name));
                    found = windows_list().into_iter().filter(|w| format!(" {} ", reflex::normal(&w.1)).contains(&want)).map(|w| w.0).collect();
                }
                if found.is_empty() {
                    let id = self.host.apps().iter().find(|a| a.0 == *name).map(|a| a.1.clone()).ok_or(format!("{name} is not open"))?;
                    self.remember(c, Way::Started(name.clone(), vec![]));
                    return start(&format!("shell:AppsFolder\\{id}")).map(|_| format!("Opened {name}"));
                }
                // counted in a fixed order, because the front one changes with every "no, the other one"
                let mut fixed = found.clone();
                fixed.sort();
                let first = fixed.iter().position(|w| *w == found[0]).unwrap_or(0);
                let pick = fixed[(first + nth) % fixed.len()];
                self.remember(c, Way::Window(window));
                bring_front(pick).map(|_| format!("Switched to {}", title(hwnd(pick))))
            }
            Command::Folder(name) => {
                let known = match name.as_str() { "documents" => "Personal", "pictures" => "My Pictures", "music" => "My Music", "videos" => "My Video", other => other };
                start(&format!("shell:{known}")).map(|_| format!("Opened {name}"))
            }
            Command::Browse(url) => start(url).map(|_| format!("Opened {}", url.trim_start_matches("https://"))),
            Command::Search(words) => {
                let q: String = words.bytes().map(|b| if b.is_ascii_alphanumeric() { (b as char).to_string() } else { format!("%{b:02X}") }).collect();
                start(&format!("https://www.google.com/search?q={q}")).map(|_| format!("Searched for {words}"))
            }
            Command::Scroll { down, amount: 9 } => keys(&[VK_CONTROL, if *down { VK_END } else { VK_HOME }], if *down { "Scrolled to the end" } else { "Scrolled to the top" }),
            Command::Scroll { down, amount } => wheel(window, [0, 3, 6, 14][*amount as usize % 4] * if *down { 1 } else { -1 }, None).map(|_| format!("Scrolled {}", if *down { "down" } else { "up" })),
            Command::Back => keys(&[VK_MENU, VK_LEFT], "Went back"),
            Command::Forward => keys(&[VK_MENU, VK_RIGHT], "Went forward"),
            Command::Reload => keys(&[VK_F5], "Reloaded"),
            Command::NewTab => keys(&[VK_CONTROL, VK_T], "Opened a new tab"),
            Command::NextTab => keys(&[VK_CONTROL, VK_TAB], "Next tab"),
            Command::PreviousTab => keys(&[VK_CONTROL, VK_SHIFT, VK_TAB], "Previous tab"),
            Command::CloseTab => keys(&[VK_CONTROL, VK_W], "Closed the tab"),
            Command::CloseWindow => close_window(window).map(|_| "Closed the window".into()),
            Command::Media(what) => {
                let p = player()?;
                let (done, words) = match *what {
                    "play" => (p.TryPlayAsync(), "Playing"),
                    "pause" => (p.TryPauseAsync(), "Paused"),
                    "next" => (p.TrySkipNextAsync(), "Next song"),
                    _ => (p.TrySkipPreviousAsync(), "Previous song"),
                };
                if done.and_then(|w| w.get()).unwrap_or(false) { Ok(words.into()) } else { Err("The player did not react".into()) }
            }
            Command::Volume(_) | Command::VolumeTo(_) => {
                let s = speaker()?;
                let now = unsafe { s.GetMasterVolumeLevelScalar() }.map_err(plain)?;
                self.remember(c, Way::Volume(now));
                let to = match c { Command::VolumeTo(v) => *v as f32 / 100., Command::Volume(v) => (now + *v as f32 * 0.02).clamp(0., 1.), _ => now };
                unsafe { s.SetMasterVolumeLevelScalar(to, std::ptr::null()) }.map_err(plain)?;
                Ok(format!("Volume {:.0}%", to * 100.))
            }
            Command::Mute(on) => unsafe { speaker()?.SetMute(*on, std::ptr::null()) }.map_err(plain).map(|_| if *on { "Muted" } else { "Sound on" }.into()),
            Command::Window("desktop") => send_keys(&[VK_LWIN, VK_D]).map(|_| "Showed the desktop".into()),
            Command::Window(what) => {
                let h = hwnd(window);
                allowed(h)?;
                unsafe {
                    let mut before = WINDOWPLACEMENT { length: size_of::<WINDOWPLACEMENT>() as u32, ..Default::default() };
                    let _ = GetWindowPlacement(h, &mut before);
                    self.remember(c, Way::Placed(window, Box::new(before)));
                    let _ = ShowWindow(h, match *what { "minimize" => SW_MINIMIZE, "maximize" => SW_MAXIMIZE, _ => SW_RESTORE });
                    if ["left", "right"].contains(what) {
                        let mut info = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..Default::default() };
                        let _ = GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &mut info);
                        let r = info.rcWork;
                        let half = (r.right - r.left) / 2;
                        SetWindowPos(h, None, if *what == "left" { r.left } else { r.left + half }, r.top, half, r.bottom - r.top, SWP_NOZORDER).map_err(plain)?;
                    }
                }
                Ok(match *what { "minimize" => "Minimized", "maximize" => "Maximized", "restore" => "Restored", "left" => "Moved left", _ => "Moved right" }.into())
            }
            Command::Click { name, nth } => {
                let (tx, rx) = mpsc::channel();
                let (name, nth) = (name.clone(), *nth);
                let _ = self.host.ui.send(Box::new(move |hands| {
                    if hands.window != window || hands.named(&name, nth).is_none() {
                        let _ = hands.read_window(window);
                    }
                    let place = hands.named(&name, nth).ok_or(format!("{name} is no longer there"));
                    let _ = tx.send(place.and_then(|n| hands.press(n)));
                }));
                rx.recv_timeout(Duration::from_secs(6)).map_err(|_| "The window does not react".to_owned())?
            }
            Command::Type(text) => bring_front(window).and_then(|_| type_text(text, &self.host.halt)).map(|_| "Typed it".into()),
            Command::Key(key) => keys(&[key_named(key).unwrap_or(VK_ESCAPE)], &format!("Pressed {key}")),
            Command::Zoom(way) => keys(&[VK_CONTROL, match way { 1 => VK_OEM_PLUS, -1 => VK_OEM_MINUS, _ => VK_0 }], match way { 1 => "Zoomed in", -1 => "Zoomed out", _ => "Usual size" }),
            Command::Keys(all) => {
                let codes: Option<Vec<VIRTUAL_KEY>> = all.split('+').map(|k| key_named(if k == "main" { "ctrl" } else { k })).collect();
                keys(&codes.ok_or("That key is not known")?, &match all.as_str() {
                    "main+c" => "Copied".to_owned(), "main+v" => "Pasted".into(), "main+a" => "Selected all".into(), "main+s" => "Saved".into(), "main+z" => "Undid it".into(), "main+y" => "Redid it".into(),
                    k => format!("Pressed {}", k.replace("main", "ctrl")),
                })
            }
            Command::Point { name, nth } => {
                let (tx, rx) = mpsc::channel();
                let (want, nth) = (name.clone(), *nth);
                let _ = self.host.ui.send(Box::new(move |hands| {
                    if hands.window != window || hands.named(&want, nth).is_none() {
                        let _ = hands.read_window(window);
                    }
                    let _ = tx.send(hands.named(&want, nth).and_then(|n| hands.parts.get(n)).map(|p| unsafe { p.element.CurrentBoundingRectangle() }.unwrap_or(p.area)));
                }));
                let r = rx.recv_timeout(Duration::from_secs(6)).map_err(|_| "The window does not react".to_owned())?.ok_or(format!("{name} is no longer there"))?;
                bring_front(window)?;
                let at = POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 };
                glide(at, &self.host.halt)?;
                for x in [6, -6, 6, -6, 0] {
                    send_input(&[mouse_input(POINT { x: at.x + x, y: at.y }, MOUSEEVENTF_MOVE)])?;
                    std::thread::sleep(Duration::from_millis(70));
                }
                Ok(format!("{name} is here"))
            }
            Command::Nothing => Ok(String::new()),
        }
    }

    fn undo(&mut self, c: &Command) -> Result<String, String> {
        let way = self.ways.iter().rposition(|w| w.0 == *c).map(|n| self.ways.remove(n).1);
        let reverse = match (c, way) {
            (_, Some(Way::Window(w))) if w != 0 => return bring_front(w).map(|_| "Went back to the window before".into()),
            (_, Some(Way::Started(name, before))) => {
                // it may still be starting; only a window that was not there before is closed
                for _ in 0..30 {
                    if let Some(new) = windows_of(&name).into_iter().find(|w| !before.contains(w)) {
                        return close_window(new).map(|_| format!("Closed {name} again"));
                    }
                    std::thread::sleep(Duration::from_millis(100));
                }
                return Err(format!("{name} could not be closed again"));
            }
            (_, Some(Way::Volume(v))) => return unsafe { speaker()?.SetMasterVolumeLevelScalar(v, std::ptr::null()) }.map_err(plain).map(|_| format!("Volume {:.0}%", v * 100.)),
            (_, Some(Way::Placed(w, p))) => return unsafe { SetWindowPlacement(hwnd(w), &*p) }.map_err(plain).map(|_| "Put the window back".into()),
            (Command::NewTab, _) => Command::CloseTab,
            (Command::Zoom(way @ (1 | -1)), _) => Command::Zoom(-way),
            (Command::Keys(k), _) if ["main+v", "main+y"].contains(&k.as_str()) => Command::Keys("main+z".into()),
            (Command::Scroll { down, amount }, _) if *amount != 9 => Command::Scroll { down: !down, amount: *amount },
            (Command::Mute(on), _) => Command::Mute(!on),
            (Command::Media("play"), _) => Command::Media("pause"),
            (Command::Media("pause"), _) => Command::Media("play"),
            (Command::Window("desktop"), _) => Command::Window("desktop"),
            (Command::NextTab, _) => Command::PreviousTab,
            (Command::PreviousTab, _) => Command::NextTab,
            (Command::Back, _) => Command::Forward,
            (Command::Forward, _) => Command::Back,
            _ => return Err("That cannot be taken back".into()),
        };
        self.act(&reverse).map(|_| "Took it back".into())
    }
}

fn listen(weak: Weak<Inner>, heard: mpsc::Receiver<Heard>) {
    let _ = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
    let (mut matcher, mut session, mut last_text, mut remote) = (Matcher::default(), String::new(), String::new(), false);
    let mut pause_at: Option<Instant> = None; // when silence counts as a pause
    let mut asking: Option<(String, bool, Command, Instant)> = None;
    let mut ways = vec![];
    let mut ended: Vec<String> = Vec::new(); // late words of a finished session start nothing
    loop {
        let wait = pause_at.map_or(Duration::from_secs(3600), |t| t.saturating_duration_since(Instant::now()));
        let next = match heard.recv_timeout(wait) {
            Ok(h) => Some(h),
            Err(mpsc::RecvTimeoutError::Timeout) => None,
            Err(_) => return,
        };
        let Some(host) = weak.upgrade() else { return };
        let mut doer = Doer { host: host.clone(), ways: std::mem::take(&mut ways) };
        let begun = next.as_ref().map_or_else(Instant::now, |h| h.at);
        let note = |session: &str, remote: bool, state: &str, words: String, more: Value| {
            let mut v = json!({"session": session, "state": state, "words": words, "ms": (begun.elapsed().as_secs_f64() * 10_000.).round() / 10.});
            for (k, x) in more.as_object().into_iter().flatten() {
                v[k] = x.clone();
            }
            if state != "end" {
                host.log(&format!("REFLEX {state} | {words}"));
            }
            if remote {
                v["op"] = json!("reflexDid");
                (host.send)(v);
            } else {
                v["type"] = json!("reflexDid");
                locked(&host.state).notes.push(v);
                (host.wake)();
            }
        };
        let told = |session: &str, remote: bool, r: Result<String, String>| match r {
            Ok(words) => note(session, remote, "done", words, Value::Null),
            Err(why) => note(session, remote, "failed", why, Value::Null),
        };
        // one pass that can be left early, so that `ways` is always put back
        'one: {
            let (phase, text) = match next {
                None => {
                    if pause_at.take().is_none() {
                        break 'one;
                    }
                    (Phase::Pause, last_text.clone())
                }
                Some(h) if h.kind == HeardKind::Look => {
                    if session.is_empty() {
                        break 'one;
                    }
                    (Phase::Partial, last_text.clone()) // the same words may mean more now
                }
                Some(h) if h.kind == HeardKind::Stop => {
                    if !session.is_empty() {
                        note(&session, remote, "stopped", h.text, Value::Null);
                        ended.push(std::mem::take(&mut session));
                    }
                    (matcher, asking, pause_at) = (Matcher::default(), None, None);
                    break 'one;
                }
                Some(Heard { kind: HeardKind::Confirm(ok), session: s, .. }) => {
                    if let Some((id, remote, c, since)) = asking.take() && s == id && since.elapsed() < Duration::from_secs(60) {
                        told(&id, remote, if ok { doer.act(&c) } else { Ok("Left it".into()) });
                    }
                    break 'one;
                }
                Some(h) => {
                    if ended.contains(&h.session) || (!h.last && h.session == session && h.text == last_text) {
                        break 'one;
                    }
                    if h.session != session {
                        matcher.fresh();
                        asking = None;
                        (session, remote) = (h.session, h.remote);
                        locked(&host.state).reflex = Some(session.clone());
                        host.halt.store(false, SeqCst);
                        host.look();
                        host.show_sign();
                    }
                    last_text.clone_from(&h.text);
                    pause_at = (!h.last).then(|| Instant::now() + Duration::from_millis(500));
                    (if h.last { Phase::Final } else { Phase::Partial }, h.text)
                }
            };
            let begun = Instant::now();
            while phase == Phase::Final && locked(&host.scene).apps.is_empty() && begun.elapsed() < Duration::from_secs(3) {
                std::thread::sleep(Duration::from_millis(20)); // only right after the app was started
            }
            let scene = locked(&host.scene).clone();
            let events = matcher.feed(&text, phase, &scene);
            let acted = !events.is_empty();
            for event in events {
                if locked(&host.state).reflex.is_none() {
                    break; // stopped meanwhile
                }
                match event {
                    Event::Do(c) => told(&session, remote, doer.act(&c)),
                    Event::Undo(c) => told(&session, remote, doer.undo(&c)),
                    Event::Change { undo, with } => {
                        let _ = doer.undo(&undo);
                        told(&session, remote, doer.act(&with));
                    }
                    Event::Confirm(c) => {
                        let words = match &c { Command::Click { name, .. } => format!("Click \"{name}\"?"), Command::Key(k) => format!("Press {k}?"), Command::Keys(k) => format!("Press {}?", k.replace("main", "ctrl")), _ => "Do it?".into() };
                        asking = Some((session.clone(), remote, c, Instant::now()));
                        note(&session, remote, "ask", words, Value::Null);
                    }
                    Event::Model { text, did, careful } => note(&session, remote, "model", text, json!({"careful": careful, "did": did.iter().map(|c| c.words()).collect::<Vec<_>>()})),
                    Event::Stop => {
                        host.stop_calls();
                        note(&session, remote, "stopped", "Stopped that".into(), Value::Null);
                    }
                }
            }
            if phase == Phase::Final {
                note(&session, remote, "end", String::new(), Value::Null);
                ended.push(std::mem::take(&mut session));
                locked(&host.state).reflex = None;
            } else if acted {
                // the screen looks different now
                let later = host.clone();
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(350));
                    later.look();
                });
            }
            if ended.len() > 50 {
                ended.remove(0);
            }
        }
        ways = doer.ways;
    }
}

// The sign: always in front, with a Stop button. It has its own thread, because the hooks below need one.

struct Sign {
    host: Weak<Inner>,
    escape: Option<Instant>,
    since: Instant,
    moved: i32,
    mouse: Option<POINT>,
}

static SIGN: Mutex<Option<Sign>> = Mutex::new(None);

fn sign_host() -> Option<Arc<Inner>> {
    locked(&SIGN).as_ref().and_then(|s| s.host.upgrade())
}

fn stop_from_sign() {
    if let Some(h) = sign_host() {
        std::thread::spawn(move || h.stop_everything()); // a hook has to return quickly
    }
}

/// Esc twice within a second. Keys pressed by programs do not count.
unsafe extern "system" fn on_key(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
    if code >= 0 && w.0 as u32 == WM_KEYDOWN {
        let info = unsafe { &*(l.0 as *const KBDLLHOOKSTRUCT) };
        if !info.flags.contains(LLKHF_INJECTED) && info.vkCode == VK_ESCAPE.0 as u32 {
            let before = locked(&SIGN).as_mut().and_then(|s| s.escape.replace(Instant::now()));
            if before.is_some_and(|t| t.elapsed() < Duration::from_secs(1)) {
                stop_from_sign();
            }
        }
    }
    unsafe { CallNextHookEx(None, code, w, l) }
}

/// A hand on the mouse ends Reflex. Movements made by programs do not count.
unsafe extern "system" fn on_mouse(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
    let info = unsafe { &*(l.0 as *const MSLLHOOKSTRUCT) };
    if code >= 0 && info.flags & LLMHF_INJECTED == 0 {
        let mut far = false;
        if let Some(s) = locked(&SIGN).as_mut() {
            let old = s.mouse.replace(info.pt).unwrap_or(info.pt);
            if s.since.elapsed() > Duration::from_millis(900) { // the hand has just left the microphone button
                s.moved += (info.pt.x - old.x).abs() + (info.pt.y - old.y).abs();
                far = s.moved > 40;
            }
        }
        if far && let Some(h) = sign_host() {
            h.stop_reflex("Stopped because you moved the mouse");
        }
    }
    unsafe { CallNextHookEx(None, code, w, l) }
}

fn sign_words(host: &Inner) -> (String, bool, bool) {
    let s = locked(&host.state);
    let (busy, listening) = (s.busy(), s.reflex.is_some());
    let used = busy.is_some();
    let words = busy.map(|d| format!("Onyx is using this PC:  {}", d.chars().take(80).map(|c| if c.is_control() { ' ' } else { c }).collect::<String>()));
    (words.unwrap_or_else(|| "Onyx Reflex is listening".into()), used, listening)
}

unsafe extern "system" fn sign_proc(h: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    unsafe {
        match msg {
            WM_PAINT => {
                let words = sign_host().map(|h| sign_words(&h).0).unwrap_or_default();
                let (mut p, mut r) = (PAINTSTRUCT::default(), RECT::default());
                let dc = BeginPaint(h, &mut p);
                let _ = GetClientRect(h, &mut r);
                let button = RECT { left: r.right - r.bottom * 2, ..r };
                for (area, color) in [(r, 0x1E1C1C), (button, 0x4D5CFF)] {
                    let brush = CreateSolidBrush(COLORREF(color));
                    FillRect(dc, &area, brush);
                    let _ = DeleteObject(brush.into());
                }
                let font = CreateFontW(-(r.bottom * 2 / 5), 0, 0, 0, 600, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, 0, w!("Segoe UI"));
                let old = SelectObject(dc, font.into());
                SetBkMode(dc, TRANSPARENT);
                let text_area = RECT { left: r.bottom / 2, right: button.left - r.bottom / 3, ..r };
                for (words, mut area, color, how) in [(words.as_str(), text_area, 0xECECEC, DT_END_ELLIPSIS), ("Stop", button, 0, DT_CENTER)] {
                    SetTextColor(dc, COLORREF(color));
                    DrawTextW(dc, &mut words.encode_utf16().collect::<Vec<u16>>(), &mut area, how | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
                }
                SelectObject(dc, old);
                let _ = DeleteObject(font.into());
                let _ = EndPaint(h, &p);
                LRESULT(0)
            }
            WM_LBUTTONUP => {
                let mut r = RECT::default();
                let _ = GetClientRect(h, &mut r);
                if (l.0 & 0xFFFF) as i32 >= r.right - r.bottom * 2 {
                    stop_from_sign();
                }
                LRESULT(0)
            }
            _ => DefWindowProcW(h, msg, w, l),
        }
    }
}

/// A thin colored frame around the main screen while the AI is at work. Clicks go through it.
unsafe fn frame(me: HINSTANCE, zoom: f32) -> windows::core::Result<HWND> {
    unsafe {
        unsafe extern "system" fn plain_proc(h: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
            unsafe { DefWindowProcW(h, msg, w, l) }
        }
        let class = w!("OnyxLinkFrame");
        // registered once; the brush lives as long as the class
        static BRUSH: OnceLock<()> = OnceLock::new();
        BRUSH.get_or_init(|| {
            RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(plain_proc), hInstance: me, lpszClassName: class, hbrBackground: CreateSolidBrush(COLORREF(0x4D5CFF)), ..Default::default() });
        });
        let (w, h, thick) = (GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), (4. * zoom) as i32);
        let style = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT;
        let f = CreateWindowExW(style, class, w!("Onyx is using this PC"), WS_POPUP, 0, 0, w, h, None, None, Some(me), None)?;
        let (whole, hole) = (CreateRectRgn(0, 0, w, h), CreateRectRgn(thick, thick, w - thick, h - thick));
        CombineRgn(Some(whole), Some(whole), Some(hole), RGN_DIFF);
        let _ = DeleteObject(hole.into());
        SetWindowRgn(f, Some(whole), false); // Windows owns the region from here
        SetLayeredWindowAttributes(f, COLORREF(0), 215, LWA_ALPHA)?;
        Ok(f)
    }
}

fn sign(host: &Arc<Inner>) -> windows::core::Result<()> {
    unsafe {
        let me = GetModuleHandleW(None)?;
        let class = w!("OnyxLinkSign");
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(sign_proc), hInstance: me.into(), lpszClassName: class, hCursor: LoadCursorW(None, IDC_HAND)?, ..Default::default() });
        let dc = GetDC(None);
        let zoom = GetDeviceCaps(Some(dc), LOGPIXELSX).max(96) as f32 / 96.;
        ReleaseDC(None, dc);
        let (width, height) = ((480. * zoom) as i32, (36. * zoom) as i32);
        *locked(&SIGN) = Some(Sign { host: Arc::downgrade(host), escape: None, since: Instant::now(), moved: 0, mouse: None });
        let h = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, class, w!("Onyx is using this PC"), WS_POPUP, (GetSystemMetrics(SM_CXSCREEN) - width) / 2, (10. * zoom) as i32, width, height, None, None, Some(me.into()), None)?;
        let round = 2u32;
        let _ = DwmSetWindowAttribute(h, DWMWA_WINDOW_CORNER_PREFERENCE, &round as *const u32 as *const _, 4);
        let _ = ShowWindow(h, SW_SHOWNOACTIVATE);
        let (edge, mut edged) = (frame(me.into(), zoom).ok(), false);
        let keys = SetWindowsHookExW(WH_KEYBOARD_LL, Some(on_key), Some(me.into()), 0);
        let mut mouse: Option<HHOOK> = None;
        let (mut before, mut idle, mut msg) = (String::new(), Instant::now(), MSG::default());
        loop {
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                DispatchMessageW(&msg);
            }
            let (words, used, listening) = sign_words(host);
            if listening && mouse.is_none() {
                if let Some(s) = locked(&SIGN).as_mut() {
                    (s.since, s.moved, s.mouse) = (Instant::now(), 0, None);
                }
                mouse = SetWindowsHookExW(WH_MOUSE_LL, Some(on_mouse), Some(me.into()), 0).ok();
            } else if !listening && let Some(hook) = mouse.take() {
                let _ = UnhookWindowsHookEx(hook);
            }
            if let Some(edge) = edge.filter(|_| used != edged) {
                let _ = ShowWindow(edge, if used { SW_SHOWNOACTIVATE } else { SW_HIDE });
                edged = used;
            }
            if words != before {
                let _ = InvalidateRect(Some(h), None, false);
                before = words;
            }
            if used || listening {
                idle = Instant::now();
            } else if idle.elapsed() > Duration::from_millis(400) {
                break;
            }
            // wakes at once for input, otherwise ten times a second
            MsgWaitForMultipleObjects(None, false, 100, QS_ALLINPUT);
        }
        for hook in keys.into_iter().chain(mouse) {
            let _ = UnhookWindowsHookEx(hook);
        }
        for window in edge.into_iter().chain([h]) {
            let _ = DestroyWindow(window);
        }
        *locked(&SIGN) = None;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unclear_windows_are_left_alone() {
        assert!(allowed(HWND::default()).is_err());
        // Store apps that are open now: never mistaken for the frame around them
        let mut frame = HWND::default();
        while let Ok(next) = unsafe { FindWindowExW(None, Some(frame), w!("ApplicationFrameWindow"), PCWSTR::null()) } {
            println!("store app: {:?} belongs to {:?}, allowed {:?}", title(next), owner(next), allowed(next));
            assert_ne!(owner(next), "applicationframehost.exe");
            frame = next;
        }
    }

    #[test]
    fn a_program_opened_by_a_command_stays() {
        let args = json!({"command": "(Start-Process ping -ArgumentList '-n 5 127.0.0.1' -WindowStyle Hidden -PassThru).Id"});
        let text = run(&args, &AtomicBool::new(false), |_| {}).unwrap()[0]["text"].as_str().unwrap().to_owned();
        let id = text.lines().next().unwrap().trim().to_owned();
        std::thread::sleep(Duration::from_millis(300));
        let list = std::process::Command::new("tasklist").args(["/FI", &format!("PID eq {id}")]).output().unwrap();
        assert!(String::from_utf8_lossy(&list.stdout).contains(&id), "{text}");
    }
}