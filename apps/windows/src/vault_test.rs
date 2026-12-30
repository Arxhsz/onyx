//! Made-up data only. Windows Hello is never called: `Stand` takes its place and exists only in tests.
use super::*;
use std::{
    cell::RefCell,
    collections::VecDeque,
    io::{BufRead, BufReader, Write},
    rc::Rc,
    sync::atomic::{AtomicBool, AtomicUsize, Ordering},
};

fn vectors() -> Value {
    serde_json::from_str(include_str!("../../vault-vectors.json")).unwrap()
}

struct Stand {
    device: [u8; 32],
    yes: AtomicBool,
    asked: AtomicUsize,
}

impl Stand {
    fn new() -> Arc<Self> {
        Arc::new(Stand { device: random(), yes: AtomicBool::new(true), asked: AtomicUsize::new(0) })
    }
}

impl Guard for Stand {
    fn create(&self, challenge: &[u8]) -> Answer<Key> {
        self.check(challenge)
    }
    fn check(&self, challenge: &[u8]) -> Answer<Key> {
        self.asked.fetch_add(1, Ordering::SeqCst);
        if self.yes.load(Ordering::SeqCst) { Ok(key_from_signature(&self.device, challenge)) } else { Err("cancelled".into()) }
    }
}

#[test]
fn agrees_with_the_python_vectors() {
    let v = vectors();
    let key: Key = Zeroizing::new(from64(v["key"].as_str().unwrap()).unwrap().try_into().unwrap());
    let (vault, entry, version) = (v["vault"].as_str().unwrap(), v["entry"].as_str().unwrap(), v["version"].as_u64().unwrap());
    let item = Sealed { version, card: text(&v["card"]["sealed"]), secret: text(&v["secret"]["sealed"]) };
    let card = item.card(&key, vault, entry).unwrap();
    assert_eq!((card.name.as_str(), card.user.as_str(), card.sites), ("Beispiel Größe 🫖", "mia@example.com", vec!["https://example.com".to_string()]));
    let secret = item.secret(&key, vault, entry).unwrap();
    assert!(secret.secret == v["secret"]["plain"]["secret"].as_str().unwrap() && secret.notes == "two\nlines");
    for (part, bind) in [("recovery", vec![vault, "recovery"]), ("joining", vec![vault, "join", v["join"].as_str().unwrap()])] {
        let p = &v[part];
        assert_eq!(*open_with_code(p["code"].as_str().unwrap(), p["salt"].as_str().unwrap(), p["sealed"].as_str().unwrap(), &bind).unwrap(), *key, "{part}");
        assert!(open_with_code("0000-0000-0000-0000", p["salt"].as_str().unwrap(), p["sealed"].as_str().unwrap(), &bind).is_none());
    }
    for pair in v["addresses"].as_array().unwrap() {
        assert_eq!(origin(pair[0].as_str().unwrap()).as_deref(), pair[1].as_str(), "{pair}");
    }
}

#[test]
fn pairing_agrees_with_the_vectors() {
    let v = vectors();
    let get = |k: &str| from64(v["pairing"][k].as_str().unwrap()).unwrap();
    let (join, vault) = (v["join"].as_str().unwrap(), v["vault"].as_str().unwrap());
    assert_eq!(promise(join, &get("new"), &get("nonce")), v["pairing"]["promise"].as_str().unwrap());
    assert_eq!(pair_number(join, vault, &get("old"), &get("new"), &get("nonce")), v["pairing"]["number"].as_str().unwrap());
    let key = pair_key(&get("shared"), &get("salt"), join, vault);
    assert_eq!(open_key(&key, v["pairing"]["sealed"].as_str().unwrap(), &[vault, "pair", join]).unwrap().to_vec(), from64(v["key"].as_str().unwrap()).unwrap());
}

#[test]
fn signature_must_be_the_steady_kind() {
    let h = &vectors()["hello"];
    let get = |k: &str| from64(h[k].as_str().unwrap()).unwrap();
    assert!(steady(&get("public"), &get("challenge"), &get("signature")).is_ok());
    assert!(steady(&get("public"), &get("challenge"), &get("pss")).is_err());
    assert_eq!(key_from_signature(&get("signature"), &get("challenge")).to_vec(), get("key"));
}

