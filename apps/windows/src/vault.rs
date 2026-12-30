//! The password vault on this computer. The design, its limits and the messages are in VAULT.md.
//! Everything is sealed and opened here; the PC's server only keeps what it cannot read.
//! No secret goes into a message, a log, an error text or a setting.
use eframe::egui::{self, Color32, RichText, Ui};
use ring::{aead, agreement, digest, hkdf, pbkdf2, rand::SecureRandom, signature};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashMap},
    path::{Path, PathBuf},
    sync::{Arc, Mutex, mpsc},
    time::{Duration, Instant},
};
use zeroize::{Zeroize, Zeroizing};

const FORMAT: &str = "onyx-vault/1";
const ROUNDS: u32 = 600_000;
const LETTERS: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const OPEN_FOR: Duration = Duration::from_secs(300);
const CLIPBOARD_FOR: Duration = Duration::from_secs(30);

pub type Key = Zeroizing<[u8; 32]>;
type Answer<T> = Result<T, String>;

// Seals

fn random<const N: usize>() -> [u8; N] {
    let mut out = [0; N];
    ring::rand::SystemRandom::new().fill(&mut out).expect("Windows has no random numbers");
    out
}

fn to64(data: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD.encode(data)
}

fn from64(text: &str) -> Option<Vec<u8>> {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD.decode(text).ok()
}

fn new_id() -> String {
    random::<16>().iter().map(|b| format!("{b:02x}")).collect()
}

fn bound(parts: &[&str]) -> Vec<u8> {
    [&[FORMAT], parts].concat().join("\n").into_bytes()
}

fn aes(key: &[u8; 32]) -> aead::LessSafeKey {
    aead::LessSafeKey::new(aead::UnboundKey::new(&aead::AES_256_GCM, key).expect("32 bytes"))
}

fn seal(key: &[u8; 32], text: &[u8], parts: &[&str]) -> String {
    let nonce = random::<12>();
    let mut data = Zeroizing::new(Vec::with_capacity(text.len() + 16));
    data.extend_from_slice(text);
    aes(key).seal_in_place_append_tag(aead::Nonce::assume_unique_for_key(nonce), aead::Aad::from(bound(parts)), &mut *data).expect("short text");
    to64(&[&nonce[..], &data[..]].concat())
}

fn open(key: &[u8; 32], sealed: &str, parts: &[&str]) -> Option<Zeroizing<Vec<u8>>> {
    let mut data = Zeroizing::new(from64(sealed)?);
    let nonce: [u8; 12] = data.get(..12)?.try_into().ok()?;
    let length = aes(key).open_in_place(aead::Nonce::assume_unique_for_key(nonce), aead::Aad::from(bound(parts)), &mut data[12..]).ok()?.len();
    Some(Zeroizing::new(data[12..12 + length].to_vec()))
}

fn open_key(key: &[u8; 32], sealed: &str, parts: &[&str]) -> Option<Key> {
    Some(Zeroizing::new(open(key, sealed, parts)?.as_slice().try_into().ok()?))
}

/// A code people can write down: `groups` times four letters.
fn new_code(groups: usize) -> Zeroizing<String> {
    let mut code = Zeroizing::new(String::with_capacity(groups * 5));
    for (n, byte) in Zeroizing::new(random::<64>()).iter().take(groups * 4).enumerate() {
        if n > 0 && n % 4 == 0 {
            code.push('-');
        }
        code.push(LETTERS[(byte & 31) as usize] as char);
    }
    code
}

fn plain_code(typed: &str) -> Zeroizing<String> {
    let letter = |c: char| match c.to_ascii_uppercase() {
        'O' => '0',
        'I' | 'L' => '1',
        c => c,
    };
    Zeroizing::new(typed.chars().filter(|c| !c.is_whitespace() && *c != '-').map(letter).collect())
}

fn code_key(code: &str, salt: &[u8]) -> Key {
    let mut key = Zeroizing::new([0; 32]);
    pbkdf2::derive(pbkdf2::PBKDF2_HMAC_SHA256, ROUNDS.try_into().expect("not zero"), salt, plain_code(code).as_bytes(), &mut *key);
    key
}

/// The vault key under a code, for the recovery sheet or a new device.
fn seal_with_code(key: &Key, code: &str, parts: &[&str]) -> (String, String) {
    let salt = random::<16>();
    (to64(&salt), seal(&code_key(code, &salt), &key[..], parts))
}

fn open_with_code(code: &str, salt: &str, sealed: &str, parts: &[&str]) -> Option<Key> {
    open_key(&code_key(code, &from64(salt)?), sealed, parts)
}

// Letting a device in without typing a code

/// Two devices agree on a key over the PC's server (X25519). Each shows six digits made from everything both have sent. The new device has promised
/// its part before it saw the other one, so a server in between cannot try until both numbers fit: it has one guess in a million.
struct Pair {
    join: String,
    private: Option<agreement::EphemeralPrivateKey>,
    public: Vec<u8>,
    nonce: [u8; 32],
    shared: Option<Zeroizing<Vec<u8>>>,
    vault: String,
    number: String,
    agreed: bool,
    letter: Option<(String, String)>, // salt and sealed vault key
}

fn promise(join: &str, key: &[u8], nonce: &[u8]) -> String {
    to64(digest::digest(&digest::SHA256, &[&bound(&["pair", join])[..], b"\n", key, nonce].concat()).as_ref())
}

/// `old`: the key of the device that has the vault. `new`: that of the one that wants in.
fn pair_number(join: &str, vault: &str, old: &[u8], new: &[u8], nonce: &[u8]) -> String {
    let hash = digest::digest(&digest::SHA256, &[&bound(&["number", join, vault])[..], b"\n", old, new, nonce].concat());
    let value = u64::from_be_bytes(hash.as_ref()[..8].try_into().expect("8 bytes")) % 1_000_000;
    format!("{:03} {:03}", value / 1000, value % 1000)
}

fn pair_key(shared: &[u8], salt: &[u8], join: &str, vault: &str) -> Key {
    let mut key = Zeroizing::new([0; 32]);
    let info = bound(&["pair", join, vault]);
    hkdf::Salt::new(hkdf::HKDF_SHA256, salt).extract(shared).expand(&[&info], hkdf::HKDF_SHA256).and_then(|k| k.fill(&mut *key)).expect("32 bytes");
    key
}

impl Pair {
    fn new(join: String) -> Self {
        let private = agreement::EphemeralPrivateKey::generate(&agreement::X25519, &ring::rand::SystemRandom::new()).expect("Windows has no random numbers");
        let public = private.compute_public_key().expect("a key").as_ref().to_vec();
        Pair { join, private: Some(private), public, nonce: random(), shared: None, vault: String::new(), number: String::new(), agreed: false, letter: None }
    }

    /// Takes the other device's key, once.
    fn meet(&mut self, theirs: &[u8]) -> bool {
        let Some(mine) = self.private.take() else { return false };
        self.shared = agreement::agree_ephemeral(mine, &agreement::UnparsedPublicKey::new(&agreement::X25519, theirs), |s| Zeroizing::new(s.to_vec())).ok();
        self.shared.is_some()
    }

    fn key(&self, salt: &[u8]) -> Option<Key> {
        Some(pair_key(self.shared.as_ref()?, salt, &self.join, &self.vault))
    }
}

/// A device that asks to come in, and the one being let in right now.
struct Letting {
    name: String,
    promise: String,
    pair: Pair,
    until: Instant,
}

/// An account that the AI's browser on the PC is signed in to, or was. Kept there, not in the vault.
struct Account {
    id: String,
    name: String,
    url: String,
    state: String,
}

// Addresses

/// Scheme, host and port the way a browser writes them; None for an address that never gets a secret.
pub fn origin(text: &str) -> Option<String> {
    let text = text.trim();
    let url = if text.contains("://") { url::Url::parse(text) } else { url::Url::parse(&format!("https://{text}")) }.ok()?;
    let host = url.host_str()?.trim_end_matches('.').to_owned();
    let here = matches!(host.as_str(), "localhost" | "127.0.0.1" | "[::1]") || host.ends_with(".localhost");
    if host.is_empty() || !(url.scheme() == "https" || url.scheme() == "http" && here) {
        return None;
    }
    Some(format!("{}://{host}{}", url.scheme(), url.port().map(|p| format!(":{p}")).unwrap_or_default()))
}

// Entries

#[derive(Clone, Default, Debug, PartialEq)]
pub struct Card {
    pub kind: String,
    pub name: String,
    pub sites: Vec<String>,
    pub user: String,
    pub deleted: bool,
}

#[derive(Clone, Default, PartialEq)]
pub struct Secret {
    pub secret: String,
    pub notes: String,
    pub otp: String,
}

impl Drop for Secret {
    fn drop(&mut self) {
        self.secret.zeroize();
        self.notes.zeroize();
        self.otp.zeroize();
    }
}

fn text(v: &Value) -> String {
    v.as_str().unwrap_or_default().to_owned()
}

impl Card {
    fn write(&self) -> Vec<u8> {
        let v = if self.deleted { json!({"deleted": true}) } else { json!({"kind": self.kind, "name": self.name, "sites": self.sites, "user": self.user}) };
        v.to_string().into_bytes()
    }
    fn read(data: &[u8]) -> Option<Self> {
        let v: Value = serde_json::from_slice(data).ok()?;
        let sites = v["sites"].as_array().map(|a| a.iter().filter_map(|s| origin(s.as_str()?)).collect()).unwrap_or_default();
        Some(Card { kind: text(&v["kind"]), name: text(&v["name"]), sites, user: text(&v["user"]), deleted: v["deleted"] == true })
    }
}

impl Secret {
    fn write(&self) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(json!({"secret": self.secret, "notes": self.notes, "otp": self.otp}).to_string().into_bytes())
    }
    fn read(data: &[u8]) -> Option<Self> {
        let v: Value = serde_json::from_slice(data).ok()?;
        Some(Secret { secret: text(&v["secret"]), notes: text(&v["notes"]), otp: text(&v["otp"]) })
    }
}

/// One entry as it is stored: sealed.
#[derive(Clone, Debug, PartialEq)]
struct Sealed {
    version: u64,
    card: String,
    secret: String,
}

