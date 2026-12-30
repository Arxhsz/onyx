//! Windows alerts with Onyx's own sounds.
use crate::{app::Local, model, win};
use eframe::egui;
use std::{
    collections::HashMap,
    io::Write,
    sync::{OnceLock, mpsc::Sender},
    time::{Duration, Instant},
};
use windows::{
    Data::Xml::Dom::XmlDocument,
    Foundation::TypedEventHandler,
    UI::Notifications::{ToastActivatedEventArgs, ToastNotification, ToastNotificationManager, ToastNotificationMode},
    core::{HSTRING, IInspectable, Interface},
};

/// From the most to the least important.
#[derive(Clone, Copy, PartialEq, PartialOrd)]
pub enum Sound {
    Approval,
    Question,
    Error,
    Complete,
    // not alerts: the microphone opens and closes
    Listen,
    Heard,
}

pub const SOUNDS: [(Sound, &str); 4] = [(Sound::Approval, "Approval needed"), (Sound::Question, "Question"), (Sound::Complete, "Finished"), (Sound::Error, "Error")];

static FILES: [(&str, &[u8]); 6] = [
    ("onyx-approval.wav", include_bytes!("../../../server/sounds/onyx-approval.wav")),
    ("onyx-question.wav", include_bytes!("../../../server/sounds/onyx-question.wav")),
    ("onyx-error.wav", include_bytes!("../../../server/sounds/onyx-error.wav")),
    ("onyx-complete.wav", include_bytes!("../../../server/sounds/onyx-complete.wav")),
    ("onyx-listen.wav", include_bytes!("../../../server/sounds/onyx-listen.wav")),
    ("onyx-heard.wav", include_bytes!("../../../server/sounds/onyx-heard.wav")),
];

/// Test copies write down what they did.
fn note(words: &str) {
    if std::env::var_os("ONYX_DATA").is_some()
        && let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(win::data_dir().join("alerts.log"))
    {
        let _ = writeln!(f, "{words}");
    }
}

pub fn play(sound: Sound, quiet: bool) {
    use windows_sys::Win32::Media::Audio::{PlaySoundW, SND_ASYNC, SND_MEMORY, SND_NODEFAULT};
    static SOFT: OnceLock<Vec<Vec<u8>>> = OnceLock::new();
    let (name, loud) = FILES[sound as usize];
    let data: &'static [u8] = if quiet {
        &SOFT.get_or_init(|| {
            let soften = |wav: &[u8]| {
                let mut out = wav[..44].to_vec();
                out.extend(wav[44..].chunks_exact(2).flat_map(|s| (i16::from_le_bytes([s[0], s[1]]) / 4).to_le_bytes()));
                out
            };
            FILES.iter().map(|f| soften(f.1)).collect()
        })[sound as usize]
    } else {
        loud
    };
    // the bytes live as long as the program, which playing in the background needs
    let ok = unsafe { PlaySoundW(data.as_ptr().cast(), std::ptr::null_mut(), SND_MEMORY | SND_ASYNC | SND_NODEFAULT) };
    note(&format!("sound {name} quiet={quiet} ok={}", ok != 0));
}

/// Windows' Do not disturb is off.
fn may_ring() -> bool {
    ToastNotificationManager::GetDefault().and_then(|m| m.NotificationMode()).is_ok_and(|m| m == ToastNotificationMode::Unrestricted)
}

pub struct Alert<'a> {
    pub id: String,
    pub headline: &'a str,
    pub words: &'a str,
    pub chat: &'a str,          // the chat's name
    pub target: &'a str,        // what a click opens
    pub answer: Option<String>, // the approval that its buttons answer
}

#[derive(Default)]
pub struct Alerts {
    shown: HashMap<String, ToastNotification>,
    waiting: Option<(Instant, Sound, bool)>,
    rang: Option<(Instant, Sound)>,
}

impl Alerts {
    pub fn new() -> Self {
        Self::clear(); // from the last run: nothing would answer a click on them
        Self::default()
    }

    fn clear() {
        // a test copy shares the name with the real one, so it leaves the list alone
        if std::env::var_os("ONYX_DATA").is_none() {
            let _ = ToastNotificationManager::History().and_then(|h| h.ClearWithId(&HSTRING::from(win::APP_ID)));
        }
    }