#[test]
fn nothing_can_be_moved_or_altered() {
    let (key, vault, a, b) = (Zeroizing::new(random::<32>()), new_id(), new_id(), new_id());
    let item = Sealed::new(&key, &vault, &a, 3, &Card { name: "x".into(), ..Default::default() }, &Secret { secret: "made-up".into(), notes: String::new(), otp: String::new() });
    assert!(item.card(&key, &vault, &a).is_some() && item.secret(&key, &vault, &a).is_some());
    assert!(item.card(&key, &vault, &b).is_none(), "another entry");
    assert!(item.card(&key, &new_id(), &a).is_none(), "another vault");
    assert!(Sealed { version: 4, ..item.clone() }.card(&key, &vault, &a).is_none(), "another version");
    assert!(Sealed { card: item.secret.clone(), ..item.clone() }.card(&key, &vault, &a).is_none(), "the other part");
    assert!(item.card(&Zeroizing::new(random::<32>()), &vault, &a).is_none(), "another key");
    let mut raw = from64(&item.secret).unwrap();
    raw[15] ^= 1;
    assert!(Sealed { secret: to64(&raw), ..item.clone() }.secret(&key, &vault, &a).is_none(), "one bit");
    assert!(open(&key, "AAAA", &[]).is_none() && open(&key, "not base64!", &[]).is_none());
}

#[test]
fn codes() {
    let (long, short) = (new_code(7), new_code(4));
    assert_eq!((long.len(), plain_code(&long).len(), plain_code(&short).len()), (34, 28, 16));
    assert_ne!(*long, *new_code(7));
    assert_eq!(*plain_code(" wxyz o1il-2345 6789 "), "WXYZ011123456789");
}

const CHROME: &str = "\u{FEFF}name,url,username,password,note\r\nShop,https://shop.example/login,mia,\"a,\"\"b\"\"\",\"line 1\nline 2\"\r\nApp,android://x@com.shop.example/,mia,pw2,\r\nEmpty,https://no.example,mia,,\r\nShop,https://shop.example/login,mia,\"a,\"\"b\"\"\",\r\n";

#[test]
fn reads_exports() {
    let (rows, empty) = read_csv(CHROME.as_bytes()).unwrap();
    assert_eq!((rows.len(), empty), (2, 1));
    assert_eq!((rows[0].card.sites[0].as_str(), rows[0].secret.secret.as_str(), rows[0].secret.notes.as_str()), ("https://shop.example", "a,\"b\"", "line 1\nline 2"));
    assert!(rows[1].card.sites.is_empty() && rows[1].secret.notes.contains("android://"));
    let apple = "Title,URL,Username,Password,Notes,OTPAuth\nBank (mia),https://bank.example/,mia,pä55,,otpauth://totp/x?secret=MADEUP\n";
    let (rows, _) = read_csv(apple.as_bytes()).unwrap();
    assert_eq!((rows[0].card.name.as_str(), rows[0].secret.secret.as_str(), rows[0].secret.otp.starts_with("otpauth://")), ("Bank (mia)", "pä55", true));
    let firefox = "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\",\"timeLastUsed\",\"timePasswordChanged\"\n\"https://mail.example\",\"mia\",\"pw\",,\"https://mail.example\",\"{1}\",\"1\",\"1\",\"1\"\n";
    assert_eq!(read_csv(firefox.as_bytes()).unwrap().0[0].card.name, "mail.example");
    for bad in ["", "a,b\n1,2\n"] {
        assert!(read_csv(bad.as_bytes()).is_err());
    }
    assert!(read_csv(&[0xFF, 0xFE, 0x41, 0x00]).is_err());
}