impl Sealed {
    fn new(key: &Key, vault: &str, id: &str, version: u64, card: &Card, secret: &Secret) -> Self {
        let v = version.to_string();
        Sealed { version, card: seal(key, &card.write(), &[vault, id, &v, "card"]), secret: seal(key, &secret.write(), &[vault, id, &v, "secret"]) }
    }
    fn card(&self, key: &Key, vault: &str, id: &str) -> Option<Card> {
        Card::read(&open(key, &self.card, &[vault, id, &self.version.to_string(), "card"])?)
    }
    fn secret(&self, key: &Key, vault: &str, id: &str) -> Option<Secret> {
        Secret::read(&open(key, &self.secret, &[vault, id, &self.version.to_string(), "secret"])?)
    }
    fn message(&self, id: &str, base: u64) -> Value {
        json!({"id": id, "base": base, "version": self.version, "card": self.card, "secret": self.secret})
    }
    fn read(v: &Value) -> Option<(String, Self)> {
        let id = v["id"].as_str().filter(|i| i.len() == 32 && i.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')))?;
        Some((id.to_owned(), Sealed { version: v["version"].as_u64()?, card: v["card"].as_str()?.to_owned(), secret: v["secret"].as_str()?.to_owned() }))
    }
}

type Items = BTreeMap<String, Sealed>;

fn read_items(v: &Value) -> Items {
    v.as_array().map(|a| a.iter().filter_map(Sealed::read).collect()).unwrap_or_default()
}

// Import

pub struct Row {
    card: Card,
    secret: Secret,
}

const TABLE: usize = 20 << 20; // bytes in one table

/// Every .csv file in a ZIP, unpacked in memory only. Safari's export makes such a file.
fn zip_tables(data: &[u8]) -> Option<Vec<Zeroizing<Vec<u8>>>> {
    let number = |at: usize, size: usize| -> Option<usize> { Some(data.get(at..at.checked_add(size)?)?.iter().rev().fold(0, |n, b| n << 8 | *b as usize)) };
    // the list of files stands at the end, before a comment of at most 65535 bytes
    let last = data.len().checked_sub(22)?;
    let end = (last.saturating_sub(65535)..=last).rev().find(|at| number(*at, 4) == Some(0x0605_4B50))?;
    let (mut at, mut out) = (number(end + 16, 4)?, vec![]);
    for _ in 0..number(end + 10, 2)? {
        if number(at, 4)? != 0x0201_4B50 {
            return None;
        }
        let (method, packed, size, name, local) = (number(at + 10, 2)?, number(at + 20, 4)?, number(at + 24, 4)?, number(at + 28, 2)?, number(at + 42, 4)?);
        let path = String::from_utf8_lossy(data.get(at + 46..at + 46 + name)?).to_lowercase();
        at += 46 + name + number(at + 30, 2)? + number(at + 32, 2)?;
        if !path.ends_with(".csv") || path.starts_with("__macosx") || size == 0 || size > TABLE {
            continue;
        }
        if number(local, 4)? != 0x0403_4B50 {
            return None;
        }
        let from = local + 30 + number(local + 26, 2)? + number(local + 28, 2)?;
        let body = data.get(from..from + packed)?;
        let mut plain = Zeroizing::new(Vec::with_capacity(size + 1));
        match method {
            0 => plain.extend_from_slice(body),
            8 => _ = std::io::Read::read_to_end(&mut std::io::Read::take(flate2::read::DeflateDecoder::new(body), size as u64 + 1), &mut plain).ok()?,
            _ => return None,
        }
        if plain.len() != size {
            return None;
        }
        out.push(plain);
    }
    Some(out)
}

/// A CSV file, or the ZIP that Safari's export makes: one table for each Safari profile, next to other things.
pub fn read_export(data: &[u8]) -> Answer<(Vec<Row>, usize)> {
    if !data.starts_with(b"PK\x03\x04") {
        return read_csv(data);
    }
    let tables = zip_tables(data).ok_or("This ZIP file could not be read. Export it again.")?;
    let found: Vec<_> = tables.iter().filter_map(|t| read_csv(t).ok()).collect();
    if found.is_empty() {
        return Err("There are no passwords in this file. Export again and leave Passwords switched on.".into());
    }
    let (mut rows, mut empty): (Vec<Row>, usize) = (vec![], 0);
    for (some, without) in found {
        empty += without;
        for row in some {
            if !rows.iter().any(|r| r.card.sites == row.card.sites && r.card.user == row.card.user && r.secret.secret == row.secret.secret) {
                rows.push(row);
            }
        }
    }
    Ok((rows, empty))
}

/// Reads what Chrome, Edge, Firefox, Safari and Apple Passwords export. The second value counts lines without a password.
pub fn read_csv(data: &[u8]) -> Answer<(Vec<Row>, usize)> {
    let data = data.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(data);
    std::str::from_utf8(data).map_err(|_| "This file is not a CSV export in UTF-8.")?;
    let mut reader = csv::ReaderBuilder::new().flexible(true).from_reader(data);
    let heads: Vec<String> = reader.headers().map_err(|_| "This file could not be read.")?.iter().map(|h| h.trim().to_lowercase()).collect();
    let place = |names: &[&str]| heads.iter().position(|h| names.contains(&h.as_str()));
    let (Some(password), Some(url)) = (place(&["password"]), place(&["url"])) else {
        return Err("This is not a password export from Chrome, Edge, Firefox or Apple Passwords.".into());
    };
    let (name, user, notes, otp) = (place(&["name", "title"]), place(&["username"]), place(&["note", "notes"]), place(&["otpauth"]));
    let (mut rows, mut empty): (Vec<Row>, usize) = (Vec::new(), 0);
    for line in reader.records() {
        let line = line.map_err(|_| "This file could not be read.")?;
        let cell = |n: Option<usize>| n.and_then(|n| line.get(n)).unwrap_or_default().to_owned();
        if cell(Some(password)).is_empty() {
            empty += 1;
            continue;
        }
        let (address, mut notes) = (cell(Some(url)), cell(notes));
        let site = origin(&address);
        if site.is_none() && !address.is_empty() {
            notes = format!("{notes}\nAddress: {address}").trim().to_owned();
        }
        let short = site.as_deref().and_then(|s| s.split("://").nth(1)).unwrap_or(&address).to_owned();
        let name = Some(cell(name)).filter(|n| !n.trim().is_empty()).unwrap_or(short);
        let row = Row { card: Card { kind: "login".into(), name, sites: site.into_iter().collect(), user: cell(user), deleted: false }, secret: Secret { secret: cell(Some(password)), notes, otp: cell(otp) } };
        if !rows.iter().any(|r| r.card.sites == row.card.sites && r.card.user == row.card.user && r.secret.secret == row.secret.secret) {
            rows.push(row);
        }
    }
    Ok((rows, empty))
}

#[derive(Clone, PartialEq, Debug)]
enum Fate {
    New,
    Same,
    Changes(String),
}

pub struct Import {
    path: PathBuf,
    rows: Vec<(Row, Fate)>,
    empty: usize,
    change: bool, // also replace passwords that differ
}

// The check: Windows Hello, or a stand-in for tests

pub trait Guard: Send + Sync {
    /// Makes this device's key anew, then does the same as `check`.
    fn create(&self, challenge: &[u8]) -> Answer<Key>;
    /// Asks the person, then gives the key that belongs to the challenge.
    fn check(&self, challenge: &[u8]) -> Answer<Key>;
}

/// The key that seals the vault key, from a signature that exists only after a Windows Hello check.
fn key_from_signature(signature: &[u8], challenge: &[u8]) -> Key {
    struct Length;
    impl hkdf::KeyType for Length {
        fn len(&self) -> usize {
            32
        }
    }
    let mut key = Zeroizing::new([0; 32]);
    let source = hkdf::Salt::new(hkdf::HKDF_SHA256, challenge).extract(signature);
    source.expand(&[b"onyx-vault/1 device key"], Length).and_then(|k| k.fill(&mut *key)).expect("32 bytes");
    key
}

pub struct Hello;

mod hello {
    use super::*;
    use windows::{
        Security::{
            Credentials::{KeyCredential, KeyCredentialCreationOption, KeyCredentialManager, KeyCredentialRetrievalResult, KeyCredentialStatus},
            Cryptography::{Core::CryptographicPublicKeyBlobType, CryptographicBuffer},
        },
        Storage::Streams::IBuffer,
        core::{Array, HSTRING},
    };

    const NAME: &str = "Onyx vault";

    fn problem(status: KeyCredentialStatus) -> String {
        match status {
            KeyCredentialStatus::UserCanceled | KeyCredentialStatus::UserPrefersPassword => "Windows Hello was cancelled.",
            KeyCredentialStatus::NotFound => "Windows Hello has no key for the vault. Add this PC to the vault again.",
            KeyCredentialStatus::SecurityDeviceLocked => "Windows Hello is locked. Sign in to Windows again.",
            _ => "Windows Hello did not work.",
        }
        .into()
    }

    fn bytes(buffer: &IBuffer) -> windows::core::Result<Vec<u8>> {
        let mut out = Array::new();
        CryptographicBuffer::CopyToByteArray(buffer, &mut out)?;
        Ok(out.to_vec())
    }

    fn found(result: KeyCredentialRetrievalResult) -> Answer<KeyCredential> {
        match result.Status().map_err(words)? {
            KeyCredentialStatus::Success => result.Credential().map_err(words),
            other => Err(problem(other)),
        }
    }

    fn words(e: windows::core::Error) -> String {
        format!("Windows Hello did not work ({:#010x}).", e.code().0)
    }

    fn sign(credential: &KeyCredential, challenge: &[u8]) -> Answer<Key> {
        let data = CryptographicBuffer::CreateFromByteArray(challenge).map_err(words)?;
        let result = credential.RequestSignAsync(&data).and_then(|r| r.get()).map_err(words)?;
        match result.Status().map_err(words)? {
            KeyCredentialStatus::Success => {}
            other => return Err(problem(other)),
        }
        let signature = Zeroizing::new(result.Result().and_then(|b| bytes(&b)).map_err(words)?);
        let public = credential.RetrievePublicKeyWithBlobType(CryptographicPublicKeyBlobType::Pkcs1RsaPublicKey).and_then(|b| bytes(&b)).map_err(words)?;
        steady(&public, challenge, &signature)?;
        Ok(key_from_signature(&signature, challenge))
    }

    impl Guard for Hello {
        fn create(&self, challenge: &[u8]) -> Answer<Key> {
            if !KeyCredentialManager::IsSupportedAsync().and_then(|r| r.get()).map_err(words)? {
                return Err("Set up Windows Hello first: Windows Settings, Accounts, Sign-in options.".into());
            }
            let made = KeyCredentialManager::RequestCreateAsync(&HSTRING::from(NAME), KeyCredentialCreationOption::ReplaceExisting);
            sign(&found(made.and_then(|r| r.get()).map_err(words)?)?, challenge)
        }
        fn check(&self, challenge: &[u8]) -> Answer<Key> {
            sign(&found(KeyCredentialManager::OpenAsync(&HSTRING::from(NAME)).and_then(|r| r.get()).map_err(words)?)?, challenge)
        }
    }
}

/// Only a PKCS#1 v1.5 signature is the same every time, and only then can the vault be opened again.
fn steady(public: &[u8], challenge: &[u8], signature: &[u8]) -> Answer<()> {
    signature::UnparsedPublicKey::new(&signature::RSA_PKCS1_2048_8192_SHA256, public)
        .verify(challenge, signature)
        .map_err(|_| "This PC's Windows Hello key does not fit the vault.".into())
}

// What this device keeps: its sealed key and a sealed copy of the last good state

#[derive(Clone, Default)]
struct Local {
    device: String,
    vault: String,
    challenge: Vec<u8>,
    sealed: String,
    each_time: bool,
    recovery: Value,
    items: Items,
}

impl Local {
    fn load(path: &Path) -> Answer<Option<Self>> {
        let data = match std::fs::read(path) {
            Ok(d) => d,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(_) => return Err("The vault file of this PC could not be read.".into()),
        };
        let v: Value = serde_json::from_slice(&data).map_err(|_| "The vault file of this PC is damaged. Use the recovery code or another device.")?;
        let challenge = from64(v["challenge"].as_str().unwrap_or_default()).unwrap_or_default();
        Ok(Some(Local { device: text(&v["device"]), vault: text(&v["vault"]), challenge, sealed: text(&v["sealed"]), each_time: v["eachTime"] == true, recovery: v["recovery"].clone(), items: read_items(&v["items"]) }))
    }

    fn save(&self, path: &Path) -> Answer<()> {
        let items: Vec<Value> = self.items.iter().map(|(id, i)| i.message(id, 0)).collect();
        let v = json!({"device": self.device, "vault": self.vault, "challenge": to64(&self.challenge), "sealed": self.sealed, "eachTime": self.each_time, "recovery": self.recovery, "items": items});
        let new = path.with_extension("new");
        std::fs::write(&new, v.to_string()).and_then(|_| std::fs::rename(&new, path)).map_err(|_| "The vault could not be saved on this PC.".into())
    }
}

/// Seals the vault key for this device.
fn enroll(guard: &dyn Guard, key: &Key, vault: &str, device: &str, fresh: bool) -> Answer<Local> {
    let challenge = random::<32>().to_vec();
    let wrap = if fresh { guard.create(&challenge)? } else { guard.check(&challenge)? };
    Ok(Local { device: device.into(), vault: vault.into(), sealed: seal(&wrap, &key[..], &[vault, "device"]), challenge, each_time: true, ..Default::default() })
}

fn unlock(guard: &dyn Guard, local: &Local) -> Answer<Key> {
    open_key(&*guard.check(&local.challenge)?, &local.sealed, &[&local.vault, "device"]).ok_or_else(|| "This PC's key does not open the vault any more. Use the recovery code or another device.".into())
}

// The vault as the window uses it

#[derive(Default)]
struct Server {
    asked: bool,
    exists: bool,
    vault: String,
    rev: u64,
    recovery: Value,
    items: Items,
    devices: Vec<(String, String, String)>,
}

#[derive(Clone, Default)]
struct Draft {
    id: Option<String>,
    card: Card,
    secret: Secret,
    sites: String,
}

#[derive(Clone)]
struct Fill {
    ask: String,
    want: String,
    chat: String,
    thread: String,
    address: String, // as it is shown
    kind: Wanted,
    until: Instant,
    going: bool, // the secret is on its way
}

#[derive(Clone)]
enum Wanted {
    Page(Option<String>), // the page's origin, if a secret may go there
    Code,                 // a one-time code for the page
    Command { command: String, variable: String },
}

/// What happens once the person passed the check.
enum Then {
    List,
    Show(String),
    Copy(String),
    Edit(String),
    Save(Draft),
    Delete(String),
    Plan(PathBuf, Vec<Row>, usize),
    Import,
    Admit { join: String, code: Zeroizing<String> },
    LetIn,
    Choose,                                                           // for the box in the chat
    Keep { place: String, user: String, secret: Zeroizing<String> }, // typed there just now
    Recovery,
    Rotate,
    Restore,
    Fill(String),
}

/// Results of work that happens outside the window's thread.
enum Done {
    Key(Answer<Key>),
    Enrolled(Answer<(Local, Key, Option<Zeroizing<String>>, Option<String>)>), // recovery code for a new vault, id of a join
    Staged(Answer<Box<(Value, Local, Items, Zeroizing<String>)>>),
    Ran(Answer<(i32, String)>),
    Picked(PathBuf, Answer<(Vec<Row>, usize)>),
}

enum Page {
    List,
    Entry(String),
    Edit,
    Import,
    More,
    AddDevice { join: String, code: Zeroizing<String> },
    Letting,
    WriteDown { code: Zeroizing<String>, sure: bool },
}

struct Joining {
    join: String,
    code: Zeroizing<String>,
    until: Instant,
}

/// Waits for the server's answer: what was sent, so that it counts only once it is saved.
enum Sent {
    Items { items: Items, cards: Vec<(String, Card)>, draft: Option<Draft>, import: Option<PathBuf> },
    Whole(Box<(Local, Items)>),
    Recovery(Value),
    Other(&'static str),
}

/// Whether the list is open, until when, and the key itself unless every use needs its own check.
type Held = Arc<Mutex<Option<(Option<Key>, Instant)>>>;

/// What is typed into the box in the chat.
#[derive(Default)]
struct CardBox {
    user: String,
    secret: Zeroizing<String>,
    code: String,
    keep: bool,
    typing: bool,
    open: bool, // the list was opened only for this box
}

pub struct Vault {
    file: PathBuf,
    computer: String,
    send: Box<dyn Fn(Value)>,
    wake: Arc<dyn Fn() + Send + Sync>,
    guard: Arc<dyn Guard>,
    /// A Full PC chat is running here: every use needs its own check, and the window says why.
    pub risky: bool,
    local: Option<Local>,
    server: Server,
    held: Held,
    cards: Option<BTreeMap<String, Card>>, // the open list
    odd: Vec<String>,                      // entries that are missing, older or damaged on the server
    shown: Option<(String, Secret)>,
    page: Page,
    draft: Draft,
    clash: Option<Draft>,
    import: Option<Import>,
    delete_file: Option<PathBuf>,
    joining: Option<Joining>,
    joins: Vec<(String, String, String)>, // id, name, promise
    pair: Option<Pair>,                   // while this device is the new one
    letting: Option<Letting>,             // while this device lets another one in
    asked_to_join: bool,                  // it has asked the other devices by itself once
    accounts: Vec<Account>,
    window: bool, // a sign-in window is open on the PC
    tab: u8,      // 0 passwords, 1 sign-ins
    site: String,
    card: CardBox,
    /// The person wants the chat's browser: which chat (or the open one), and a page to open first.
    pub browse: Option<(Option<String>, Option<String>)>,
    fill: Option<Fill>,
    output: Option<String>,
    staged: Option<(Value, Sent)>, // a new vault, until the recovery code is written down
    typed: Zeroizing<String>,
    search: String,
    note: String,
    then: Option<Then>,
    busy: bool,
    sent: HashMap<String, Sent>,
    waits: Vec<(Instant, String)>, // when each of them went out
    done: (mpsc::Sender<Done>, mpsc::Receiver<Done>),
    copied: Option<(Instant, u32)>,
    looked: Instant,
    seen: u64,   // the last frame in which the page was drawn
    tried: bool, // it asked for Windows Hello by itself since the page was opened
}

impl Vault {
    /// `send`: a message for the PC's server. `wake`: draws the window again when something finished.
    pub fn new(folder: PathBuf, computer: String, send: impl Fn(Value) + 'static, wake: impl Fn() + Send + Sync + 'static) -> Self {
        let vault = Self::with(folder, computer, send, wake, Arc::new(Hello));
        system::lock_before_sleep(&vault.held);
        vault
    }

