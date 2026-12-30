//! The installer: a window in front of install.ps1. That script does the work and writes down how far it is;
//! this only shows it, so closing the window stops nothing, and opening it again shows the same installation.
use crate::{icons, look::*, mark::spinner, net};
use eframe::egui::{self, vec2, Align, Align2, Color32, Layout, Rect, RichText, Sense, Stroke, Ui, UiBuilder};
use std::{os::windows::process::CommandExt, path::PathBuf, process::Command, time::{Duration, Instant}};

const PARTS: [(&str, &str, &str); 7] = [
    ("python", "Python 3.11", "Runs the server of Onyx"),
    ("node", "Node.js", "Runs Codex and the browser"),
    ("files", "Onyx", "The app and its server"),
    ("packages", "Helper programs", "Speech, pictures and documents"),
    ("codex", "Codex", "Lets the AI work with files and programs"),
    ("browser", "Browser helper", "Lets the AI use web pages"),
    ("models", "Models and passcode", "You choose them next, in your browser"),
];
const QUIET: u32 = 0x0800_0000;

/// The folder with install.ps1, when this program was unpacked together with it.
pub fn beside() -> Option<PathBuf> {
    let folder = std::env::current_exe().ok()?.parent()?.to_path_buf();
    (folder.join("install.ps1").is_file() && folder.join("server").is_dir()).then_some(folder)
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum How {
    Open,
    Now,
    Done,
    Here,
}

/// What the script has written down so far.
#[derive(PartialEq, Debug)]
pub struct Report {
    pub parts: [How; PARTS.len()],
    pub problem: Option<String>,
    pub busy: bool,
    pub end: bool,
}

pub fn read(text: &str) -> Report {
    let mut report = Report { parts: [How::Open; PARTS.len()], problem: None, busy: false, end: false };
    // the last line may still be on its way
    for line in text[..text.rfind('\n').map_or(0, |i| i + 1)].lines() {
        let (what, words) = line.trim_start_matches('\u{feff}').split_once('|').unwrap_or((line, ""));
        let part = PARTS.iter().position(|p| p.0 == words).map(|i| &mut report.parts[i]);
        match (what, part) {
            ("now", Some(p)) => *p = How::Now,
            ("done", Some(p)) => *p = How::Done,
            ("skip", Some(p)) => *p = How::Here,
            ("busy", _) => report.busy = true,
            ("end", _) => report.end = true,
            ("fail", _) => report.problem = Some(words.trim().to_owned()),
            _ => {}
        }
    }
    report
}

#[derive(PartialEq)]
enum Page {
    Looking,
    Welcome,
    Working,
    Ready,
}

struct Installer {
    folder: PathBuf,
    page: Page,
    report: Report,
    looked: Instant,
    script: Option<std::process::Child>,
    update: bool, // started by the app: it asked already, and opens again at the end
}

fn notes(name: &str) -> PathBuf {
    std::env::temp_dir().join(name)
}

const LOOK: &str = "onyx-installed.txt";
const WORK: &str = "onyx-install.txt";

impl Installer {
    /// Runs install.ps1 without a window of its own. It goes on when this program ends.
    fn script(&mut self, file: &str, more: &[&str]) {
        let _ = std::fs::write(notes(file), "");
        let ran = Command::new("powershell.exe").args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-File"]).arg(self.folder.join("install.ps1")).args(more).arg("-Progress").arg(notes(file))
            .current_dir(&self.folder).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).creation_flags(QUIET).spawn();
        match ran {
            Ok(child) => self.script = Some(child),
            Err(e) => self.report.problem = Some(format!("PowerShell did not start: {e}")),
        }
        self.looked = Instant::now();
    }

    fn install(&mut self) {
        self.page = Page::Working;
        self.report = read("");
        self.script(WORK, if self.update { &["-Yes", "-Wait"] } else { &["-Yes"] });
    }

    fn follow(&mut self) {
        if self.looked.elapsed() < Duration::from_millis(250) || self.report.problem.is_some() || !matches!(self.page, Page::Looking | Page::Working) {
            return;
        }
        self.looked = Instant::now();
        let ended = self.script.as_mut().is_some_and(|c| !matches!(c.try_wait(), Ok(None))); // first this, then its last words
        let looking = self.page == Page::Looking;
        self.report = read(&std::fs::read_to_string(notes(if looking { LOOK } else { WORK })).unwrap_or_default());
        if looking && self.report.busy {
            self.page = Page::Working; // it is at work already, started by a window that was closed
            self.script = None;
            self.report = read("");
        } else if self.report.end {
            self.page = if looking { Page::Welcome } else { Page::Ready };
            if self.update && looking {
                self.install();
            }
        } else if ended && self.report.problem.is_none() {
            self.report.problem = Some("The installation ended too early. Try again: what is finished stays.".into());
        }
    }

    fn parts(&self, ui: &mut Ui) {
        for (i, (_, name, about)) in PARTS.iter().enumerate() {
            let how = self.report.parts[i];
            let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 46.), Sense::hover());
            let dot = egui::pos2(rect.left() + 13., rect.center().y);
            match how {
                How::Now => spinner(ui, dot, 8., TEXT),
                How::Done | How::Here => {
                    ui.painter().circle_filled(dot, 10., TEXT);
                    ui.painter().text(dot, Align2::CENTER_CENTER, icons::CHECK, icon_font(10.), Color32::BLACK);
                }
                How::Open => {
                    ui.painter().circle_stroke(dot, 9.5, Stroke::new(1.5, LINE));
                }
            }
            let left = rect.left() + 38.;
            ui.painter().text(egui::pos2(left, rect.center().y - 9.), Align2::LEFT_CENTER, name, bold(14.5), TEXT);
            let quiet = match (how, i == PARTS.len() - 1) {
                (How::Here, true) => "Chosen already",
                (How::Here, _) => "Already here",
                (How::Now, _) => "Working on it…",
                _ => about,
            };
            ui.painter().text(egui::pos2(left, rect.center().y + 9.), Align2::LEFT_CENTER, quiet, font(12.5), DIM);
            ui.interact(rect, ui.scope_id().with(i), Sense::hover()).widget_info(|| egui::WidgetInfo::labeled(egui::Role::Label, true, format!("{name}: {quiet}")));
        }
    }

    pub fn show(&mut self, ui: &mut Ui) {
        self.follow();
        if self.update && self.page == Page::Ready {
            net::open_app();
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
            self.update = false;
        }
        let all = ui.max_rect().shrink2(vec2(32., 24.));
        let foot = Rect::from_min_max(egui::pos2(all.left(), all.bottom() - 36.), all.max);
        let mut top = ui.new_child(UiBuilder::new().max_rect(Rect::from_min_max(all.min, egui::pos2(all.right(), foot.top() - 12.))).layout(Layout::top_down(Align::Min)));
        let ready = self.report.parts[PARTS.len() - 1] == How::Here;
        let (title, words) = match (&self.report.problem, &self.page) {
            (Some(_), _) => ("That did not work", ""),
            (_, Page::Looking) => ("Onyx", "Looking at what is here already…"),
            (_, Page::Welcome) => ("Install Onyx", "What is missing gets installed, under the terms of its makers. That is up to 500 MB. Models come later."),
            (_, Page::Working) if self.update => ("Updating Onyx", "It waits until your open chats are done. The app opens again by itself."),
            (_, Page::Working) => ("Installing Onyx", "This takes a few minutes. You can close this window: it goes on, and opening it again brings you back."),
            (_, Page::Ready) if ready => ("Onyx is installed", "It is starting now. Your models and settings are as they were."),
            (_, Page::Ready) => ("Onyx is installed", "Your browser shows the rest: models, passcode and your other devices."),
        };
        top.label(RichText::new(title).font(bold(28.)));
        top.add_space(2.);
        if let Some(problem) = &self.report.problem {
            top.label(RichText::new(problem).size(14.).color(WARN));
        } else {
            top.label(RichText::new(words).size(14.).color(DIM));
        }
        top.add_space(14.);
        top.spacing_mut().item_spacing.y = 2.;
        if self.page != Page::Looking {
            self.parts(&mut top);
        }
        let mut row = ui.new_child(UiBuilder::new().max_rect(foot).layout(Layout::right_to_left(Align::Center)));
        let go = |ui: &mut Ui, words: &str| button(ui, words, Color32::from_gray(0xF4), Color32::BLACK, Some(130.)).clicked();
        if self.report.problem.is_some() {
            if go(&mut row, "Try again") {
                self.install();
            }
        } else if self.page == Page::Welcome {
            let nothing = self.report.parts[0] == How::Here && self.report.parts[3..6].iter().all(|p| *p == How::Here);
            if go(&mut row, if nothing { "Update" } else { "Install" }) {
                self.install();
            }
        } else if self.page == Page::Ready {
            if go(&mut row, "Close") {
                ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
            }
            if !ready && button(&mut row, "Open the page again", Color32::TRANSPARENT, DIM, None).clicked() {
                net::start_installed();
            }
        }
        if matches!(self.page, Page::Looking | Page::Working) {
            ui.ctx().request_repaint_after(Duration::from_millis(250));
        }
    }
}