/// Two profiles and a history, as Safari's export has them. Made by Python's zipfile, one table packed and one not.
#[test]
fn reads_safari_zip() {
    let zip = include_bytes!("safari-test.zip");
    let (rows, empty) = read_export(zip).unwrap();
    assert_eq!((rows.len(), empty), (2, 1));
    assert_eq!((rows[0].card.name.as_str(), rows[0].secret.secret.as_str(), rows[1].secret.secret.as_str()), ("Shop", "made,up 1", "made-up 2"));
    assert_eq!(read_export(CHROME.as_bytes()).unwrap().0.len(), 2);
    for n in 4..zip.len() {
        _ = read_export(&zip[..n]); // a cut file gives an error, never a crash
        let mut bad = zip.to_vec();
        bad[n] ^= 0xFF;
        _ = read_export(&bad);
    }
}

#[test]
fn commands() {
    for good in ["SERVICE_KEY", "OPENAI_API_KEY", "A1"] {
        assert!(good_name(good));
    }
    for bad in ["PATH", "PATHEXT", "path", "1A", "", "A B", "A=B", "HTTPS_PROXY", "PSMODULEPATH", "ONYX_KEY"] {
        assert!(!good_name(bad), "{bad}");
    }
    assert!(honest("deploy.exe --now") && !honest("echo \u{202E}1") && !honest("a\rb") && !honest(" "));
    let (code, output) = system::run("Write-Output \"got $($env:SERVICE_KEY.Length)\"; Write-Output $env:SERVICE_KEY; exit 3", "SERVICE_KEY", "made-up-1234").unwrap();
    assert!(code == 3 && output.contains("got 12") && output.contains("[secret]") && !output.contains("made-up"), "{code} {output}");
}

#[test]
fn memory_is_closed_to_other_programs() {
    use windows::Win32::System::Threading::{GetCurrentProcessId, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_VM_READ};
    // the test program protects itself, and its own child tries to look in
    if let Ok(id) = std::env::var("VAULT_TEST_LOOK") {
        let id = id.parse().unwrap();
        let may = |right| unsafe { OpenProcess(right, false, id).is_ok() };
        println!("LOOK read={} name={}", may(PROCESS_VM_READ), may(PROCESS_QUERY_LIMITED_INFORMATION));
        return;
    }
    let look = || {
        let out = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["memory_is_closed_to_other_programs", "--nocapture"])
            .env("VAULT_TEST_LOOK", unsafe { GetCurrentProcessId() }.to_string())
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).into_owned()
    };
    assert!(look().contains("LOOK read=true name=true"));
    assert!(protect_process());
    assert!(look().contains("LOOK read=false name=true"));
}

// Whole runs against the real vault.py

type Mail = Rc<RefCell<VecDeque<(i64, Value)>>>;

struct World {
    child: std::process::Child,
    out: BufReader<std::process::ChildStdout>,
    mail: Mail,
    folder: PathBuf,
    said: Vec<Value>, // what the model's tools got
}

