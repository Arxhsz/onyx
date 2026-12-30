//! The Windows-only parts: window frame colors, saved sign-in, alerts, microphone, single window.
use std::{path::PathBuf, ptr};
use windows_sys::Win32::{
    Foundation::{CloseHandle, ERROR_ALREADY_EXISTS, GetLastError, HWND, LocalFree},
    Graphics::Dwm::DwmSetWindowAttribute,
    Security::Cryptography::{CRYPT_INTEGER_BLOB, CryptProtectData, CryptUnprotectData},
    System::{
        Registry::{HKEY_CURRENT_USER, REG_SZ, RegSetKeyValueW},
        Threading::{CreateMutexW, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION, QueryFullProcessImageNameW},
    },
    UI::{
        Shell::SetCurrentProcessExplicitAppUserModelID,
        WindowsAndMessaging::{FindWindowW, GetForegroundWindow, GetWindowThreadProcessId, IsIconic, PostMessageW, SW_RESTORE, SetForegroundWindow, ShowWindow, WM_CLOSE},
    },
};

pub const APP_ID: &str = "Onyx.App";

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

pub fn data_dir() -> PathBuf {
    let base = std::env::var_os("ONYX_DATA").map(PathBuf::from);
    let dir = base.unwrap_or_else(|| PathBuf::from(std::env::var_os("APPDATA").unwrap_or_default()).join("Onyx"));
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// Windows' own small rounding, shadow and a quiet border; frame.rs draws the title bar.
pub fn style_window(hwnd: isize) {
    let set = |what: u32, value: u32| unsafe {
        DwmSetWindowAttribute(hwnd as HWND, what, &value as *const u32 as *const _, 4);
    };
    set(20, 1); // dark mode
    set(33, 2); // rounded corners
    set(34, 0x002A2A2A); // border
}

pub fn is_front(hwnd: isize) -> bool {
    unsafe { GetForegroundWindow() as isize == hwnd && IsIconic(hwnd as HWND) == 0 }
}

pub fn minimized(hwnd: isize) -> bool {
    unsafe { IsIconic(hwnd as HWND) != 0 }
}

pub fn bring_front(hwnd: isize) {
    unsafe {
        if IsIconic(hwnd as HWND) != 0 {
            ShowWindow(hwnd as HWND, SW_RESTORE);
        }
        SetForegroundWindow(hwnd as HWND);
    }
}

/// Notices when the program file was replaced by a newer one while it runs.
pub struct Update {
    file: PathBuf,
    made: Option<std::time::SystemTime>,
    next: std::time::Instant,
    pub ready: bool,
}

impl Update {
    pub fn new() -> Self {
        let file = std::env::current_exe().unwrap_or_default();
        Update { made: Self::age(&file), file, next: std::time::Instant::now(), ready: false }
    }

    fn age(file: &std::path::Path) -> Option<std::time::SystemTime> {
        std::fs::metadata(file).and_then(|m| m.modified()).ok()
    }

    pub fn look(&mut self, ctx: &eframe::egui::Context) {
        const EVERY: std::time::Duration = std::time::Duration::from_secs(15);
        if self.next <= std::time::Instant::now() {
            self.next = std::time::Instant::now() + EVERY;
            let now = Self::age(&self.file);
            self.ready = now.is_some() && now != self.made;
            ctx.request_repaint_after(EVERY);
        }
    }

    /// The new one closes this one; see first_instance.
    pub fn start(&self) {
        let _ = std::process::Command::new(&self.file).spawn();
    }
}

/// Whether the window belongs to a program file that is not the one now in its place.
fn outdated(window: HWND) -> bool {
    let (mut id, mut name, mut n) = (0, [0u16; 1024], 1024);
    unsafe {
        GetWindowThreadProcessId(window, &mut id);
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, id);
        if process.is_null() {
            return false;
        }
        // the file of a running program is renamed when it is replaced, and Windows then tells the new name
        let known = QueryFullProcessImageNameW(process, 0, name.as_mut_ptr(), &mut n) != 0;
        CloseHandle(process);
        let theirs = PathBuf::from(String::from_utf16_lossy(&name[..n as usize]));
        known && std::env::current_exe().is_ok_and(|mine| theirs != mine && theirs.parent() == mine.parent())
    }
}