impl eframe::App for Installer {
    fn ui(&mut self, ui: &mut Ui, _: &mut eframe::Frame) {
        self.show(ui);
    }
}

pub fn run(folder: PathBuf) -> eframe::Result {
    let icon = image::load_from_memory(include_bytes!("../onyx.png")).expect("built-in icon").to_rgba8();
    let icon = egui::IconData { width: icon.width(), height: icon.height(), rgba: icon.into_raw() };
    let viewport = egui::ViewportBuilder::default().with_title("Install Onyx").with_icon(icon).with_inner_size([520., 580.]).with_resizable(false).with_maximize_button(false);
    eframe::run_native("Install Onyx", eframe::NativeOptions { viewport, centered: true, ..Default::default() }, Box::new(|cc| {
        setup(&cc.egui_ctx);
        let mut me = Installer { folder, page: Page::Looking, report: read(""), looked: Instant::now(), script: None, update: std::env::args().any(|a| a == "--update") };
        me.script(LOOK, &["-Look"]);
        Ok(Box::new(me))
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every page of the window, as pictures when ONYX_SHOTS names a folder.
    #[test]
    fn every_page_can_be_drawn() {
        let page = |name: &str, page: Page, text: &str, words: &str| {
            let ctx = egui::Context::default();
            setup(&ctx);
            let mut me = Installer { folder: PathBuf::new(), page, report: read(text), looked: Instant::now() + Duration::from_secs(60), script: None, update: false };
            let mut paper = crate::tests::paint::Paper::default();
            let size = vec2(520., 580.);
            for n in 0..3 {
                let input = egui::RawInput { screen_rect: Some(Rect::from_min_size(egui::Pos2::ZERO, size)), time: Some(n as f64 * 0.3), ..Default::default() };
                let out = ctx.run_ui(input, |ui| me.show(ui));
                paper.take(&ctx, out);
            }
            assert!(paper.words.iter().any(|w| w.0.contains(words)), "{name}: {:?}", paper.words.iter().map(|w| &w.0).collect::<Vec<_>>());
            if let Some(dir) = std::env::var_os("ONYX_SHOTS") {
                paper.save(&ctx, size, &PathBuf::from(dir).join(format!("install-{name}.png")));
            }
        };
        page("welcome", Page::Welcome, "skip|python\nend|\n", "Install");
        page("working", Page::Working, "skip|python\nskip|node\ndone|files\nnow|packages\n", "Working on it");
        page("problem", Page::Working, "skip|python\nfail|Onyx is running. Shut it down in its settings, then try again.\n", "Try again");
        page("ready", Page::Ready, "skip|python\nskip|node\ndone|files\nskip|packages\nskip|codex\nskip|browser\nend|\n", "Close");
    }

    #[test]
    fn the_window_reads_what_the_script_says() {
        let r = read("skip|python\nskip|node\nnow|files\ndone|files\nnow|packages\nnow|co");
        assert_eq!(r.parts, [How::Here, How::Here, How::Done, How::Now, How::Open, How::Open, How::Open]);
        assert!(!r.end && !r.busy && r.problem.is_none());
        assert_eq!(read("now|codex\nfail|Codex did not work | code 1\n").problem.as_deref(), Some("Codex did not work | code 1"));
        assert!(read("busy|\nend|\n").busy);
        assert!(read("skip|models\nend|\n").end);
    }
}