impl World {
    /// None when the bridge is not given: the plain tests then still run.
    fn new() -> Option<Self> {
        let (python, bridge, server) = (std::env::var("VAULT_PYTHON").ok()?, std::env::var("VAULT_BRIDGE").ok()?, std::env::var("VAULT_SERVER").ok()?);
        let mut child = std::process::Command::new(python).args(["-B", &bridge, &server]).stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).spawn().unwrap();
        let out = BufReader::new(child.stdout.take().unwrap());
        let folder = std::env::temp_dir().join(format!("vaulttest-{}", new_id()));
        std::fs::create_dir_all(&folder).unwrap();
        Some(World { child, out, mail: Mail::default(), folder, said: Vec::new() })
    }

    fn device(&self, n: i64, guard: Arc<Stand>) -> Vault {
        let (mail, folder) = (self.mail.clone(), self.folder.join(n.to_string()));
        std::fs::create_dir_all(&folder).unwrap();
        let mut v = Vault::with(folder, format!("Computer {n}"), move |m| mail.borrow_mut().push_back((n, m)), || {}, guard);
        v.connected();
        v
    }

    fn ask(&mut self, line: Value) -> Vec<(i64, Value)> {
        writeln!(self.child.stdin.as_mut().unwrap(), "{line}").unwrap();
        let mut got = Vec::new();
        loop {
            let mut line = String::new();
            assert!(self.out.read_line(&mut line).unwrap() > 0, "the server stopped");
            if line.trim().is_empty() {
                return got;
            }
            let v: Value = serde_json::from_str(&line).unwrap();
            got.push((v["phone"].as_i64().unwrap(), v["msg"].clone()));
        }
    }

    fn deliver(&mut self, got: Vec<(i64, Value)>, all: &mut [&mut Vault]) {
        for (n, m) in got {
            if n < 0 {
                // what follows the colon of a page's answer is advice for the model
                let short = m.as_str().filter(|s| !s.contains("exit code")).and_then(|s| s.split(':').next()).map(|s| json!(s));
                self.said.push(short.unwrap_or(m));
            } else if let Some(v) = all.get_mut(n as usize) {
                assert!(v.receive(&m));
            }
        }
    }

    /// Until every device has done its work and nothing is on its way.
    fn settle(&mut self, all: &mut [&mut Vault]) {
        for _ in 0..4000 {
            all.iter_mut().for_each(|v| {
                v.tick();
            });
            let next = self.mail.borrow_mut().pop_front();
            match next {
                Some((n, m)) => {
                    let got = self.ask(json!({"phone": n, "msg": m}));
                    self.deliver(got, all);
                }
                None if all.iter().all(|v| !v.busy) => return,
                None => std::thread::sleep(Duration::from_millis(5)),
            }
        }
        panic!("never settled");
    }

    fn file(&mut self) -> String {
        text(&self.ask(json!({"do": "file"})).pop().unwrap().1)
    }
}