    fn with(folder: PathBuf, computer: String, send: impl Fn(Value) + 'static, wake: impl Fn() + Send + Sync + 'static, guard: Arc<dyn Guard>) -> Self {
        let file = folder.join("vault.json");
        let (local, note) = match Local::load(&file) {
            Ok(l) => (l, String::new()),
            Err(e) => (None, e),
        };
        Vault {
            file,
            computer,
            send: Box::new(send),
            wake: Arc::new(wake),
            guard,
            risky: false,
            local,
            server: Server::default(),
            held: Held::default(),
            cards: None,
            odd: Vec::new(),
            shown: None,
            page: Page::List,
            draft: Draft::default(),
            clash: None,
            import: None,
            delete_file: None,
            joining: None,
            joins: Vec::new(),
            pair: None,
            letting: None,
            asked_to_join: false,
            accounts: Vec::new(),
            window: false,
            tab: 0,
            site: String::new(),
            card: CardBox::default(),
            browse: None,
            fill: None,
            output: None,
            staged: None,
            typed: Zeroizing::default(),
            search: String::new(),
            note,
            then: None,
            busy: false,
            sent: HashMap::new(),
            waits: Vec::new(),
            done: mpsc::channel(),
            copied: None,
            looked: Instant::now(),
            seen: 0,
            tried: false,
        }
    }

    /// After every connection to the server.
    pub fn connected(&mut self) {
        self.sent.clear();
        self.ask_news();
    }

    fn ask_news(&self) {
        (self.send)(json!({"op": "vault", "vault": self.server.vault, "since": self.server.rev}));
    }

    /// A command waits for the person: the app opens the vault panel.
    pub fn asking(&self) -> bool {
        self.fill.as_ref().is_some_and(|f| matches!(f.kind, Wanted::Command { .. }))
    }

    /// A page waits for a password or a code: the box in the chat shows it.
    pub fn boxed(&self) -> Option<(String, String)> {
        let f = self.fill.as_ref().filter(|f| !matches!(f.kind, Wanted::Command { .. }))?;
        Some((f.thread.clone(), format!("{}{}", if matches!(f.kind, Wanted::Code) { "Needs a code: " } else { "Needs a sign-in: " }, if f.want.is_empty() { &f.address } else { &f.want })))
    }

    /// Another device of the person wants to come in, and this one can do it.
    pub fn knocks(&self) -> usize {
        if self.local.is_some() { self.joins.len() } else { 0 }
    }

    /// The panel shows, or could show, something secret: keep the window out of screenshots.
    pub fn sensitive(&self) -> bool {
        self.cards.is_some() || self.joining.is_some() || self.output.is_some() || matches!(self.page, Page::WriteDown { .. } | Page::AddDevice { .. } | Page::Edit)
    }

    pub fn lock(&mut self) {
        *self.held.lock().unwrap_or_else(|e| e.into_inner()) = None;
        (self.cards, self.shown, self.import, self.clash, self.output) = (None, None, None, None, None);
        self.draft = Draft::default();
        self.typed.zeroize();
        if !matches!(self.page, Page::WriteDown { .. }) {
            self.page = Page::List; // a recovery code that nobody wrote down yet must not get lost
        }
    }

    /// The panel was closed: nothing stays open, and an open request counts as declined.
    pub fn leave(&mut self) {
        self.lock();
        self.stop_letting();
        if self.asking() && self.fill.as_ref().is_some_and(|f| !f.going) && !self.busy {
            self.answer_fill("declined", None);
        }
    }

    /// Before the app ends, and when the person signs out.
    pub fn close(&mut self) {
        self.lock();
        if let Some((_, number)) = self.copied.take() {
            system::clear_clipboard(number);
        }
        self.answer_fill("declined", None);
    }

    fn each_time(&self) -> bool {
        self.risky || self.local.as_ref().is_none_or(|l| l.each_time)
    }

    fn held_key(&self) -> Option<Key> {
        let mut held = self.held.lock().unwrap_or_else(|e| e.into_inner());
        if held.as_ref().is_some_and(|(_, until)| *until < Instant::now()) {
            *held = None;
        }
        held.as_ref().and_then(|(k, _)| k.clone())
    }

    fn background(&self, work: impl FnOnce() -> Done + Send + 'static) {
        let (done, wake) = (self.done.0.clone(), self.wake.clone());
        std::thread::spawn(move || {
            let _ = done.send(work());
            wake();
        });
    }

    /// Does something that needs the key, after a check unless the vault is open for 5 minutes.
    fn with_key(&mut self, then: Then) {
        if self.busy {
            return;
        }
        self.note.clear();
        if !self.each_time()
            && let Some(key) = self.held_key()
        {
            return self.go(then, key);
        }
        let Some(local) = self.local.clone() else { return };
        (self.then, self.busy) = (Some(then), true);
        let guard = self.guard.clone();
        self.background(move || Done::Key(unlock(&*guard, &local)));
    }

    /// Call often, also while the window is hidden. Ask for the next call within a second while `true`.
    pub fn tick(&mut self) -> bool {
        while let Ok(done) = self.done.1.try_recv() {
            self.finished(done);
        }
        while self.waits.first().is_some_and(|(at, _)| at.elapsed() > Duration::from_secs(12)) {
            if self.sent.remove(&self.waits.remove(0).1).is_some() {
                self.note = "Your PC did not answer, so nothing was saved yet. Try again when Onyx is connected.".into();
            }
        }
        if self.looked.elapsed() > Duration::from_millis(900) {
            self.looked = Instant::now();
            if self.sensitive() && system::screen_locked() {
                self.lock();
            }
        }
        // the list closes with the key; with a check for each use it closes 5 minutes after the last one
        let each_time = self.each_time();
        let over = {
            let mut held = self.held.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((key, _)) = held.as_mut().filter(|_| each_time) {
                *key = None; // a Full PC chat has started
            }
            held.as_ref().is_none_or(|(_, until)| *until < Instant::now())
        };
        if self.cards.is_some() && over {
            self.lock();
        }
        if let Some((at, number)) = self.copied
            && at.elapsed() > CLIPBOARD_FOR
        {
            system::clear_clipboard(number);
            self.copied = None;
        }
        if !self.busy && self.fill.as_ref().is_some_and(|f| f.until < Instant::now()) {
            self.answer_fill("declined", None);
        }
        if self.joining.as_ref().is_some_and(|j| j.until < Instant::now()) {
            self.stop_joining();
            self.note = "That took too long. Start again.".into();
        }
        if self.letting.as_ref().is_some_and(|l| l.until < Instant::now()) {
            self.stop_letting();
        }
        self.sensitive() || self.joining.is_some() || self.letting.is_some() || self.copied.is_some() || self.fill.is_some()
    }

    fn finished(&mut self, done: Done) {
        match done {
            Done::Key(key) => {
                self.busy = false;
                match (key, self.then.take()) {
                    (Ok(key), Some(then)) => self.go(then, key),
                    (Err(e), then) => {
                        self.note = e;
                        if matches!(then, Some(Then::Fill(_))) && self.asking() {
                            self.answer_fill("declined", None);
                        }
                    }
                    _ => {}
                }
            }
            Done::Enrolled(Err(e)) => (self.busy, self.note) = (false, e),
            Done::Enrolled(Ok((local, key, Some(code), _))) => {
                self.busy = false;
                let salt = seal_with_code(&key, &code, &[&local.vault, "recovery"]);
                let recovery = json!({"salt": salt.0, "sealed": salt.1});
                let message = json!({"op": "vaultCreate", "vault": local.vault, "recovery": recovery, "device": self.me(&local.device), "items": []});
                self.stage(message, Local { recovery, ..local }, Items::new(), code);
            }
            Done::Enrolled(Ok((mut local, _, None, join))) => {
                self.busy = false;
                self.stop_joining();
                local.recovery = self.server.recovery.clone();
                let mut message = json!({"op": "vaultJoined", "vault": local.vault, "device": self.me(&local.device)});
                if let Some(join) = join {
                    message["join"] = join.into();
                }
                if self.local.as_ref().is_some_and(|l| l.vault != local.vault) {
                    let _ = std::fs::copy(&self.file, self.file.with_extension("old.json"));
                }
                self.note = local.save(&self.file).err().unwrap_or_else(|| "This PC is now part of the vault. Your passwords are here too.".into());
                self.local = Some(local);
                self.post(message, Sent::Other(""));
            }
            Done::Staged(staged) => {
                self.busy = false;
                match staged {
                    Ok(all) => {
                        let (message, local, items, code) = *all;
                        self.stage(message, local, items, code);
                    }
                    Err(e) => self.note = e,
                }
            }
            Done::Ran(Ok((code, output))) => {
                (self.busy, self.output) = (false, Some(output));
                self.answer_fill("done", Some(code));
            }
            Done::Ran(Err(e)) => {
                (self.busy, self.note) = (false, e);
                self.answer_fill("failed", None);
            }
            Done::Picked(path, Ok((rows, empty))) => {
                self.busy = false;
                self.with_key(Then::Plan(path, rows, empty));
            }
            Done::Picked(_, Err(e)) => (self.busy, self.note) = (false, e),
        }
    }

    fn me(&self, id: &str) -> Value {
        json!({"id": id, "name": self.computer, "system": "windows"})
    }

    fn post(&mut self, mut message: Value, sent: Sent) {
        let req = new_id();
        message["req"] = req.clone().into();
        self.waits.push((Instant::now(), req.clone()));
        self.sent.insert(req, sent);
        (self.send)(message);
    }

    /// A new vault or key is sent only after the person has written down its recovery code.
    fn stage(&mut self, message: Value, local: Local, items: Items, code: Zeroizing<String>) {
        self.staged = Some((message, Sent::Whole(Box::new((local, items)))));
        self.page = Page::WriteDown { code, sure: false };
    }

    /// The server's entry, or this device's copy while the server has none of this vault.
    fn item(&self, id: &str) -> Option<&Sealed> {
        let local = self.local.as_ref()?;
        if self.server.vault == local.vault { self.server.items.get(id) } else { local.items.get(id) }
    }

