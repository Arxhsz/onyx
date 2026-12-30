//! New versions of Onyx: asks the public page on GitHub now and then, and installs one when the person presses Update.
use crate::net;
use ring::digest;
use serde_json::Value;
use std::{io::{Read, Write}, os::windows::process::CommandExt, path::{Path, PathBuf}, process::Command, time::Duration};

pub const HERE: &str = env!("CARGO_PKG_VERSION");
const PAGE: &str = "https://api.github.com/repositories/1517484369/releases/latest";
const APP: &str = "Onyx-Windows-App.zip";
const SERVER: &str = "Onyx-Windows.zip"; // Onyx itself, with the installer
const QUIET: u32 = 0x0800_0000;

#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    pub address: String,
    pub size: u64,
    /// Onyx on this PC is older than the release, not only this app.
    pub server: bool,
    pub have: String,
    proof: String,
}

fn number(version: &str) -> Option<[u32; 3]> {
    let mut parts = version.trim().trim_start_matches('v').split('.').map(|p| p.parse().ok());
    let found = [parts.next()??, parts.next()??, parts.next()??];
    parts.next().is_none().then_some(found)
}

/// The release in GitHub's answer, when it is newer and says what its file must be.
fn newer(said: &Value, than: &str, name: &str) -> Option<Release> {
    let version = said["tag_name"].as_str()?.trim_start_matches('v').to_owned();
    if number(&version)? <= number(than)? || said["draft"] == true || said["prerelease"] == true {
        return None;
    }
    let file = said["assets"].as_array()?.iter().find(|a| a["name"] == name)?;
    let address = file["browser_download_url"].as_str().filter(|a| a.starts_with("https://github.com/"))?.to_owned();
    let proof = file["digest"].as_str()?.strip_prefix("sha256:")?.to_lowercase();
    (proof.len() == 64).then_some(Release { version, address, size: file["size"].as_u64()?, server: name == SERVER, have: than.to_owned(), proof })
}

fn agent(limit: Duration) -> ureq::Agent {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    let tls = TlsConfig::builder().provider(TlsProvider::NativeTls).root_certs(RootCerts::PlatformVerifier).build();
    ureq::Agent::config_builder().tls_config(tls).timeout_global(Some(limit)).user_agent("onyx").build().into()
}

/// The version of Onyx itself, when the installer put it on this PC. The first ones did not write it down.
pub(crate) fn server() -> Option<String> {
    let folder = net::installed()?;
    let version = std::fs::read_to_string(folder.join("version.txt")).unwrap_or_default().trim().to_owned();
    Some(if number(&version).is_some() { version } else { "1.0.0".into() })
}

/// None as well when GitHub does not answer: then the next look is soon enough.
pub fn look() -> Option<Release> {
    let mut said = agent(Duration::from_secs(20)).get(PAGE).header("Accept", "application/vnd.github+json").call().ok()?;
    let said = serde_json::from_str(&said.body_mut().read_to_string().ok()?).ok()?;
    // Onyx itself first: it runs the models, and may be too old to start and look for itself
    server().and_then(|v| newer(&said, &v, SERVER)).or_else(|| newer(&said, HERE, APP))
}

/// The builds for one's own computers carry an address and are not on GitHub: they get their versions by hand.
pub fn possible() -> bool {
    net::public()
}

fn fetch(release: &Release, to: &Path, tell: impl Fn(f32)) -> Result<(), String> {
    let words = |e: &dyn std::fmt::Display| format!("The download did not work: {e}");
    let mut from = agent(Duration::from_secs(3600)).get(&release.address).call().map_err(|e| words(&e))?;
    let mut from = from.body_mut().as_reader();
    let mut file = std::fs::File::create(to).map_err(|e| words(&e))?;
    let (mut sum, mut have, mut piece) = (digest::Context::new(&digest::SHA256), 0u64, vec![0u8; 1 << 16]);
    loop {
        let n = from.read(&mut piece).map_err(|e| words(&e))?;
        if n == 0 {
            break;
        }
        have += n as u64;
        if have > release.size {
            break;
        }
        sum.update(&piece[..n]);
        file.write_all(&piece[..n]).map_err(|e| words(&e))?;
        tell(have as f32 / release.size.max(1) as f32);
    }
    let sum: String = sum.finish().as_ref().iter().map(|b| format!("{b:02x}")).collect();
    if have != release.size || sum != release.proof {
        drop(file);
        let _ = std::fs::remove_file(to);
        return Err("The download arrived damaged and was thrown away. Try again.".into());
    }
    Ok(())
}