impl Drop for World {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

fn written(v: &mut Vault) -> String {
    let Page::WriteDown { code, .. } = &v.page else { panic!("no code shown: {}", v.note) };
    let code = code.to_string();
    let (message, sent) = v.staged.take().unwrap();
    v.page = Page::List;
    v.post(message, sent);
    code
}

fn draft(name: &str, site: &str, secret: &str) -> Draft {
    let card = Card { kind: "login".into(), name: name.into(), sites: vec![site.into()], user: "mia".into(), deleted: false };
    Draft { id: None, card, secret: Secret { secret: secret.into(), notes: String::new(), otp: String::new() }, sites: String::new() }
}

fn names(v: &Vault) -> Vec<String> {
    let mut n: Vec<String> = v.cards.as_ref().expect("locked").values().map(|c| c.name.clone()).collect();
    n.sort();
    n
}

fn id_of(v: &Vault, name: &str) -> String {
    v.cards.as_ref().unwrap().iter().find(|(_, c)| c.name == name).unwrap().0.clone()
}

fn shown(v: &Vault) -> String {
    v.shown.as_ref().unwrap_or_else(|| panic!("nothing shown: {}", v.note)).1.secret.clone()
}

#[test]
fn three_computers_and_the_real_server() {
    let Some(mut w) = World::new() else { return eprintln!("SKIPPED: no bridge") };
    let (ga, gb) = (Stand::new(), Stand::new());
    let mut a = w.device(0, ga.clone());
    let mut b = w.device(1, gb.clone());
    macro_rules! settle {
        () => {
            w.settle(&mut [&mut a, &mut b])
        };
    }
    settle!();
    assert!(!a.server.exists && a.local.is_none());

    // a new vault counts only once its recovery code was written down
    a.create();
    settle!();
    assert!(!a.server.exists && a.sensitive());
    let recovery = written(&mut a);
    settle!();
    assert!(a.server.exists && b.server.exists && a.local.is_some(), "{}", a.note);

    a.with_key(Then::Save(draft("Tea shop", "https://tea.example", "made-up-tea")));
    settle!();
    a.with_key(Then::List);
    settle!();
    let file = w.file();
    let copy = std::fs::read_to_string(&a.file).unwrap();
    for word in ["Tea shop", "tea.example", "made-up", "\"mia\""] {
        assert!(!file.contains(word) && !copy.contains(word), "{word} is readable in a file");
    }

    // the second computer joins; a wrong code does nothing
    b.join();
    settle!();
    let join = a.joins[0].0.clone();
    a.with_key(Then::Admit { join: join.clone(), code: Zeroizing::new("0000000000000000".into()) });
    settle!();
    assert!(b.local.is_none() && b.joining.is_some() && b.note.contains("wrongly"));
    let code = b.joining.as_ref().unwrap().code.clone();
    a.with_key(Then::Admit { join, code });
    settle!();
    assert!(b.local.is_some() && b.joining.is_none() && a.server.devices.len() == 2, "{}", b.note);
    b.with_key(Then::List);
    settle!();
    assert_eq!(names(&b), ["Tea shop"]);

    // no check, no secret
    gb.yes.store(false, Ordering::SeqCst);
    let id = id_of(&b, "Tea shop");
    b.with_key(Then::Show(id.clone()));
    settle!();
    assert!(b.shown.is_none() && b.note == "cancelled");
    gb.yes.store(true, Ordering::SeqCst);

    // each use asks; within 5 minutes only when chosen, and never while a Full PC chat runs
    let count = |g: &Stand| g.asked.load(Ordering::SeqCst);
    let before = count(&gb);
    for _ in 0..2 {
        b.with_key(Then::Show(id.clone()));
        settle!();
    }
    assert!(shown(&b) == "made-up-tea" && count(&gb) == before + 2 && b.held_key().is_none());
    b.local.as_mut().unwrap().each_time = false;
    b.with_key(Then::List);
    settle!();
    let before = count(&gb);
    b.with_key(Then::Show(id.clone()));
    assert!(count(&gb) == before && b.held_key().is_some());
    b.risky = true;
    b.tick();
    assert!(b.held_key().is_none());
    b.risky = false;
    b.held.lock().unwrap().as_mut().unwrap().1 = Instant::now() - Duration::from_secs(1);
    b.tick();
    assert!(b.cards.is_none() && b.shown.is_none(), "5 minutes are over");

    // both change the same entry
    a.with_key(Then::Edit(id.clone()));
    b.with_key(Then::Edit(id.clone()));
    settle!();
    let (mut da, mut db) = (a.draft.clone(), b.draft.clone());
    da.secret.secret = "from-a".into();
    db.secret.secret = "from-b".into();
    a.with_key(Then::Save(da));
    b.with_key(Then::Save(db));
    while a.busy || b.busy {
        a.tick();
        b.tick();
    }
    settle!();
    let a_late = a.clash.is_some();
    assert!(a_late != b.clash.is_some(), "exactly one is told");
    let (late, first, mine) = if a_late { (&mut a, "from-b", "from-a") } else { (&mut b, "from-a", "from-b") };
    let kept = late.clash.take().unwrap();
    late.with_key(Then::Show(id.clone()));
    settle!();
    let late = if a_late { &mut a } else { &mut b };
    assert_eq!(shown(late), first);
    late.with_key(Then::Save(kept));
    settle!();
    for v in [&mut a, &mut b] {
        v.with_key(Then::Show(id.clone()));
    }
    settle!();
    assert_eq!((shown(&a).as_str(), shown(&b).as_str()), (mine, mine));

    // import, with one that is there already under another password
    let csv = "name,url,username,password\nTea,https://tea.example/x,mia,new-tea\nPot,https://pot.example,mia,pot-1\n";
    let (rows, _) = read_csv(csv.as_bytes()).unwrap();
    a.with_key(Then::Plan(PathBuf::from("made-up.csv"), rows, 0));
    settle!();
    assert!(matches!(a.import.as_ref().unwrap().rows[0].1, Fate::Changes(_)) && a.import.as_ref().unwrap().rows[1].1 == Fate::New);
    a.import.as_mut().unwrap().change = true;
    a.with_key(Then::Import);
    settle!();
    assert_eq!(names(&a), ["Pot", "Tea shop"]);
    assert!(a.delete_file.take().is_some());

    // filling in: only the exact address, and the server looks again right before
    let fill = json!({"do": "use", "name": "vault_fill", "args": {"want": "tea"}});
    let (good, evil) = ("https://tea.example", "https://tea.example.evil.example");
    for (first, then) in [(good, good), (good, evil), (evil, evil)] {
        w.ask(json!({"do": "break", "code": format!("x.browser.at=['{first}','{then}']")}));
        let got = w.ask(fill.clone());
        w.deliver(got, &mut [&mut a, &mut b]);
        settle!();
        assert!(matches!(&b.fill.as_ref().unwrap().kind, Wanted::Page(Some(o)) if o == first), "both devices are asked");
        a.with_key(Then::Fill(id.clone()));
        settle!();
        let got = w.ask(json!({"do": "break", "code": "pass"}));
        w.deliver(got, &mut [&mut a, &mut b]);
        assert!(a.fill.is_none() && b.fill.is_none());
    }
    assert_eq!(w.said.pop().unwrap(), "declined");
    w.said.push(json!("declined"));
    let filled = w.ask(json!({"do": "filled"}));
    assert_eq!(filled[0].1, json!([[good, "mia", "new-tea"]]));
    w.ask(json!({"do": "break", "code": "x.full=lambda: ['pc']\nimport asyncio; asyncio.ensure_future(x.running())"}));
    let got = w.ask(json!({"do": "break", "code": "pass"}));
    w.deliver(got, &mut [&mut a, &mut b]);
    let got = w.ask(json!({"do": "use", "name": "vault_run", "args": {"command": "echo $env:POT_KEY; exit 4", "want": "pot", "variable": "POT_KEY"}}));
    w.deliver(got, &mut [&mut a, &mut b]);
    let pot = id_of(&a, "Pot");
    a.with_key(Then::Fill(pot));
    settle!();
    assert!(a.output.take().unwrap().contains("[secret]"));
    let got = w.ask(json!({"do": "break", "code": "pass"}));
    w.deliver(got, &mut [&mut a, &mut b]);
    assert_eq!(w.said, [json!("done"), json!("failed"), json!("declined"), json!("done: exit code 4")]);

    // somebody damages one entry on the server and deletes the other
    let harm = "d=x.data; import base64\nk=list(d['items'])\nd['items'][k[0]]={**d['items'][k[0]],'card':base64.b64encode(bytes(60)).decode(),'version':50}\ndel d['items'][k[1]]\nd['rev']+=1";
    w.ask(json!({"do": "break", "code": harm}));
    for v in [&mut a, &mut b] {
        v.server.rev = 0; // as after a restart
        v.connected();
    }
    settle!();
    a.with_key(Then::List);
    settle!();
    assert_eq!(a.odd.len(), 2);
    a.with_key(Then::Restore);
    settle!();
    assert!(a.odd.is_empty(), "{}", a.note);
    assert_eq!(names(&a), ["Pot", "Tea shop"]);
    a.with_key(Then::Show(id.clone()));
    b.with_key(Then::Show(id.clone()));
    settle!();
    assert_eq!((shown(&a).as_str(), shown(&b).as_str()), ("new-tea", "new-tea"));

    // the whole vault is gone, and comes back from the sealed copy
    w.ask(json!({"do": "break", "code": "x.data=None"}));
    a.connected();
    settle!();
    assert!(!a.server.exists && a.local.is_some());
    a.with_key(Then::Show(id.clone()));
    settle!();
    assert_eq!(shown(&a), "new-tea", "works from the copy");
    a.put_back();
    settle!();
    assert!(a.server.exists && a.server.items.len() == 2, "{}", a.note);

    // a third computer with the recovery code; a wrong one fails
    let mut c = w.device(2, Stand::new());
    macro_rules! settle3 {
        () => {
            w.settle(&mut [&mut a, &mut b, &mut c])
        };
    }
    settle3!();
    c.typed = Zeroizing::new("1111-1111-1111-1111-1111-1111-1111".into());
    c.recover();
    settle3!();
    assert!(c.local.is_none());
    c.typed = Zeroizing::new(recovery.to_lowercase());
    c.recover();
    settle3!();
    c.with_key(Then::List);
    settle3!();
    assert_eq!(names(&c), ["Pot", "Tea shop"]);

    // a new key shuts the others out, and they keep their copy
    c.with_key(Then::Rotate);
    settle3!();
    let fresh = written(&mut c);
    settle3!();
    assert!(fresh != recovery && c.server.vault == c.local.as_ref().unwrap().vault && a.server.vault != a.local.as_ref().unwrap().vault);
    let old_key = unlock(&*ga, a.local.as_ref().unwrap()).unwrap();
    assert!(c.server.items[&id].secret(&old_key, &c.server.vault, &id).is_none(), "the old key opens nothing new");
    c.with_key(Then::Show(id.clone()));
    a.with_key(Then::Show(id.clone()));
    settle3!();
    assert_eq!((shown(&c).as_str(), shown(&a).as_str()), ("new-tea", "new-tea"));
    c.with_key(Then::Delete(id.clone()));
    settle3!();
    assert_eq!(names(&c), ["Pot"]);

    // after a restart: from the file, locked
    let again = Vault::with(w.folder.join("2"), "x".into(), |_| {}, || {}, Stand::new());
    assert!(again.local.is_some() && again.cards.is_none());
}

/// The usual way in: no code to type, both show the same number, and both people have to say so.
#[test]
fn a_device_is_let_in_by_number() {
    let Some(mut w) = World::new() else { return eprintln!("SKIPPED: no bridge") };
    let (mut a, mut b) = (w.device(0, Stand::new()), w.device(1, Stand::new()));
    macro_rules! settle {
        () => {
            w.settle(&mut [&mut a, &mut b])
        };
    }
    settle!();
    a.create();
    settle!();
    written(&mut a);
    settle!();
    a.with_key(Then::Save(draft("Tea shop", "https://tea.example", "made-up-tea")));
    settle!();
    let knock = |a: &Vault| a.joins[0].clone();

    // a server in the middle that swaps the new device's key is noticed
    b.join();
    settle!();
    let (join, name, _) = knock(&a);
    a.let_in(join, name, to64(&[7; 32]));
    settle!();
    assert!(a.letting.is_none() && a.note.contains("changed the messages") && a.joins.is_empty() && b.local.is_none());

    // one side alone is not enough, in either order
    for new_first in [true, false] {
        b.stop_joining();
        b.local = None;
        b.join();
        settle!();
        let (join, name, promised) = knock(&a);
        a.let_in(join, name, promised);
        settle!();
        let number = a.letting.as_ref().unwrap().pair.number.clone();
        assert!(number.len() == 7 && number == b.pair.as_ref().unwrap().number);
        if new_first {
            b.pair.as_mut().unwrap().agreed = true;
            b.finish_pair();
            settle!();
            assert!(b.local.is_none());
            a.with_key(Then::LetIn);
        } else {
            a.with_key(Then::LetIn);
            settle!();
            assert!(b.local.is_none() && b.pair.as_ref().unwrap().letter.is_some());
            b.pair.as_mut().unwrap().agreed = true;
            b.finish_pair();
        }
        settle!();
        assert!(b.local.is_some() && b.pair.is_none() && a.letting.is_none(), "{} {}", a.note, b.note);
        b.with_key(Then::List);
        settle!();
        assert_eq!(names(&b), ["Tea shop"]);
    }
}

/// The box in the chat: something typed there is used once, and is kept for every device only when wanted.
#[test]
fn typed_into_the_box() {
    let Some(mut w) = World::new() else { return eprintln!("SKIPPED: no bridge") };
    let mut a = w.device(0, Stand::new());
    w.settle(&mut [&mut a]);
    let place = "https://tea.example";
    let fill = json!({"do": "use", "name": "vault_fill", "args": {"want": "tea"}});
    for keep in [false, true] {
        if keep {
            a.create();
            w.settle(&mut [&mut a]);
            written(&mut a);
            w.settle(&mut [&mut a]);
        }
        w.ask(json!({"do": "break", "code": format!("x.browser.at=['{place}','{place}']")}));
        let got = w.ask(fill.clone());
        w.deliver(got, &mut [&mut a]);
        assert!(a.boxed().is_some() && !a.asking(), "a box, also without a vault");
        a.typed_in(place.into(), "mia".into(), Zeroizing::new("typed-pass".into()), keep);
        w.settle(&mut [&mut a]);
        let got = w.ask(json!({"do": "break", "code": "pass"}));
        w.deliver(got, &mut [&mut a]);
        assert!(a.fill.is_none() && a.card.secret.is_empty(), "keep {keep}: {}", a.note);
        assert_eq!(w.said.pop().unwrap(), "done", "keep {keep}: {}", a.note);
    }
    let filled = w.ask(json!({"do": "filled"}));
    assert_eq!(filled[0].1, json!([[place, "mia", "typed-pass"], [place, "mia", "typed-pass"]]));
    a.with_key(Then::List);
    w.settle(&mut [&mut a]);
    assert_eq!(names(&a), ["tea.example"]);
}

#[test]
fn every_page_draws_and_hides() {
    let Some(mut w) = World::new() else { return eprintln!("SKIPPED: no bridge") };
    let mut a = w.device(0, Stand::new());
    let ctx = egui::Context::default();
    fn collect(s: &egui::Shape, out: &mut String) {
        match s {
            egui::Shape::Text(t) => *out += &(t.galley.text().to_owned() + "\n"),
            egui::Shape::Vec(v) => v.iter().for_each(|s| collect(s, out)),
            _ => {}
        }
    }
    let draw = |v: &mut Vault| {
        let mut words = String::new();
        for _ in 0..3 {
            words.clear();
            let input = egui::RawInput { screen_rect: Some(egui::Rect::from_min_size(egui::Pos2::ZERO, egui::vec2(900., 900.))), ..Default::default() };
            let mut out = ctx.run_ui(input, |ui| {
                v.ui(ui, Color32::WHITE);
            });
            out.textures_delta.clear();
            out.shapes.iter().for_each(|s| collect(&s.shape, &mut words));
        }
        words
    };
    draw(&mut a);
    w.settle(&mut [&mut a]);
    assert!(draw(&mut a).contains("Create the vault"));
    a.create();
    w.settle(&mut [&mut a]);
    assert!(draw(&mut a).contains("Write it on paper"));
    written(&mut a);
    w.settle(&mut [&mut a]);
    assert!(draw(&mut a).contains("Windows Hello")); // asks by itself
    w.settle(&mut [&mut a]);
    a.with_key(Then::Save(draft("Tea shop", "https://tea.example", "made-up-tea")));
    w.settle(&mut [&mut a]);
    a.risky = true;
    let list = draw(&mut a);
    assert!(list.contains("Tea shop") && !list.contains("made-up-tea") && list.contains("Full PC chat is running"), "{list}");
    let id = id_of(&a, "Tea shop");
    a.page = Page::Entry(id.clone());
    assert!(!draw(&mut a).contains("made-up-tea"));
    a.with_key(Then::Show(id.clone()));
    w.settle(&mut [&mut a]);
    assert!(draw(&mut a).contains("made-up-tea"));
    a.with_key(Then::Edit(id));
    w.settle(&mut [&mut a]);
    let edit = draw(&mut a);
    assert!(edit.contains("Notes") && !edit.contains("made-up-tea"));
    a.page = Page::More;
    assert!(draw(&mut a).contains("Change the key"));
    a.lock();
    let locked = draw(&mut a);
    assert!(!locked.contains("Tea shop") && !a.sensitive());
}

/// Uses the real clipboard for a moment, so it runs only when asked for.
#[test]
#[ignore]
fn clipboard() {
    let number = system::copy_secret("made-up-1234").unwrap();
    system::clear_clipboard(number.wrapping_add(1));
    let read = || String::from_utf8_lossy(&std::process::Command::new("powershell").args(["-NoProfile", "-Command", "Get-Clipboard"]).output().unwrap().stdout).trim().to_owned();
    assert_eq!(read(), "made-up-1234", "somebody else's content is left alone");
    system::clear_clipboard(number);
    assert_eq!(read(), "");
}