    /// Everything here has the key only for this one call.
    fn go(&mut self, then: Then, key: Key) {
        let Some(vault) = self.local.as_ref().map(|l| l.vault.clone()) else { return };
        let until = Instant::now() + OPEN_FOR;
        self.refresh(&key);
        let keep = (!self.each_time()).then(|| key.clone());
        *self.held.lock().unwrap_or_else(|e| e.into_inner()) = Some((keep, until));
        let secret_of = |v: &Self, id: &str| v.item(id).and_then(|i| i.secret(&key, &vault, id));
        const GONE: &str = "This entry could not be opened.";
        match then {
            Then::List => {}
            Then::Show(id) => match secret_of(self, &id) {
                Some(secret) => self.shown = Some((id, secret)),
                None => self.note = GONE.into(),
            },
            Then::Copy(id) => match secret_of(self, &id) {
                Some(secret) => match system::copy_secret(&secret.secret) {
                    Some(number) => (self.copied, self.note) = (Some((Instant::now(), number)), "Copied. The clipboard is cleared in 30 seconds.".into()),
                    None => self.note = "The clipboard is in use. Try again.".into(),
                },
                None => self.note = GONE.into(),
            },
            Then::Edit(id) => match (secret_of(self, &id), self.cards.as_ref().and_then(|c| c.get(&id)).cloned()) {
                (Some(secret), Some(card)) => (self.draft, self.page) = (Draft { sites: card.sites.join("\n"), id: Some(id), card, secret }, Page::Edit),
                _ => self.note = GONE.into(),
            },
            Then::Save(draft) => {
                let id = draft.id.clone().unwrap_or_else(new_id);
                self.put(&key, &vault, vec![(id, draft.card.clone(), draft.secret.clone())], Some(draft), None);
            }
            Then::Delete(id) => self.put(&key, &vault, vec![(id, Card { deleted: true, ..Default::default() }, Secret::default())], None, None),
            Then::Plan(path, rows, empty) => {
                let known: Vec<(String, Card)> = self.cards.iter().flatten().map(|(i, c)| (i.clone(), c.clone())).collect();
                let rows = rows.into_iter().map(|row| {
                    let twins = known.iter().filter(|(_, c)| c.user == row.card.user && if row.card.sites.is_empty() { c.name == row.card.name } else { c.sites.iter().any(|s| row.card.sites.contains(s)) });
                    let mut fate = Fate::New;
                    for (id, _) in twins {
                        if secret_of(self, id).is_some_and(|s| s.secret == row.secret.secret) {
                            fate = Fate::Same;
                            break;
                        }
                        fate = Fate::Changes(id.clone());
                    }
                    (row, fate)
                });
                self.import = Some(Import { path, rows: rows.collect(), empty, change: false });
                self.page = Page::Import;
            }
            Then::Import => {
                let Some(import) = self.import.take() else { return };
                let cards = self.cards.clone().unwrap_or_default();
                let entries: Vec<_> = import.rows.into_iter().filter_map(|(row, fate)| match fate {
                    Fate::New => Some((new_id(), row.card.clone(), row.secret.clone())),
                    Fate::Changes(id) if import.change => {
                        let mut secret = secret_of(self, &id)?; // notes and codes that are there already stay
                        secret.secret = row.secret.secret.clone();
                        Some((id.clone(), cards.get(&id)?.clone(), secret))
                    }
                    _ => None,
                }).collect();
                self.put(&key, &vault, entries, None, Some(import.path));
            }
            Then::Admit { join, code } => {
                let (salt, sealed) = seal_with_code(&key, &code, &[&vault, "join", &join]);
                self.joins.retain(|j| j.0 != join);
                self.page = Page::More;
                self.post(json!({"op": "vaultAdmit", "vault": vault, "join": join, "salt": salt, "sealed": sealed}), Sent::Other("Sent. The other device finishes by itself if the code was right."));
            }
            Then::LetIn => {
                let Some(now) = &self.letting else { return };
                let salt = random::<16>();
                let Some(pair_key) = now.pair.key(&salt).filter(|_| now.pair.vault == vault) else { return };
                let join = now.pair.join.clone();
                let sealed = seal(&pair_key, &key[..], &[&vault, "pair", &join]);
                self.stop_letting();
                self.post(json!({"op": "vaultAdmit", "vault": vault, "join": join, "salt": to64(&salt), "sealed": sealed}), Sent::Other("Done. Press \"The number is the same\" on the other device too."));
            }
            Then::Choose => self.card.open = matches!(self.page, Page::List),
            Then::Keep { place, user, secret } => {
                let old = self.cards.iter().flatten().find(|(_, c)| c.user == user && c.sites.contains(&place)).map(|(i, c)| (i.clone(), c.clone()));
                let mut kept = match &old {
                    Some((id, _)) => secret_of(self, id).unwrap_or_default(),
                    None => Secret::default(),
                };
                kept.secret = secret.to_string();
                let name = place.split("://").last().unwrap_or(&place).to_owned();
                let (id, card) = old.unwrap_or_else(|| (new_id(), Card { kind: "login".into(), name, sites: vec![place], user, deleted: false }));
                self.put(&key, &vault, vec![(id, card, kept)], None, None);
                self.card.open = true;
                if self.fill.is_none() {
                    self.end_box();
                }
            }
            Then::Recovery => {
                let code = new_code(7);
                let (salt, sealed) = seal_with_code(&key, &code, &[&vault, "recovery"]);
                let recovery = json!({"salt": salt, "sealed": sealed});
                self.staged = Some((json!({"op": "vaultRecovery", "vault": vault, "rev": self.server.rev, "recovery": recovery}), Sent::Recovery(recovery)));
                self.page = Page::WriteDown { code, sure: false };
            }
            Then::Rotate => self.rotate(&key, &vault),
            Then::Restore => self.restore(&key, &vault),
            Then::Fill(id) => self.fill_in(&id, secret_of(self, &id)),
        }
    }

    /// Checks the seals of everything the server has, and keeps what is good as this device's own copy.
    fn refresh(&mut self, key: &Key) {
        let Some(local) = &mut self.local else { return };
        if self.server.vault != local.vault {
            // offline, or another vault on the server: the own copy still works
            self.cards = Some(local.items.iter().filter_map(|(id, i)| Some((id.clone(), i.card(key, &local.vault, id)?))).filter(|(_, c)| !c.deleted).collect());
            return;
        }
        let (mut cards, mut odd, mut changed) = (BTreeMap::new(), Vec::new(), false);
        for (id, item) in &self.server.items {
            let known = local.items.get(id);
            let genuine = item.card(key, &local.vault, id).filter(|_| known.is_none_or(|k| k.version <= item.version));
            // the secret's seal is checked too, but only when it is new
            match genuine.filter(|_| known == Some(item) || item.secret(key, &local.vault, id).is_some()) {
                Some(card) => {
                    if known != Some(item) {
                        local.items.insert(id.clone(), item.clone());
                        changed = true;
                    }
                    if !card.deleted {
                        cards.insert(id.clone(), card);
                    }
                }
                None => odd.push(id.clone()),
            }
        }
        odd.extend(local.items.keys().filter(|id| !self.server.items.contains_key(*id)).cloned());
        if changed && let Err(e) = local.save(&self.file) {
            self.note = e;
        }
        (self.cards, self.odd) = (Some(cards), odd);
    }

    fn put(&mut self, key: &Key, vault: &str, entries: Vec<(String, Card, Secret)>, draft: Option<Draft>, import: Option<PathBuf>) {
        if entries.is_empty() {
            return self.note = "Nothing to save.".into();
        }
        let (mut items, mut bases) = (Items::new(), HashMap::new());
        for (id, card, secret) in &entries {
            let base = self.server.items.get(id).map_or(0, |i| i.version);
            let seen = self.local.as_ref().and_then(|l| l.items.get(id)).map_or(0, |i| i.version);
            items.insert(id.clone(), Sealed::new(key, vault, id, base.max(seen) + 1, card, secret));
            bases.insert(id.clone(), base);
        }
        let cards = entries.into_iter().map(|(id, card, _)| (id, card)).collect();
        self.post_items(vault, items, cards, bases, draft, import);
    }

    fn post_items(&mut self, vault: &str, items: Items, cards: Vec<(String, Card)>, bases: HashMap<String, u64>, draft: Option<Draft>, import: Option<PathBuf>) {
        let list: Vec<Value> = items.iter().map(|(id, i)| i.message(id, bases.get(id).copied().unwrap_or(0))).collect();
        self.post(json!({"op": "vaultPut", "vault": vault, "items": list}), Sent::Items { items, cards, draft, import });
        self.note = "Saving...".into();
    }

    /// Everything again under a new vault key.
    fn rotate(&mut self, old: &Key, vault: &str) {
        if self.server.vault != vault {
            return self.note = "This needs a connection to your PC.".into();
        }
        if !self.odd.is_empty() {
            return self.note = "Restore the damaged entries first.".into();
        }
        let (key, new, code) = (Zeroizing::new(random::<32>()), new_id(), new_code(7));
        let mut items = Items::new();
        for (id, card) in self.cards.iter().flatten() {
            let Some(secret) = self.server.items.get(id).and_then(|i| i.secret(old, vault, id)) else {
                return self.note = "An entry could not be opened, so nothing was changed.".into();
            };
            items.insert(id.clone(), Sealed::new(&key, &new, id, 1, card, &secret));
        }
        let Some(local) = &self.local else { return };
        let (guard, device, each_time) = (self.guard.clone(), local.device.clone(), local.each_time);
        let mut message = json!({"op": "vaultReplace", "old": vault, "rev": self.server.rev, "vault": new, "device": self.me(&device)});
        self.busy = true;
        self.background(move || {
            let staged = enroll(&*guard, &key, &new, &device, false).map(|mut local| {
                // the same Windows Hello key, a new challenge
                let (salt, sealed) = seal_with_code(&key, &code, &[&new, "recovery"]);
                (local.recovery, local.each_time) = (json!({"salt": salt, "sealed": sealed}), each_time);
                message["recovery"] = local.recovery.clone();
                message["items"] = items.iter().map(|(id, i)| i.message(id, 0)).collect();
                Box::new((message, local, items, code))
            });
            Done::Staged(staged)
        });
    }

    /// Puts this device's good copies back over missing, older or damaged entries.
    fn restore(&mut self, key: &Key, vault: &str) {
        let Some(local) = &self.local else { return };
        let (mut items, mut bases, mut cards) = (Items::new(), HashMap::new(), Vec::new());
        for id in &self.odd {
            let base = self.server.items.get(id).map_or(0, |i| i.version);
            if let Some(good) = local.items.get(id)
                && let (Some(card), Some(secret)) = (good.card(key, vault, id), good.secret(key, vault, id))
            {
                items.insert(id.clone(), Sealed::new(key, vault, id, base.max(good.version) + 1, &card, &secret));
                bases.insert(id.clone(), base);
                cards.push((id.clone(), card));
            }
        }
        if items.is_empty() {
            return self.note = "This PC has no good copy. Try it on another device.".into();
        }
        self.post_items(vault, items, cards, bases, None, None);
    }

    /// The server has no vault, or a different one, but this device has a copy: sent back as it is, still sealed.
    fn put_back(&mut self) {
        let Some(local) = &self.local else { return };
        let items: Vec<Value> = local.items.iter().map(|(id, i)| i.message(id, 0)).collect();
        let message = json!({"op": "vaultCreate", "vault": local.vault, "recovery": local.recovery, "device": self.me(&local.device), "items": items});
        self.post(message, Sent::Other("The vault is back on the PC's server."));
    }

    // Messages from the server

    /// True when the message was for the vault.
    pub fn receive(&mut self, m: &Value) -> bool {
        let req = m["req"].as_str().unwrap_or_default();
        match m["type"].as_str().unwrap_or_default() {
            "vault" => self.news(m),
            "vaultChanged" => self.ask_news(),
            "vaultSaved" => {
                let rev = m["rev"].as_u64().unwrap_or(0);
                if let Some(sent) = self.sent.remove(req) {
                    self.saved(sent, rev);
                }
            }
            "vaultConflict" => {
                let theirs = read_items(&m["items"]);
                match self.sent.remove(req) {
                    Some(Sent::Items { draft: Some(draft), .. }) => self.clash = Some(draft),
                    Some(_) => self.note = "Another device changed this just now. Try again.".into(),
                    None => {}
                }
                self.server.items.extend(theirs);
                self.ask_news();
            }
            "vaultFailed" => {
                if matches!(self.sent.remove(req), Some(Sent::Whole(_))) {
                    self.page = Page::List;
                }
                self.note = text(&m["message"]);
            }
            "vaultJoinAsk" => {
                let join = text(&m["join"]);
                self.joins.retain(|j| j.0 != join);
                self.joins.truncate(4);
                self.joins.push((join, text(&m["name"]).chars().take(80).collect(), text(&m["promise"])));
            }
            "vaultAdmitted" => self.admitted(m),
            "vaultPair" => self.paired(m),
            "vaultPairOpen" => self.opened(m),
            "signins" => {
                self.window = m["window"] == true;
                self.accounts = m["accounts"].as_array().into_iter().flatten().map(|a| Account { id: text(&a["id"]), name: text(&a["name"]), url: text(&a["url"]), state: text(&a["state"]) }).collect();
            }
            "vaultAsk" => self.asked(m),
            "vaultRisk" => self.risky = m["computers"].as_array().is_some_and(|c| c.iter().any(|c| c == "pc")),
            "vaultAskGone" => {
                if self.fill.as_ref().is_some_and(|f| Some(f.ask.as_str()) == m["ask"].as_str()) && !(self.busy && self.asking()) {
                    let going = self.fill.take().is_some_and(|f| f.going);
                    self.end_box();
                    self.note = match m["result"].as_str() {
                        Some("done") => "Filled in.".into(),
                        Some("failed") if going => "It was not filled in. The page may have changed.".into(),
                        _ => String::new(),
                    };
                }
            }
            _ => return false,
        }
        true
    }