/// False when Onyx already runs; that window comes forward instead. An older version is closed, and this one takes its place.
pub fn first_instance() -> bool {
    if std::env::var_os("ONYX_DATA").is_some() {
        return true; // a separate test copy
    }
    unsafe {
        let name = wide("Local\\Onyx.App");
        let mine = CreateMutexW(ptr::null(), 0, name.as_ptr());
        if GetLastError() != ERROR_ALREADY_EXISTS {
            return true;
        }
        CloseHandle(mine);
        let other = FindWindowW(ptr::null(), wide("Onyx").as_ptr());
        if !other.is_null() && outdated(other) {
            PostMessageW(other, WM_CLOSE, 0, 0);
            for _ in 0..100 {
                std::thread::sleep(std::time::Duration::from_millis(100));
                let mine = CreateMutexW(ptr::null(), 0, name.as_ptr());
                if GetLastError() != ERROR_ALREADY_EXISTS {
                    return true;
                }
                CloseHandle(mine);
            }
        }
        if !other.is_null() {
            bring_front(other as isize);
        }
        false
    }
}

/// Windows shows alerts only from apps it knows by name.
pub fn register_app() {
    unsafe { SetCurrentProcessExplicitAppUserModelID(wide(APP_ID).as_ptr()) };
    let key = wide(&format!("Software\\Classes\\AppUserModelId\\{APP_ID}"));
    let icon = data_dir().join("onyx.png");
    let _ = std::fs::write(&icon, include_bytes!("../onyx.png"));
    for (name, value) in [("DisplayName", "Onyx".to_string()), ("IconUri", icon.to_string_lossy().into_owned())] {
        let value = wide(&value);
        unsafe {
            RegSetKeyValueW(HKEY_CURRENT_USER, key.as_ptr(), wide(name).as_ptr(), REG_SZ, value.as_ptr() as *const _, (value.len() * 2) as u32);
        }
    }
}

/// Encrypts or decrypts for this Windows user only.
fn dpapi(data: &[u8], lock: bool) -> Option<Vec<u8>> {
    let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
    let mut out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: ptr::null_mut() };
    unsafe {
        let ok = if lock {
            CryptProtectData(&input, ptr::null(), ptr::null(), ptr::null(), ptr::null(), 1, &mut out)
        } else {
            CryptUnprotectData(&input, ptr::null_mut(), ptr::null(), ptr::null(), ptr::null(), 1, &mut out)
        };
        if ok == 0 {
            return None;
        }
        let result = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(out.pbData as *mut _);
        Some(result)
    }
}

pub fn load_token() -> Option<String> {
    let data = std::fs::read(data_dir().join("session")).ok()?;
    String::from_utf8(dpapi(&data, false)?).ok()
}

pub fn save_token(token: Option<&str>) {
    let file = data_dir().join("session");
    match token.and_then(|t| dpapi(t.as_bytes(), true)) {
        Some(data) => drop(std::fs::write(file, data)),
        None => drop(std::fs::remove_file(file)),
    }
}

/// Seconds to add to UTC for the local time.
pub fn utc_offset() -> i64 {
    use windows_sys::Win32::System::Time::{GetTimeZoneInformation, TIME_ZONE_INFORMATION};
    let mut zone: TIME_ZONE_INFORMATION = unsafe { std::mem::zeroed() };
    let season = unsafe { GetTimeZoneInformation(&mut zone) };
    let extra = if season == 2 { zone.DaylightBias } else { zone.StandardBias };
    -60 * (zone.Bias + extra) as i64
}

/// Whether everything should stand still. It is a switch in Onyx's settings: the one of Windows is often off only to make Windows faster.
static CALM: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

pub fn calm() -> bool {
    CALM.load(std::sync::atomic::Ordering::Relaxed)
}

pub fn set_calm(on: bool) {
    CALM.store(on, std::sync::atomic::Ordering::Relaxed);
}

/// Two letters, such as "en": naming the language makes speech to text twice as fast as guessing it.
pub fn language() -> String {
    let mut name = [0u16; 85];
    let n = unsafe { windows_sys::Win32::Globalization::GetUserDefaultLocaleName(name.as_mut_ptr(), 85) };
    let name = String::from_utf16_lossy(&name[..(n.max(1) - 1) as usize]);
    name.split('-').next().filter(|l| l.len() == 2).unwrap_or("en").to_owned()
}