/// Downloads, checks and unpacks a release, puts it in place of this app and starts it. The new one closes this one.
pub fn install(release: &Release, tell: impl Fn(f32)) -> Result<(), String> {
    let folder = std::env::temp_dir().join(format!("onyx-{}", release.version));
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder).map_err(|e| e.to_string())?;
    let zip = folder.join(if release.server { SERVER } else { APP });
    fetch(release, &zip, tell)?;
    // tar comes with Windows and reads zip files
    let tar = PathBuf::from(std::env::var_os("SystemRoot").unwrap_or("C:\\Windows".into())).join("System32\\tar.exe");
    let open = Command::new(tar).arg("-xf").arg(&zip).arg("-C").arg(&folder).creation_flags(QUIET).status().map_err(|e| e.to_string())?;
    let _ = std::fs::remove_file(&zip);
    if release.server {
        let window = folder.join("window.ps1");
        if !open.success() || !window.is_file() {
            return Err("The download could not be unpacked. Try again.".into());
        }
        return Command::new("powershell.exe").args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File"]).arg(&window).arg("-Update")
            .current_dir(&folder).creation_flags(QUIET).spawn().map(drop).map_err(|e| e.to_string());
    }
    let new = folder.join("Onyx.exe");
    if !open.success() || !new.is_file() {
        return Err("The download could not be unpacked. Try again.".into());
    }
    let mine = std::env::current_exe().map_err(|e| e.to_string())?;
    let old = mine.with_file_name(format!("Onyx {HERE}.old"));
    let _ = std::fs::remove_file(&old);
    std::fs::rename(&mine, &old).map_err(|e| format!("The app cannot be replaced: {e}"))?;
    if let Err(e) = std::fs::copy(&new, &mine) {
        let _ = std::fs::rename(&old, &mine);
        return Err(format!("The app cannot be replaced: {e}"));
    }
    Command::new(&mine).spawn().map(drop).map_err(|e| e.to_string())
}

/// What an earlier update left behind.
pub fn tidy() {
    let Some(folder) = std::env::current_exe().ok().and_then(|p| p.parent().map(Path::to_owned)) else { return };
    for file in std::fs::read_dir(folder).into_iter().flatten().flatten() {
        let name = file.file_name().to_string_lossy().into_owned();
        if name.starts_with("Onyx ") && name.ends_with(".old") {
            let _ = std::fs::remove_file(file.path());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn said(tag: &str, digest: Value) -> Value {
        json!({"tag_name": tag, "draft": false, "prerelease": false, "assets": [{"name": APP, "size": 5, "digest": digest, "browser_download_url": "https://github.com/a/b/Onyx-Windows-App.zip"}]})
    }

    #[test]
    fn only_a_newer_release_with_a_proof_counts() {
        let proof = json!(format!("sha256:{}", "a".repeat(64)));
        assert_eq!(newer(&said("v1.10.0", proof.clone()), "1.9.9", APP).unwrap().version, "1.10.0");
        for (tag, than) in [("v1.1.0", "1.1.0"), ("v1.0.9", "1.1.0"), ("nightly", "1.1.0"), ("v2", "1.1.0")] {
            assert!(newer(&said(tag, proof.clone()), than, APP).is_none(), "{tag}");
        }
        assert!(newer(&said("v9.0.0", Value::Null), "1.0.0", APP).is_none());
        assert!(newer(&said("v9.0.0", proof.clone()), "1.0.0", SERVER).is_none(), "the other file is not there");
        let mut elsewhere = said("v9.0.0", proof);
        elsewhere["assets"][0]["browser_download_url"] = json!("https://example.com/Onyx-Windows.zip");
        assert!(newer(&elsewhere, "1.0.0", APP).is_none());
    }
}