    fn news(&mut self, m: &Value) {
        let whole = m["since"].as_u64().unwrap_or(0) == 0;
        let items = read_items(&m["items"]);
        let s = &mut self.server;
        if whole {
            s.items = items;
        } else {
            s.items.extend(items);
        }
        (s.asked, s.exists, s.vault, s.rev, s.recovery) = (true, m["exists"] == true, text(&m["vault"]), m["rev"].as_u64().unwrap_or(0), m["recovery"].clone());
        s.devices = m["devices"].as_array().map(|a| a.iter().map(|d| (text(&d["id"]), text(&d["name"]), text(&d["system"]))).collect()).unwrap_or_default();
        if let Some(local) = &mut self.local
            && self.server.vault == local.vault
            && self.server.recovery != local.recovery
        {
            if !local.recovery.is_null() {
                self.note = "The recovery code was changed on another device. If that was not you, make a new one.".into();
            }
            local.recovery = self.server.recovery.clone();
            let _ = local.save(&self.file);
        }
        // names of new entries show at once while the vault is open
        if self.cards.is_some()
            && !self.each_time()
            && let Some(key) = self.held_key()
        {
            self.refresh(&key);
        }
    }

    fn saved(&mut self, sent: Sent, rev: u64) {
        match sent {
            Sent::Items { items, cards, draft, import } => {
                // a gap in `rev` means that another device was in between; its change is asked for
                if rev == self.server.rev + 1 {
                    self.server.rev = rev;
                } else {
                    self.ask_news();
                }
                self.server.items.extend(items.clone());
                self.odd.retain(|id| !items.contains_key(id));
                if let Some(local) = &mut self.local {
                    local.items.extend(items);
                    if let Err(e) = local.save(&self.file) {
                        self.note = e;
                    }
                }
                if draft.is_some() {
                    self.draft = Draft::default();
                }
                (self.shown, self.page) = (None, Page::List);
                let count = cards.len();
                if let Some(list) = &mut self.cards {
                    for (id, card) in cards {
                        if card.deleted { list.remove(&id) } else { list.insert(id, card) };
                    }
                }
                self.note = if count > 1 { format!("Saved {count} entries. All your devices with this vault have them now.") } else { "Saved.".into() };
                if import.is_some() {
                    self.delete_file = import;
                }
            }
            Sent::Whole(whole) => {
                let (mut local, items) = *whole;
                local.items = items.clone();
                self.note = local.save(&self.file).err().unwrap_or_else(|| "The vault is ready.".into());
                (self.server.exists, self.server.vault, self.server.rev, self.server.recovery, self.server.items) = (true, local.vault.clone(), rev, local.recovery.clone(), items);
                self.local = Some(local);
                self.page = Page::List;
                self.lock();
                self.ask_news();
            }
            Sent::Recovery(recovery) => {
                if let Some(local) = &mut self.local {
                    local.recovery = recovery.clone();
                    let _ = local.save(&self.file);
                }
                (self.server.recovery, self.server.rev, self.note) = (recovery, rev, "The new recovery code is valid. The old one no longer works.".into());
            }
            Sent::Other(words) => {
                if !words.is_empty() {
                    self.note = words.into();
                }
                self.ask_news();
            }
        }
    }

    // Setting up

    fn create(&mut self) {
        self.enroll_in_background(None, |_| Some((Zeroizing::new(random::<32>()), new_id())), Some(new_code(7)), "");
    }

    /// Finds the key (this may take a moment), then seals it for this PC behind Windows Hello.
    fn enroll_in_background(&mut self, join: Option<String>, find: impl FnOnce(()) -> Option<(Key, String)> + Send + 'static, code: Option<Zeroizing<String>>, wrong: &'static str) {
        if self.busy {
            return;
        }
        self.busy = true;
        self.note.clear();
        let device = self.local.as_ref().map(|l| l.device.clone()).filter(|d| !d.is_empty()).unwrap_or_else(new_id);
        let guard = self.guard.clone();
        self.background(move || {
            Done::Enrolled(find(()).ok_or_else(|| wrong.to_string()).and_then(|(key, vault)| Ok((enroll(&*guard, &key, &vault, &device, true)?, key, code, join))))
        });
    }

    fn recover(&mut self) {
        let (code, vault) = (std::mem::take(&mut self.typed), self.server.vault.clone());
        let (salt, sealed) = (text(&self.server.recovery["salt"]), text(&self.server.recovery["sealed"]));
        let find = move |_| Some((open_with_code(&code, &salt, &sealed, &[&vault, "recovery"])?, vault));
        self.enroll_in_background(None, find, None, "This recovery code is not right.");
    }

    fn join(&mut self) {
        let joining = Joining { join: new_id(), code: new_code(4), until: Instant::now() + Duration::from_secs(600) };
        let pair = Pair::new(joining.join.clone());
        (self.send)(json!({"op": "vaultJoin", "join": joining.join, "name": self.computer, "system": "windows", "promise": promise(&pair.join, &pair.public, &pair.nonce)}));
        (self.joining, self.pair) = (Some(joining), Some(pair));
    }

    fn stop_joining(&mut self) {
        (self.joining, self.pair) = (None, None);
    }

    /// The new device: the other one has answered, so both know each other's key now.
    fn paired(&mut self, m: &Value) {
        let Some(pair) = self.pair.as_mut().filter(|p| p.private.is_some() && Some(p.join.as_str()) == m["join"].as_str()) else { return };
        let Some(key) = m["key"].as_str().and_then(from64).filter(|k| k.len() == 32) else { return };
        if !pair.meet(&key) {
            return;
        }
        pair.vault = text(&m["vault"]);
        pair.number = pair_number(&pair.join, &pair.vault, &key, &pair.public, &pair.nonce);
        (self.send)(json!({"op": "vaultPairOpen", "join": pair.join, "key": to64(&pair.public), "nonce": to64(&pair.nonce)}));
    }

    /// Only after the person said that both numbers are the same does this device take the key it was sent.
    fn finish_pair(&mut self) {
        let Some(pair) = self.pair.as_ref().filter(|p| p.agreed) else { return };
        let Some((salt, sealed)) = pair.letter.clone() else { return };
        let (join, vault) = (pair.join.clone(), pair.vault.clone());
        let Some(key) = from64(&salt).and_then(|s| pair.key(&s)) else { return };
        let id = join.clone();
        self.enroll_in_background(Some(join), move |_| Some((open_key(&key, &sealed, &[&vault, "pair", &id])?, vault)), None, "The two devices did not agree. Start again.");
    }

    /// The device that has the vault: starts letting the new one in.
    fn let_in(&mut self, join: String, name: String, promised: String) {
        let Some(vault) = self.local.as_ref().map(|l| l.vault.clone()) else { return };
        if promised.is_empty() {
            self.page = Page::AddDevice { join, code: Zeroizing::default() }; // an older Onyx there
            return;
        }
        let mut pair = Pair::new(join);
        pair.vault = vault;
        (self.send)(json!({"op": "vaultPair", "vault": pair.vault, "join": pair.join, "key": to64(&pair.public)}));
        self.letting = Some(Letting { name, promise: promised, pair, until: Instant::now() + Duration::from_secs(600) });
        self.page = Page::Letting;
    }

    fn opened(&mut self, m: &Value) {
        let Some(now) = self.letting.as_mut().filter(|l| l.pair.private.is_some() && Some(l.pair.join.as_str()) == m["join"].as_str()) else { return };
        let get = |k: &str| m[k].as_str().and_then(from64).filter(|b| b.len() == 32);
        let (Some(key), Some(nonce)) = (get("key"), get("nonce")) else { return };
        if promise(&now.pair.join, &key, &nonce) != now.promise || !now.pair.meet(&key) {
            self.stop_letting();
            self.note = "Something between the two devices changed the messages. It was not added.".into();
            return;
        }
        now.pair.number = pair_number(&now.pair.join, &now.pair.vault, &now.pair.public, &key, &nonce);
    }

    fn stop_letting(&mut self) {
        if let Some(l) = self.letting.take() {
            self.joins.retain(|j| j.0 != l.pair.join);
        }
        if matches!(self.page, Page::Letting) {
            self.page = Page::List;
        }
    }

    fn admitted(&mut self, m: &Value) {
        let Some(j) = self.joining.as_ref().filter(|j| Some(j.join.as_str()) == m["join"].as_str()) else { return };
        if let Some(pair) = self.pair.as_mut().filter(|p| p.shared.is_some()) {
            // a wrong letter changes nothing: the right one can still come
            let (salt, sealed) = (text(&m["salt"]), text(&m["sealed"]));
            if from64(&salt).and_then(|s| pair.key(&s)).and_then(|k| open_key(&k, &sealed, &[&pair.vault, "pair", &pair.join])).is_some() {
                pair.letter = Some((salt, sealed));
                self.finish_pair();
            }
            return;
        }
        let (code, join, vault, salt, sealed) = (j.code.clone(), j.join.clone(), text(&m["vault"]), text(&m["salt"]), text(&m["sealed"]));
        let id = join.clone();
        let find = move |_| Some((open_with_code(&code, &salt, &sealed, &[&vault, "join", &id])?, vault));
        self.enroll_in_background(Some(join), find, None, "The code was typed wrongly on the other device. Type it there again.");
    }

    // Filling in

    fn asked(&mut self, m: &Value) {
        let ask = text(&m["ask"]);
        let kind = if m["kind"] == "command" {
            let (command, variable) = (text(&m["command"]), text(&m["variable"]));
            if self.local.is_none() || self.fill.is_some() || self.busy || !honest(&command) || !good_name(&variable) {
                return (self.send)(json!({"op": "vaultFilled", "ask": ask, "result": "failed"}));
            }
            Wanted::Command { command, variable }
        } else {
            if self.fill.is_some() {
                return; // another device may answer
            }
            self.card = CardBox { keep: true, ..Default::default() };
            self.note.clear();
            if m["kind"] == "code" { Wanted::Code } else { Wanted::Page(origin(m["address"].as_str().unwrap_or_default())) }
        };
        self.output = None;
        self.fill = Some(Fill { ask, want: text(&m["want"]), chat: text(&m["chat"]), thread: text(&m["threadId"]), address: text(&m["address"]), kind, until: Instant::now() + Duration::from_secs(290), going: false });
    }

    /// Only these words go back, never a reason that could carry something secret.
    fn answer_fill(&mut self, result: &str, code: Option<i32>) {
        if let Some(fill) = self.fill.take() {
            (self.send)(json!({"op": "vaultFilled", "ask": fill.ask, "result": result, "code": code}));
            if !matches!(fill.kind, Wanted::Command { .. }) {
                self.end_box();
            }
        }
    }

    /// Nothing typed stays, and a list that was opened only for the box closes.
    fn end_box(&mut self) {
        if std::mem::take(&mut self.card).open {
            self.lock();
        }
    }

    fn fill_in(&mut self, id: &str, secret: Option<Secret>) {
        let (Some(fill), Some(card), Some(secret)) = (self.fill.clone(), self.cards.as_ref().and_then(|c| c.get(id)).cloned(), secret) else {
            self.note = "This entry could not be opened.".into();
            return self.answer_fill("failed", None);
        };
        match fill.kind {
            // the PC's server puts it into the page, if that still has exactly this address
            Wanted::Page(Some(place)) if card.sites.contains(&place) => {
                (self.send)(json!({"op": "vaultFill", "ask": fill.ask, "origin": place, "user": card.user, "secret": secret.secret}));
                if let Some(fill) = &mut self.fill {
                    fill.going = true;
                }
            }
            Wanted::Command { command, variable } => {
                self.busy = true;
                self.background(move || Done::Ran(system::run(&command, &variable, &secret.secret)));
            }
            Wanted::Page(_) | Wanted::Code => self.answer_fill("failed", None),
        }
    }

    // The panel