    /// Several events close together make one sound, the most important one.
    pub fn ring(&mut self, sound: Sound, quiet: bool, ctx: &egui::Context) {
        if self.rang.is_some_and(|(at, s)| at.elapsed() < Duration::from_secs(2) && s <= sound) {
            return;
        }
        match &mut self.waiting {
            Some(w) if sound < w.1 => (w.1, w.2) = (sound, quiet),
            Some(_) => {}
            None => self.waiting = Some((Instant::now(), sound, quiet)),
        }
        ctx.request_repaint_after(Duration::from_millis(260));
    }

    pub fn tick(&mut self, ctx: &egui::Context) {
        let Some((at, sound, quiet)) = self.waiting else { return };
        if at.elapsed() < Duration::from_millis(250) {
            ctx.request_repaint_after(Duration::from_millis(60));
            return;
        }
        self.waiting = None;
        self.rang = Some((Instant::now(), sound));
        if may_ring() { play(sound, quiet) } else { note("sound held back by Do not disturb") }
    }

    pub fn remove(&mut self, id: &str) {
        if self.shown.remove(id).is_some() {
            let gone = ToastNotificationManager::History().and_then(|h| h.RemoveGroupedTagWithId(&tag(id), &HSTRING::from("onyx"), &HSTRING::from(win::APP_ID)));
            note(&format!("removed {id} ok={}", gone.is_ok()));
        }
    }

    pub fn show(&mut self, a: Alert, hwnd: isize, tell: Sender<Local>, ctx: egui::Context) {
        let (id, headline) = (a.id.clone(), a.headline.to_owned());
        let done = self.try_show(a, hwnd, tell, ctx);
        note(&format!("alert {id} \"{headline}\" {}", done.map_or_else(|e| format!("failed: {e}"), |()| "ok".into())));
    }

    fn try_show(&mut self, a: Alert, hwnd: isize, tell: Sender<Local>, ctx: egui::Context) -> windows::core::Result<()> {
        // approving needs the whole request in view, so a shortened one has to be opened
        let whole = !a.words.is_empty() && a.words.chars().count() <= 220;
        let buttons = if a.answer.is_some() && whole {
            r#"<actions><action content="Approve once" arguments="yes"/><action content="Deny" arguments="no"/></actions>"#
        } else {
            ""
        };
        let chat = if a.chat.is_empty() { String::new() } else { format!(r#"<text placement="attribution">{}</text>"#, plain(a.chat)) };
        let words = if a.words.is_empty() { String::new() } else { format!("<text>{}</text>", plain(&model::clip(a.words, 220))) };
        let xml = format!(
            r#"<toast launch="open"><visual><binding template="ToastGeneric"><text>{}</text>{words}{chat}</binding></visual><audio silent="true"/>{buttons}</toast>"#,
            plain(a.headline)
        );
        let doc = XmlDocument::new()?;
        doc.LoadXml(&HSTRING::from(xml))?;
        let toast = ToastNotification::CreateToastNotification(&doc)?;
        toast.SetTag(&tag(&a.id))?;
        toast.SetGroup(&HSTRING::from("onyx"))?;
        let (target, key) = (a.target.to_owned(), a.answer);
        toast.Activated(&TypedEventHandler::<ToastNotification, IInspectable>::new(move |_, args| {
            let action = args.as_ref().and_then(|a| a.cast::<ToastActivatedEventArgs>().ok()).and_then(|a| a.Arguments().ok()).map(|a| a.to_string()).unwrap_or_default();
            note(&format!("clicked \"{action}\" for {target}"));
            let _ = match (action.as_str(), &key) {
                ("yes", Some(k)) => tell.send(Local::Answer(k.clone(), true)),
                ("no", Some(k)) => tell.send(Local::Answer(k.clone(), false)),
                _ => {
                    win::bring_front(hwnd);
                    tell.send(Local::Show(target.clone()))
                }
            };
            ctx.request_repaint();
            Ok(())
        }))?;
        ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(win::APP_ID))?.Show(&toast)?;
        if self.shown.len() > 40 {
            self.shown.clear(); // old ones only lose their removal
        }
        self.shown.insert(a.id, toast);
        Ok(())
    }
}

impl Drop for Alerts {
    fn drop(&mut self) {
        Self::clear();
    }
}

/// Windows allows 64 characters.
fn tag(id: &str) -> HSTRING {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut h = DefaultHasher::new();
    id.hash(&mut h);
    HSTRING::from(format!("{:x}", h.finish()))
}

fn plain(words: &str) -> String {
    let words: String = words.chars().filter(|c| !c.is_control() || *c == '\n').collect();
    words.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}
