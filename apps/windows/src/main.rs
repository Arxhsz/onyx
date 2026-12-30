#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! Onyx for Windows: a light native window onto the models running on the PC.
mod alerts;
mod app;
mod browser;
mod desk;
mod cards;
mod chat;
#[cfg(feature = "drive")]
mod drive;
mod frame;
mod host;
mod icons;
mod install;
mod library;
mod look;
mod mark;
mod markdown;
mod memory;
mod messages;
mod model;
mod more;
mod net;
mod orb;
mod panels;
mod paste;
mod pictures;
mod place;
mod reflex;
mod selecting;
mod tour;
mod sidebar;
mod speech;
mod tidy;
mod spell;
#[cfg(test)]
mod tests;
mod update;
mod vault;
mod voice;
mod win;
mod work;

use eframe::egui;

fn main() -> eframe::Result {
    if let Some(files) = install::beside() {
        return install::run(files); // the same program, unpacked beside install.ps1, is the installer
    }
    if !win::first_instance() {
        return Ok(());
    }
    if std::env::var_os("ONYX_DATA").is_none() {
        win::register_app();
    }
    vault::protect_process();
    let icon = image::load_from_memory(include_bytes!("../onyx.png")).expect("built-in icon").to_rgba8();
    let icon = egui::IconData { width: icon.width(), height: icon.height(), rgba: icon.into_raw() };
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("Onyx")
            .with_decorations(false) // frame.rs draws the title bar
            .with_has_shadow(true)
            .with_app_id(win::APP_ID)
            .with_icon(icon)
            .with_inner_size([1120., 760.])
            .with_min_inner_size([460., 420.]),
        centered: !cfg!(feature = "drive"),
        ..Default::default()
    };
    #[cfg(feature = "drive")] // out of the way of whoever is using the PC
    let options = eframe::NativeOptions { viewport: options.viewport.clone().with_position([-6000., 100.]).with_active(false).with_taskbar(false), ..options };
    eframe::run_native("Onyx", options, Box::new(|cc| Ok(Box::new(app::App::new(cc)))))
}