    /// Draws the vault. True when the person wants to close it.
    pub fn ui(&mut self, ui: &mut Ui, accent: Color32) -> bool {
        let mut shut = false;
        let frame = ui.ctx().cumulative_frame_nr();
        if self.seen + 2 < frame {
            self.tried = false;
        }
        self.seen = frame;
        ui.horizontal(|ui| {
            ui.label(RichText::new("Passwords").size(19.).strong());
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                shut = ui.button("Close").clicked();
                if self.cards.is_some() && ui.button("Lock").clicked() {
                    self.lock();
                }
                if self.cards.is_some() && matches!(self.page, Page::List) && ui.button("More").clicked() {
                    self.page = Page::More;
                }
            });
        });
        if self.risky {
            ui.colored_label(Color32::from_rgb(0xFF, 0xB0, 0x40), "A Full PC chat is running on this computer. Its commands could read what you show, copy or fill in here. Wait until it is done, or use your phone.");
        }
        if !self.note.is_empty() {
            ui.label(self.note.clone());
        }
        if self.busy {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Waiting for Windows Hello. Confirm only what you started here yourself.");
            });
        }
        ui.add_space(6.);
        let height = (ui.ctx().content_rect().height() - 220.).max(160.);
        egui::ScrollArea::vertical().max_height(height).min_scrolled_height(height).auto_shrink([false, true]).show(ui, |ui| {
            ui.add_enabled_ui(!self.busy, |ui| self.body(ui, accent));
        });
        shut
    }

    /// Asks for Windows Hello by itself, once each time the page is opened. After a "no" it waits for the button.
    fn locked(&mut self, ui: &mut Ui, accent: Color32) {
        ui.vertical_centered(|ui| {
            ui.add_space(38.);
            let size = egui::vec2(92., 92.);
            let r = ui.add(egui::Button::new(RichText::new("\u{E72E}").font(crate::look::icon_font(34.)).color(Color32::BLACK)).fill(accent).corner_radius(24).min_size(size));
            r.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Unlock"));
            ui.add_space(12.);
            ui.label(RichText::new(if self.busy { "Waiting for Windows Hello" } else { "Unlock with Windows Hello" }).size(15.));
            ui.add_space(38.);
            // what a chat asks for is never opened without a click
            let first = !std::mem::replace(&mut self.tried, true) && self.fill.is_none();
            if !self.busy && (first || r.on_hover_cursor(egui::CursorIcon::PointingHand).clicked()) {
                self.with_key(Then::List);
            }
        });
    }

    fn body(&mut self, ui: &mut Ui, accent: Color32) {
        let main = |words: &str| egui::Button::new(RichText::new(words).color(Color32::BLACK)).fill(accent);
        if let Some(path) = self.delete_file.clone() {
            ui.label(format!("{} still holds every password in plain text.", path.display()));
            if ["onedrive", "icloud", "dropbox", "google drive"].iter().any(|n| path.to_string_lossy().to_lowercase().contains(n)) {
                ui.label("It lies in a folder that is copied to the internet. Empty the online recycle bin there as well.");
            }
            ui.horizontal(|ui| {
                if ui.add(main("Delete the file for good")).clicked() {
                    self.note = match std::fs::remove_file(&path) {
                        Ok(()) => "The file is deleted.".into(),
                        Err(_) => "The file could not be deleted. Delete it yourself.".into(),
                    };
                    self.delete_file = None;
                }
                if ui.button("Keep it").clicked() {
                    self.delete_file = None;
                }
            });
            return;
        }
        if let Page::WriteDown { code, sure } = &mut self.page {
            ui.label("Your recovery code. Write it on paper and keep it away from this PC. It is the only way in if you lose all your devices, and it is not shown again.");
            ui.label(RichText::new(code.as_str()).monospace().size(19.));
            ui.checkbox(sure, "I have written it down");
            let ready = *sure;
            ui.horizontal(|ui| {
                if ui.add_enabled(ready, main("Continue")).clicked()
                    && let Some((message, sent)) = self.staged.take()
                {
                    self.page = Page::List;
                    self.post(message, sent);
                }
                if ui.button("Cancel").clicked() {
                    (self.staged, self.page) = (None, Page::List);
                }
            });
            return;
        }
        if self.joining.is_some() {
            return self.waiting(ui, accent);
        }
        if !matches!(self.page, Page::Edit | Page::Letting) && !self.asking() {
            let before = self.tab;
            ui.horizontal(|ui| {
                for (n, words) in [(0, "Passwords"), (1, "Sign-ins")] {
                    let on = self.tab == n;
                    let (fill, color) = if on { (crate::look::RAISED2, crate::look::TEXT) } else { (Color32::TRANSPARENT, crate::look::DIM) };
                    if crate::look::button(ui, words, fill, color, None).clicked() {
                        self.tab = n;
                    }
                }
            });
            ui.add_space(8.);
            if self.tab != before && self.tab == 1 {
                (self.send)(json!({"op": "signins"}));
            }
            if self.tab == 1 {
                return self.sign_ins(ui, accent);
            }
        }
        let Some(local) = &self.local else { return self.welcome(ui, accent) };
        if self.asking() {
            return self.fill_page(ui, accent);
        }
        if let Some(output) = &self.output {
            ui.label("The command is done. The chat got only its exit code, not this output:");
            ui.add(egui::Label::new(RichText::new(output).monospace()).wrap());
            if ui.button("Done").clicked() {
                self.output = None;
            }
            return;
        }
        if self.server.asked && self.server.vault != local.vault {
            ui.label(if self.server.exists {
                "The PC's server has a different vault than this device. If you changed the key on another device, add this PC again. If not, somebody replaced it."
            } else {
                "The vault is missing on the PC's server. This device has a sealed copy."
            });
            let mut again = false;
            ui.horizontal(|ui| {
                if !self.server.exists && ui.add(main("Put it back")).clicked() {
                    self.put_back();
                }
                again = self.server.exists && ui.button("Add this PC again").clicked();
            });
            if again {
                self.join();
            }
        }
        if let Some(draft) = self.clash.clone() {
            ui.label(format!("\"{}\" was changed on another device while you edited it.", draft.card.name));
            ui.horizontal(|ui| {
                if ui.add(main("Keep mine")).clicked() {
                    self.clash = None;
                    self.with_key(Then::Save(draft));
                }
                if ui.button("Keep theirs").clicked() {
                    (self.clash, self.page) = (None, Page::List);
                }
            });
            return;
        }
        if matches!(self.page, Page::Letting) {
            return self.letting_page(ui, accent);
        }
        if let Some((join, name, promised)) = self.joins.first().cloned() {
            ui.label(RichText::new(format!("\"{name}\" wants your passwords")).size(15.).strong());
            ui.label("Only if you have just opened Passwords on that device.");
            ui.horizontal(|ui| {
                if ui.add(main("Let it in")).clicked() {
                    self.let_in(join.clone(), name, promised);
                }
                if ui.button("Not mine").clicked() {
                    self.joins.retain(|j| j.0 != join);
                }
            });
            ui.add_space(12.);
            if matches!(self.page, Page::Letting) {
                return;
            }
        }
        if self.cards.is_none() && !matches!(self.page, Page::Edit) {
            return self.locked(ui, accent);
        }
        match std::mem::replace(&mut self.page, Page::List) {
            Page::List => self.list(ui, accent),
            Page::Entry(id) => self.entry(ui, id, accent),
            Page::Edit => self.edit(ui, accent),
            Page::Import => self.import_page(ui, accent),
            Page::More => self.more(ui),
            Page::AddDevice { join, mut code } => {
                ui.label("Type the code that the new device shows:");
                ui.add(egui::TextEdit::singleline(&mut *code).desired_width(260.));
                let (mut go, mut back) = (false, false);
                ui.horizontal(|ui| {
                    go = ui.add_enabled(plain_code(&code).len() == 16, main("Add it")).clicked();
                    back = ui.button("Back").clicked();
                });
                self.page = if back { Page::More } else { Page::AddDevice { join: join.clone(), code: code.clone() } };
                if go {
                    self.with_key(Then::Admit { join, code });
                }
            }
            page @ (Page::WriteDown { .. } | Page::Letting) => self.page = page,
        }
    }

    /// This PC is new here and waits for a device that has the vault.
    fn waiting(&mut self, ui: &mut Ui, accent: Color32) {
        let main = |words: &str| egui::Button::new(RichText::new(words).color(Color32::BLACK)).fill(accent);
        if let Some(number) = self.pair.as_ref().map(|p| p.number.clone()).filter(|n| !n.is_empty()) {
            ui.label("Your other device shows a number as well. Continue only if both are the same.");
            ui.vertical_centered(|ui| ui.label(RichText::new(number).size(40.).strong()));
            if self.pair.as_ref().is_some_and(|p| p.agreed) {
                ui.label("Confirm it on the other device too.");
            } else if ui.add(main("The number is the same")).clicked() {
                if let Some(p) = &mut self.pair {
                    p.agreed = true;
                }
                self.finish_pair();
            }
            if ui.button("It is different").clicked() {
                self.stop_joining();
            }
            return;
        }
        ui.horizontal(|ui| {
            ui.spinner();
            ui.label("Open Onyx on a device that has your passwords and press \"Let it in\".");
        });
        ui.add_space(6.);
        let code = self.joining.as_ref().map(|j| j.code.clone()).unwrap_or_default();
        ui.collapsing("Use a code instead", |ui| {
            ui.label(RichText::new(code.as_str()).monospace().size(20.));
            ui.label("On the other device: Passwords, More, \"Type a code\".");
        });
        let mut recover = false;
        ui.collapsing("Use the recovery code", |ui| {
            ui.add(egui::TextEdit::singleline(&mut *self.typed).password(true).desired_width(360.));
            recover = ui.add_enabled(plain_code(&self.typed).len() == 28, egui::Button::new("Use it")).clicked();
        });
        if recover {
            self.stop_joining();
            self.recover();
        }
        if ui.button("Cancel").clicked() {
            self.stop_joining();
        }
    }

    fn letting_page(&mut self, ui: &mut Ui, accent: Color32) {
        let Some(now) = &self.letting else { return self.page = Page::List };
        let (name, number) = (now.name.clone(), now.pair.number.clone());
        if number.is_empty() {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label(format!("Waiting for \"{name}\"..."));
            });
        } else {
            ui.label(format!("\"{name}\" shows a number as well. Continue only if both are the same."));
            ui.vertical_centered(|ui| ui.label(RichText::new(&number).size(40.).strong()));
            if ui.add(egui::Button::new(RichText::new("The number is the same").color(Color32::BLACK)).fill(accent)).clicked() {
                self.with_key(Then::LetIn);
            }
        }
        if ui.button(if number.is_empty() { "Cancel" } else { "It is different" }).clicked() {
            self.stop_letting();
        }
    }

    /// Accounts the AI's browser stays signed in to. Apart from the passwords, and no check is needed to see them.
    fn sign_ins(&mut self, ui: &mut Ui, accent: Color32) {
        if self.window {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("A sign-in window is open on the PC. Close it when you are done.");
            });
        }
        let rank = |a: &Account| match a.state.as_str() {
            "again" => 0,
            "in" => 1,
            _ => 2,
        };
        self.accounts.sort_by_key(rank);
        let mut message = None;
        for a in &self.accounts {
            ui.horizontal(|ui| {
                ui.set_min_height(34.);
                ui.label(RichText::new(&a.name).size(15.));
                let (words, color) = match a.state.as_str() {
                    "in" => ("Signed in", crate::look::DIM),
                    "again" => ("Sign in again", Color32::from_rgb(0xFF, 0xB0, 0x40)),
                    _ => ("Not signed in", crate::look::DIM),
                };
                ui.label(RichText::new(words).size(12.5).color(color));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if a.state == "in" {
                        if ui.button("Sign out").clicked() {
                            message = Some(json!({"op": "signout", "id": a.id}));
                        }
                        return;
                    }
                    ui.add_enabled_ui(!self.window, |ui| {
                        ui.menu_button("Sign in", |ui| {
                            if ui.button("In a window on the PC").clicked() {
                                message = Some(json!({"op": "signin", "id": a.id}));
                                ui.close();
                            }
                            if ui.button("Here, in the chat's browser").clicked() {
                                self.browse = Some((None, Some(a.url.clone())));
                                ui.close();
                            }
                        });
                    });
                });
            });
        }
        if self.accounts.is_empty() {
            ui.label("Connecting to your PC...");
        }
        ui.add_space(8.);
        ui.label("Another website");
        ui.horizontal(|ui| {
            ui.add(egui::TextEdit::singleline(&mut self.site).hint_text("https://").desired_width(300.));
            if ui.add_enabled(self.site.contains('.') && !self.window, egui::Button::new(RichText::new("Sign in").color(Color32::BLACK)).fill(accent)).clicked() {
                message = Some(json!({"op": "signin", "url": std::mem::take(&mut self.site)}));
            }
        });
        ui.add_space(8.);
        ui.label(RichText::new("Onyx's browser on your PC stays signed in to these. No password is saved for them. Google only lets you sign in in the window on the PC.").size(12.5).color(crate::look::DIM));
        if let Some(message) = message {
            (self.send)(message);
        }
    }

    /// The private box in the chat: a password, a code, or signing in yourself. What is typed goes from here into the page, never into the chat.
    pub fn chat_box(&mut self, ui: &mut Ui, accent: Color32) {
        use crate::look::*;
        let Some(fill) = self.fill.clone() else { return };
        let is_code = matches!(fill.kind, Wanted::Code);
        fn field<'a>(text: &'a mut String, hint: &str) -> egui::TextEdit<'a> {
            egui::TextEdit::singleline(text).hint_text(RichText::new(hint).color(DIM)).font(font(14.)).background_color(MAIN).margin(egui::vec2(12., 9.))
        }
        ui.horizontal(|ui| {
            ui.label(RichText::new(if is_code { "Code needed" } else { "Sign in" }).font(bold(15.)));
            if fill.going || self.busy {
                ui.spinner();
            }
        });
        if !fill.want.is_empty() {
            ui.add(egui::Label::new(&fill.want).wrap());
        }
        ui.label(RichText::new(&fill.address).font(mono(13.5)));
        let mut answer = None;
        ui.add_enabled_ui(!fill.going && !self.busy, |ui| {
            let wide = ui.available_width();
            match &fill.kind {
                Wanted::Code => {
                    ui.horizontal(|ui| {
                        let r = ui.add(field(&mut self.card.code, "Code").desired_width(wide - 92.));
                        let enter = r.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
                        if (button(ui, "Send", accent, Color32::BLACK, Some(84.)).clicked() || enter) && self.card.code.trim().len() >= 3 {
                            (self.send)(json!({"op": "vaultCode", "ask": fill.ask, "code": std::mem::take(&mut self.card.code)}));
                        }
                    });
                }
                Wanted::Page(None) => {
                    ui.colored_label(Color32::from_rgb(0xFF, 0xB0, 0x40), "This page is not on a secure address, so nothing is filled in there.");
                }
                Wanted::Page(Some(place)) => {
                    let member = self.local.as_ref().is_some_and(|l| !self.server.asked || l.vault == self.server.vault);
                    if member && !self.card.typing {
                        let fitting: Option<Vec<(String, String)>> = self.cards.as_ref().map(|c| {
                            c.iter().filter(|(_, c)| c.sites.contains(place)).map(|(i, c)| (i.clone(), if c.user.is_empty() { c.name.clone() } else { c.user.clone() })).collect()
                        });
                        let none = fitting.as_ref().is_some_and(Vec::is_empty);
                        match fitting {
                            None => {
                                if button(ui, "Use a saved password", accent, Color32::BLACK, Some(wide)).clicked() {
                                    self.with_key(Then::Choose);
                                }
                            }
                            Some(list) => {
                                if none {
                                    ui.label(RichText::new("Nothing is saved for this address yet.").color(DIM));
                                }
                                for (id, words) in list {
                                    if button(ui, &words, accent, Color32::BLACK, Some(wide)).clicked() {
                                        self.with_key(Then::Fill(id));
                                    }
                                }
                            }
                        }
                        if button(ui, "Type a password", if none { accent } else { RAISED2 }, if none { Color32::BLACK } else { TEXT }, Some(wide)).clicked() {
                            self.card.typing = true;
                        }
                    } else {
                        ui.add(field(&mut self.card.user, "E-mail or user name").desired_width(wide));
                        let r = ui.add(field(&mut *self.card.secret, "Password").password(true).desired_width(wide));
                        let enter = r.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
                        if member {
                            ui.checkbox(&mut self.card.keep, "Save it for all my devices");
                        }
                        if (button(ui, "Fill in", accent, Color32::BLACK, Some(wide)).clicked() || enter) && !self.card.secret.is_empty() {
                            let (user, secret) = (std::mem::take(&mut self.card.user), std::mem::take(&mut self.card.secret));
                            self.typed_in(place.clone(), user, secret, member && self.card.keep);
                        }
                    }
                }
                Wanted::Command { .. } => {}
            }
        });
        if !self.note.is_empty() {
            ui.label(RichText::new(&self.note).size(12.5).color(DIM));
        }
        ui.horizontal(|ui| {
            if !is_code && !fill.going {
                ui.menu_button("Sign in myself", |ui| {
                    if ui.button("In a window on the PC (Google and others)").clicked() {
                        answer = Some("window");
                        ui.close();
                    }
                    if ui.button("Here, in the chat's browser").clicked() {
                        answer = Some("self");
                        ui.close();
                    }
                });
            }
            if ui.button("Decline").clicked() {
                answer = Some("declined");
            }
            ui.label(RichText::new("Only for this page. The AI does not see it.").size(12.).color(DIM));
        });
        if let Some(answer) = answer {
            self.answer_fill(answer, None);
            if answer == "self" {
                self.browse = Some((Some(fill.thread), None));
            }
        }
    }

    /// Typed just now. The same way as a saved one: once, for this page only.
    fn typed_in(&mut self, place: String, user: String, secret: Zeroizing<String>, keep: bool) {
        let Some(fill) = &mut self.fill else { return };
        (self.send)(json!({"op": "vaultFill", "ask": fill.ask, "origin": place, "user": user, "secret": secret.as_str()}));
        fill.going = true;
        if keep {
            self.with_key(Then::Keep { place, user, secret });
        }
    }

    fn welcome(&mut self, ui: &mut Ui, accent: Color32) {
        if !self.server.asked {
            ui.label("Connecting to your PC...");
            return;
        }
        if !self.server.exists {
            ui.label("Your passwords, sign-in tokens and API keys, sealed on your PC and opened only with Windows Hello, Face ID or Touch ID. The AI never sees them.");
            if ui.add(egui::Button::new(RichText::new("Create the vault").color(Color32::BLACK)).fill(accent)).clicked() {
                self.create();
            }
            return;
        }
        ui.label("Your passwords are already on another device. It lets this one in.");
        let first = !std::mem::replace(&mut self.asked_to_join, true); // asks by itself, once
        if ui.add(egui::Button::new(RichText::new("Add this PC").color(Color32::BLACK)).fill(accent)).clicked() || first {
            self.join();
        }
    }

    fn list(&mut self, ui: &mut Ui, accent: Color32) {
        if !self.odd.is_empty() {
            ui.colored_label(Color32::from_rgb(0xFF, 0xB0, 0x40), format!("{} entries on the PC's server are missing, older than before or damaged.", self.odd.len()));
            if ui.button("Put my copies back").clicked() {
                self.with_key(Then::Restore);
            }
        }
        ui.horizontal(|ui| {
            ui.add(egui::TextEdit::singleline(&mut self.search).hint_text("Search").desired_width(260.));
            if ui.add(egui::Button::new(RichText::new("New").color(Color32::BLACK)).fill(accent)).clicked() {
                self.draft = Draft { card: Card { kind: "login".into(), ..Default::default() }, ..Default::default() };
                self.page = Page::Edit;
            }
        });
        let words = self.search.to_lowercase();
        let mut cards: Vec<(&String, &Card)> = self.cards.iter().flatten().filter(|(_, c)| fits(c, &words)).collect();
        cards.sort_by_key(|(_, c)| c.name.to_lowercase());
        if cards.is_empty() {
            ui.label(if words.is_empty() { "Nothing saved yet." } else { "Nothing found." });
        }
        let none = self.cards.as_ref().is_some_and(|c| c.values().all(|c| c.deleted));
        let mut chosen = None;
        for (id, card) in cards {
            let line = if card.user.is_empty() { card.name.clone() } else { format!("{}    {}", card.name, card.user) };
            if ui.add(egui::Button::new(line).frame(false).truncate()).clicked() {
                chosen = Some(id.clone());
            }
        }
        if let Some(id) = chosen {
            (self.shown, self.page) = (None, Page::Entry(id));
        }
        if none {
            ui.add_space(12.);
            self.bring(ui);
        }
    }

    fn entry(&mut self, ui: &mut Ui, id: String, accent: Color32) {
        let Some(card) = self.cards.as_ref().and_then(|c| c.get(&id)).cloned() else { return };
        self.page = Page::Entry(id.clone());
        ui.label(RichText::new(&card.name).size(17.).strong());
        for site in &card.sites {
            ui.label(site);
        }
        if !card.user.is_empty() {
            ui.label(&card.user);
        }
        let shown = self.shown.as_ref().filter(|s| s.0 == id).map(|s| &s.1);
        match shown {
            Some(s) => {
                ui.label(RichText::new(&s.secret).monospace().size(16.));
                if !s.notes.is_empty() {
                    ui.label(&s.notes);
                }
            }
            None => {
                ui.label("\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}");
            }
        }
        let visible = shown.is_some();
        ui.horizontal(|ui| {
            if ui.add(egui::Button::new(RichText::new("Copy").color(Color32::BLACK)).fill(accent)).clicked() {
                self.with_key(Then::Copy(id.clone()));
            }
            if ui.button(if visible { "Hide" } else { "Show" }).clicked() {
                if visible {
                    self.shown = None;
                } else {
                    self.with_key(Then::Show(id.clone()));
                }
            }
            if ui.button("Edit").clicked() {
                self.with_key(Then::Edit(id.clone()));
            }
            ui.menu_button(egui::RichText::new("Delete").color(crate::look::WARN), |ui| {
                ui.label("It disappears from all your devices and cannot be brought back.");
                if ui.button(egui::RichText::new("Delete it").color(crate::look::WARN)).clicked() {
                    self.with_key(Then::Delete(id.clone()));
                    ui.close();
                }
            });
            if ui.button("Back").clicked() {
                (self.shown, self.page) = (None, Page::List);
            }
        });
    }

    fn edit(&mut self, ui: &mut Ui, accent: Color32) {
        self.page = Page::Edit;
        let d = &mut self.draft;
        ui.horizontal(|ui| {
            for (kind, words) in [("login", "Password"), ("token", "Sign-in token"), ("key", "API key"), ("note", "Note")] {
                ui.selectable_value(&mut d.card.kind, kind.to_owned(), words);
            }
        });
        let field = |ui: &mut Ui, words: &str, value: &mut String, hidden: bool| {
            ui.label(words);
            ui.add(egui::TextEdit::singleline(value).password(hidden).desired_width(f32::INFINITY));
        };
        field(ui, "Name", &mut d.card.name, false);
        field(ui, "User name", &mut d.card.user, false);
        field(ui, "Secret", &mut d.secret.secret, true);
        ui.label("Addresses, one per line. It is filled in only on exactly these.");
        ui.add(egui::TextEdit::multiline(&mut d.sites).desired_rows(2).desired_width(f32::INFINITY));
        ui.label("Notes");
        ui.add(egui::TextEdit::multiline(&mut d.secret.notes).desired_rows(2).desired_width(f32::INFINITY));
        let (mut save, mut back) = (false, false);
        ui.horizontal(|ui| {
            save = ui.add_enabled(!d.card.name.trim().is_empty(), egui::Button::new(RichText::new("Save").color(Color32::BLACK)).fill(accent)).clicked();
            back = ui.button("Cancel").clicked();
        });
        if save {
            let lines: Vec<&str> = d.sites.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
            let sites: Vec<String> = lines.iter().filter_map(|l| origin(l)).collect();
            if sites.len() != lines.len() {
                self.note = "An address is not right. Use addresses that begin with https://".into();
            } else {
                d.card.sites = sites;
                let draft = d.clone();
                self.with_key(Then::Save(draft));
            }
        }
        if back {
            (self.draft, self.page) = (Draft::default(), Page::List);
        }
    }

    fn more(&mut self, ui: &mut Ui) {
        self.page = Page::More;
        if ui.button("Back").clicked() {
            return self.page = Page::List;
        }
        ui.add_space(8.);
        let mut each = self.each_time();
        ui.add_enabled_ui(!self.risky, |ui| {
            let before = each;
            ui.radio_value(&mut each, true, "Windows Hello for each use");
            ui.radio_value(&mut each, false, "Stay open for 5 minutes");
            if each != before
                && let Some(local) = &mut self.local
            {
                local.each_time = each;
                if let Err(e) = local.save(&self.file) {
                    self.note = e;
                }
                self.lock();
            }
        });
        ui.add_space(8.);
        self.bring(ui);
        ui.add_space(8.);
        ui.label("Devices");
        let mine = self.local.as_ref().map(|l| l.device.clone()).unwrap_or_default();
        for (id, name, system) in self.server.devices.clone() {
            ui.horizontal(|ui| {
                ui.label(format!("{name} ({system}){}", if id == mine { ", this PC" } else { "" }));
                if id != mine && ui.button(egui::RichText::new("Remove").color(crate::look::WARN)).clicked() {
                    let vault = self.server.vault.clone();
                    self.post(json!({"op": "vaultForget", "vault": vault, "device": id}), Sent::Other("Removed from the list. If that device was lost, change the key as well."));
                }
            });
        }
        if self.joins.is_empty() {
            ui.label("All of them have the same passwords. To add one, open Passwords on it. It then asks here.");
        }
        for (join, name, _) in self.joins.clone() {
            if ui.button(format!("Type a code for \"{name}\"")).clicked() {
                self.page = Page::AddDevice { join, code: Zeroizing::default() };
            }
        }
        ui.add_space(8.);
        if ui.button("New recovery code").clicked() {
            self.with_key(Then::Recovery);
        }
        ui.menu_button("Change the key", |ui| {
            ui.label("For a lost device. All other devices have to be added again, and you get a new recovery code.");
            if ui.button("Change it").clicked() {
                self.with_key(Then::Rotate);
                ui.close();
            }
        });
    }

    /// Browsers and Apple let no app read their passwords. The person exports them, and the file is read here.
    fn bring(&mut self, ui: &mut Ui) {
        ui.label(RichText::new("Bring in your passwords").font(crate::look::bold(15.)));
        for (from, how) in [
            ("Chrome", "Menu, Passwords and autofill, Google Password Manager, Settings, Download file"),
            ("Edge", "Menu, Settings, Passwords, the three dots, Export passwords"),
            ("Firefox", "Menu, Passwords, the three dots, Export passwords"),
            ("iPhone and Mac", "easiest in Onyx on that device. The passwords then show up here too"),
        ] {
            ui.add(egui::Label::new(RichText::new(format!("{from}:  {how}.")).size(12.5).color(crate::look::DIM)).wrap());
        }
        if ui.button("Choose the exported file").clicked() {
            self.pick();
        }
    }

    fn pick(&mut self) {
        self.busy = true;
        self.background(|| match rfd::FileDialog::new().add_filter("Password export", &["csv", "zip"]).pick_file() {
            None => Done::Picked(PathBuf::new(), Err(String::new())),
            Some(path) => {
                let rows = match std::fs::metadata(&path) {
                    Ok(m) if m.len() > if path.extension().is_some_and(|e| e.eq_ignore_ascii_case("zip")) { 200 << 20 } else { TABLE as u64 } => Err("This file is too large for a password export.".into()),
                    _ => std::fs::read(&path).map_err(|_| "The file could not be read.".to_string()).and_then(|d| read_export(&Zeroizing::new(d))),
                };
                Done::Picked(path, rows)
            }
        });
    }

    fn import_page(&mut self, ui: &mut Ui, accent: Color32) {
        self.page = Page::Import;
        let Some(import) = &mut self.import else { return self.page = Page::List };
        let count = |f: fn(&Fate) -> bool| import.rows.iter().filter(|r| f(&r.1)).count();
        let (new, same, other) = (count(|f| *f == Fate::New), count(|f| *f == Fate::Same), count(|f| matches!(f, Fate::Changes(_))));
        ui.label(format!("{new} new, {same} already here, {other} with a different password, {} without a password.", import.empty));
        if other > 0 {
            ui.checkbox(&mut import.change, "Replace the different passwords with those from the file");
        }
        let (mut go, mut back) = (false, false);
        ui.horizontal(|ui| {
            go = ui.add_enabled(new > 0 || other > 0 && import.change, egui::Button::new(RichText::new("Import").color(Color32::BLACK)).fill(accent)).clicked();
            back = ui.button("Cancel").clicked();
        });
        for (row, fate) in &import.rows {
            let words = match fate {
                Fate::New => "new",
                Fate::Same => "already here",
                Fate::Changes(_) => "different password",
            };
            ui.label(format!("{}    {}    {words}", row.card.name, row.card.user));
        }
        if back {
            (self.import, self.page) = (None, Page::List);
        } else if go {
            self.with_key(Then::Import);
        }
    }

    fn fill_page(&mut self, ui: &mut Ui, accent: Color32) {
        let Some(fill) = self.fill.clone() else { return };
        ui.label(format!("The chat asks for: {}", fill.want));
        if !fill.chat.is_empty() {
            ui.label(format!("Chat: {}", fill.chat));
        }
        let place = match &fill.kind {
            Wanted::Page(_) | Wanted::Code => None::<Option<String>>, // the box in the chat does that
            Wanted::Command { command, variable } => {
                ui.label(format!("Run this command once, with the secret in {variable}. It has all your rights on this PC. The chat does not get its output."));
                ui.add(egui::Label::new(RichText::new(command).monospace()).wrap());
                Some(None)
            }
        };
        ui.add_space(6.);
        if fill.going {
            ui.spinner();
            return;
        }
        if ui.button("Decline").clicked() {
            return self.answer_fill("declined", None);
        }
        let Some(place) = place else { return };
        let Some(cards) = &self.cards else {
            return self.locked(ui, accent);
        };
        let words = self.search.to_lowercase();
        let list: Vec<(String, String)> = cards
            .iter()
            .filter(|(_, c)| place.as_ref().map_or_else(|| fits(c, &words), |p| c.sites.contains(p)))
            .map(|(id, c)| (id.clone(), format!("Use {}    {}", c.name, c.user)))
            .collect();
        if place.is_none() {
            ui.add(egui::TextEdit::singleline(&mut self.search).hint_text("Search"));
        } else if list.is_empty() {
            ui.label("Nothing is saved for exactly this address.");
        }
        for (id, words) in list {
            if ui.button(words).clicked() {
                self.with_key(Then::Fill(id));
            }
        }
    }
}

