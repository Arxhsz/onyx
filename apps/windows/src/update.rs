//! New versions of Onyx: asks the public page on GitHub now and then, and installs one when the person presses Update.
use crate::net;
use ring::digest;
use serde_json::Value;
use std::{io::{Read, Write}, os::windows::process::CommandExt, path::{Path, PathBuf}, process::Command, time::Duration};

pub const HERE: &str = env!("CARGO_PKG_VERSION");
const PAGE: &str = "https://api.github.com/repositories/1517484369/releases/latest";
const FILE: &str = "Onyx-Windows.zip";
const QUIET: u32 = 0x0800_0000;

#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    pub address: String,
    pub size: u64,
    proof: String,
}

fn number(version: &str) -> Option<[u32; 3]> {
    let mut parts = version.trim().trim_start_matches('v').split('.').map(|p| p.parse().ok());
    let found = [parts.next()??, parts.next()??, parts.next()??];
    parts.next().is_none().then_some(found)
}

/// The release in GitHub's answer, when it is newer and says what its file must be.
fn newer(said: &Value, than: &str) -> Option<Release> {
    let version = said["tag_name"].as_str()?.trim_start_matches('v').to_owned();
    if number(&version)? <= number(than)? || said["draft"] == true || said["prerelease"] == true {
        return None;
    }
    let file = said["assets"].as_array()?.iter().find(|a| a["name"] == FILE)?;
    let address = file["browser_download_url"].as_str().filter(|a| a.starts_with("https://github.com/"))?.to_owned();
    let proof = file["digest"].as_str()?.strip_prefix("sha256:")?.to_lowercase();
    (proof.len() == 64).then_some(Release { version, address, size: file["size"].as_u64()?, proof })
}

fn agent(limit: Duration) -> ureq::Agent {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    let tls = TlsConfig::builder().provider(TlsProvider::NativeTls).root_certs(RootCerts::PlatformVerifier).build();
    ureq::Agent::config_builder().tls_config(tls).timeout_global(Some(limit)).user_agent("onyx").build().into()
}

/// None as well when GitHub does not answer: then the next look is soon enough.
pub fn look() -> Option<Release> {
    let mut said = agent(Duration::from_secs(20)).get(PAGE).header("Accept", "application/vnd.github+json").call().ok()?;
    newer(&serde_json::from_str(&said.body_mut().read_to_string().ok()?).ok()?, HERE)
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

/// Downloads, checks and unpacks a release, then starts what puts it in place. This app is replaced a moment later.
pub fn install(release: &Release, tell: impl Fn(f32)) -> Result<(), String> {
    let folder = std::env::temp_dir().join(format!("onyx-{}", release.version));
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder).map_err(|e| e.to_string())?;
    let zip = folder.join(FILE);
    fetch(release, &zip, tell)?;
    // tar comes with Windows and reads zip files
    let tar = PathBuf::from(std::env::var_os("SystemRoot").unwrap_or("C:\\Windows".into())).join("System32\\tar.exe");
    let open = Command::new(tar).arg("-xf").arg(&zip).arg("-C").arg(&folder).creation_flags(QUIET).status().map_err(|e| e.to_string())?;
    let _ = std::fs::remove_file(&zip);
    let new = folder.join("Install Onyx.exe");
    if !open.success() || !new.is_file() {
        return Err("The download could not be unpacked. Try again.".into());
    }
    if net::is_installed() {
        return Command::new(&new).arg("--update").current_dir(&folder).spawn().map(drop).map_err(|e| e.to_string());
    }
    // only the app is on this computer, its server is on another one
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
        json!({"tag_name": tag, "draft": false, "prerelease": false, "assets": [{"name": FILE, "size": 5, "digest": digest, "browser_download_url": "https://github.com/a/b/Onyx-Windows.zip"}]})
    }

    #[test]
    fn only_a_newer_release_with_a_proof_counts() {
        let proof = json!(format!("sha256:{}", "a".repeat(64)));
        assert_eq!(newer(&said("v1.10.0", proof.clone()), "1.9.9").unwrap().version, "1.10.0");
        for (tag, than) in [("v1.1.0", "1.1.0"), ("v1.0.9", "1.1.0"), ("nightly", "1.1.0"), ("v2", "1.1.0")] {
            assert!(newer(&said(tag, proof.clone()), than).is_none(), "{tag}");
        }
        assert!(newer(&said("v9.0.0", Value::Null), "1.0.0").is_none());
        let mut elsewhere = said("v9.0.0", proof);
        elsewhere["assets"][0]["browser_download_url"] = json!("https://example.com/Onyx-Windows.zip");
        assert!(newer(&elsewhere, "1.0.0").is_none());
    }

    #[test]
    #[ignore = "asks GitHub and downloads"]
    fn a_real_release_arrives_whole() {
        let mut page = agent(Duration::from_secs(20)).get(PAGE).call().unwrap();
        let mut release = newer(&serde_json::from_str(&page.body_mut().read_to_string().unwrap()).unwrap(), "0.0.1").unwrap();
        let to = std::env::temp_dir().join("onyx-update-test.zip");
        fetch(&release, &to, |_| {}).unwrap();
        assert_eq!(std::fs::metadata(&to).unwrap().len(), release.size);
        release.proof = "0".repeat(64);
        assert!(fetch(&release, &to, |_| {}).is_err() && !to.exists());
    }
}