/// Nothing in the command may be invisible to the person who approves it.
fn honest(command: &str) -> bool {
    let hidden = |c: char| c.is_control() && c != '\n' && c != '\t' || matches!(c, '\u{AD}' | '\u{200B}'..='\u{200F}' | '\u{2028}'..='\u{202E}' | '\u{2060}'..='\u{206F}' | '\u{FEFF}' | '\u{E0000}'..='\u{E007F}');
    !command.trim().is_empty() && command.len() <= 16_000 && !command.contains(hidden)
}

/// A variable that Windows, shells and programs do not act on themselves. The server checks this too, but it is not trusted.
fn good_name(name: &str) -> bool {
    const TAKEN: [&str; 24] = ["PATH", "COMSPEC", "SYSTEM", "WIN", "TEMP", "TMP", "HOME", "USER", "APPDATA", "LOCALAPPDATA", "PROGRAM", "PSMODULE", "ONYX_", "CODEX_", "NODE_OPTIONS", "PYTHON", "LD_", "DYLD_", "GIT_", "RUST", "CARGO", "SHELL", "EDITOR", "PAGER"];
    name.len() <= 64
        && name.starts_with(|c: char| c.is_ascii_uppercase())
        && name.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'_')
        && !name.ends_with("_PROXY")
        && !TAKEN.iter().any(|t| name.starts_with(t))
}

fn fits(card: &Card, words: &str) -> bool {
    words.split_whitespace().all(|w| card.name.to_lowercase().contains(w) || card.user.to_lowercase().contains(w) || card.sites.iter().any(|s| s.contains(w)))
}

pub use system::{hide_from_capture, protect_process};

/// The Windows-only parts.
mod system {
    use super::*;
    use std::{io::Read, os::windows::process::CommandExt, process::Stdio};
    use windows::{
        Win32::{
            Foundation::{HANDLE, HWND, LocalFree, HLOCAL},
            Security::{Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1}, DACL_SECURITY_INFORMATION, PROTECTED_DACL_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR, SetKernelObjectSecurity},
            System::{
                DataExchange::{CloseClipboard, EmptyClipboard, GetClipboardSequenceNumber, OpenClipboard, RegisterClipboardFormatW, SetClipboardData},
                Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock},
                Power::{DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS, PowerRegisterSuspendResumeNotification},
                RemoteDesktop::{WTS_CURRENT_SESSION, WTSFreeMemory, WTSINFOEXW, WTSQuerySessionInformationW, WTSSessionInfoEx},
                Threading::GetCurrentProcess,
            },
            UI::WindowsAndMessaging::{DEVICE_NOTIFY_CALLBACK, PBT_APMSUSPEND, SetWindowDisplayAffinity, WDA_EXCLUDEFROMCAPTURE, WDA_NONE},
        },
        core::{HSTRING, PWSTR, w},
    };

    /// Other programs of the same user may see and end this one, but not read its memory. Call once at the start.
    pub fn protect_process() -> bool {
        unsafe {
            let mut rules = PSECURITY_DESCRIPTOR::default();
            // system: everything; the signed-in user: end, wait, ask for its name; the owner may read these rules, not change them
            if ConvertStringSecurityDescriptorToSecurityDescriptorW(w!("D:P(A;;0x1FFFFF;;;SY)(A;;0x101001;;;IU)(A;;0x20000;;;OW)"), SDDL_REVISION_1, &mut rules, None).is_err() {
                return false;
            }
            let done = SetKernelObjectSecurity(GetCurrentProcess(), DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, rules).is_ok();
            LocalFree(Some(HLOCAL(rules.0)));
            done
        }
    }

    /// Leaves the window out of screenshots, recordings and shared screens.
    pub fn hide_from_capture(hwnd: isize, hide: bool) -> bool {
        unsafe { SetWindowDisplayAffinity(HWND(hwnd as _), if hide { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE }).is_ok() }
    }

    /// Windows calls this before it sleeps, so the key is not in the memory that is kept or written to the disk.
    pub fn lock_before_sleep(held: &Held) {
        unsafe extern "system" fn sleeping(context: *const core::ffi::c_void, kind: u32, _: *const core::ffi::c_void) -> u32 {
            if kind == PBT_APMSUSPEND {
                let held = unsafe { &*(context as *const Mutex<Option<(Option<Key>, Instant)>>) };
                *held.lock().unwrap_or_else(|e| e.into_inner()) = None;
            }
            0
        }
        unsafe {
            // both live as long as the app
            let context = Arc::into_raw(held.clone()) as *mut core::ffi::c_void;
            let wanted = Box::leak(Box::new(DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS { Callback: Some(sleeping), Context: context }));
            let mut handle = std::ptr::null_mut();
            let _ = PowerRegisterSuspendResumeNotification(DEVICE_NOTIFY_CALLBACK, HANDLE(wanted as *mut _ as _), &mut handle);
        }
    }

    pub fn screen_locked() -> bool {
        unsafe {
            let (mut data, mut size) = (PWSTR::null(), 0);
            if WTSQuerySessionInformationW(None, WTS_CURRENT_SESSION, WTSSessionInfoEx, &mut data, &mut size).is_err() {
                return false;
            }
            let info = &*(data.0 as *const WTSINFOEXW);
            let locked = size as usize >= size_of::<WTSINFOEXW>() && info.Level == 1 && info.Data.WTSInfoExLevel1.SessionFlags == 0;
            WTSFreeMemory(data.0 as _);
            locked
        }
    }

    unsafe fn give(format: u32, data: &[u8]) -> bool {
        unsafe {
            let Ok(memory) = GlobalAlloc(GMEM_MOVEABLE, data.len()) else { return false };
            let place = GlobalLock(memory) as *mut u8;
            if place.is_null() {
                return false;
            }
            std::ptr::copy_nonoverlapping(data.as_ptr(), place, data.len());
            let _ = GlobalUnlock(memory);
            SetClipboardData(format, Some(HANDLE(memory.0))).is_ok() // from here on it belongs to Windows
        }
    }

    fn with_clipboard<T>(work: impl FnOnce() -> T) -> Option<T> {
        for _ in 0..20 {
            if unsafe { OpenClipboard(None) }.is_ok() {
                let out = work();
                let _ = unsafe { CloseClipboard() };
                return Some(out);
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        None
    }

    /// Copies without a trace in the clipboard history or the cloud. The number tells later whether it is still there.
    pub fn copy_secret(secret: &str) -> Option<u32> {
        let wide: Zeroizing<Vec<u8>> = Zeroizing::new(secret.encode_utf16().chain([0]).flat_map(u16::to_le_bytes).collect());
        let done = with_clipboard(|| unsafe {
            let quiet = ["ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"];
            EmptyClipboard().is_ok() && quiet.iter().all(|name| give(RegisterClipboardFormatW(&HSTRING::from(*name)), &0u32.to_le_bytes())) && give(13, &wide)
        })?;
        done.then(|| unsafe { GetClipboardSequenceNumber() })
    }

    pub fn clear_clipboard(number: u32) {
        if unsafe { GetClipboardSequenceNumber() } == number {
            with_clipboard(|| unsafe { EmptyClipboard().is_ok() });
        }
    }

    /// Runs one command that the person has just approved. The secret is only in its environment.
    pub fn run(command: &str, variable: &str, secret: &str) -> Answer<(i32, String)> {
        const NO_WINDOW: u32 = 0x0800_0000;
        let mut child = std::process::Command::new("powershell.exe")
            .args(["-NoProfile", "-NonInteractive", "-Command", command])
            .env(variable, secret)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .creation_flags(NO_WINDOW)
            .spawn()
            .map_err(|_| "The command could not be started.")?;
        let collect = |pipe: Option<Box<dyn Read + Send>>| {
            std::thread::spawn(move || {
                let mut out = Vec::new();
                if let Some(mut pipe) = pipe {
                    let _ = pipe.by_ref().take(200_000).read_to_end(&mut out);
                    let _ = std::io::copy(&mut pipe, &mut std::io::sink()); // so that a long output does not block it
                }
                String::from_utf8_lossy(&out).into_owned()
            })
        };
        let (out, err) = (collect(child.stdout.take().map(|p| Box::new(p) as _)), collect(child.stderr.take().map(|p| Box::new(p) as _)));
        let end = Instant::now() + Duration::from_secs(600);
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) if Instant::now() < end => std::thread::sleep(Duration::from_millis(50)),
                _ => {
                    let _ = child.kill();
                    return Err("The command took longer than 10 minutes and was stopped.".into());
                }
            }
        };
        let mut output = out.join().unwrap_or_default() + &err.join().unwrap_or_default();
        if secret.len() >= 4 {
            output = output.replace(secret, "[secret]");
        }
        Ok((status.code().unwrap_or(-1), output))
    }
}

#[cfg(test)]
#[path = "vault_test.rs"]
mod tests;
