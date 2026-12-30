//! What the PC sends, as plain values. Reading is forgiving: an unknown kind becomes a generic row.
use crate::icons;
use serde_json::Value;
use std::collections::{HashMap, HashSet};

#[derive(Clone)]
pub struct Chat {
    pub id: String,
    pub name: String,
    pub folder: String,
    /// The whole path of that folder, on the computer the chat is on.
    pub path: String,
    pub updated: i64,
    pub home: Option<Home>,
    /// The place where the words of a search were said.
    pub found: Option<String>,
}

/// The computer a chat's files and commands are on. None is the PC with the models.
#[derive(Clone)]
pub struct Home {
    pub id: String,
    pub name: String,
    pub online: bool,
}

fn home(v: &Value) -> Option<Home> {
    let id = v["id"].as_str().filter(|id| *id != "pc")?.to_owned();
    Some(Home { id, name: text(&v["name"]), online: v["online"] == true })
}

#[derive(Clone, PartialEq)]
pub enum Kind {
    /// `pictures` counts those that cannot be shown here.
    User { text: String, pictures: usize },
    Agent(String),
    /// `cut` is where the shortened output starts in `detail`.
    Tool { icon: char, title: String, detail: String, running: bool, cut: Option<usize> },
    Line(String),
    /// A quiet word from Onyx itself.
    Note { text: String, undo: Option<Undo> },
    /// Plan, helpers and changed files of the turn above; what is in it comes from elsewhere.
    Changed,
}

/// A picture or file inside a message.
#[derive(Clone, PartialEq)]
pub struct Media {
    pub id: String,
    pub picture: bool,
    pub name: String,
    pub size: u64,
    pub width: f32,
    pub height: f32,
}

#[derive(Clone, PartialEq)]
pub struct Item {
    pub id: String,
    pub turn: String,
    pub kind: Kind,
    pub media: Vec<Media>,
    /// Of an edited message: which version this is, from 0, and the chat of each.
    pub versions: Option<(usize, Vec<String>)>,
    pub found: Vec<Web>,
}

/// A picture from the web. The PC fetched it; `link` is only for people.
#[derive(Clone, PartialEq)]
pub struct Web {
    pub media: String,
    pub title: String,
    pub site: String,
    pub link: String,
    pub width: f32,
    pub height: f32,
}

/// Something Onyx remembers across chats.
#[derive(Clone)]
pub struct Note {
    pub id: String,
    pub text: String,
    pub at: i64,
    pub by: String,
    pub thread: Option<String>,
    pub chat: String,
}

/// What takes a change of the memory back.
#[derive(Clone, PartialEq)]
pub enum Undo {
    Forget(String),
    Keep(String),
}

/// What is kept on top on every device, in the order it was pinned.
#[derive(Clone, Default)]
pub struct Pins {
    pub chats: Vec<String>,
    pub folders: Vec<String>, // full paths
    pub files: Vec<String>,   // ids of the Library
}

/// What the person tells about themselves and how the models should answer.
#[derive(Clone, Default, PartialEq)]
pub struct Personal {
    pub name: String,
    pub about: String,
    pub all: String,
    pub chat: String,
    pub coding: String,
}

#[derive(Clone, Default)]
pub struct Usage {
    pub context: u64,
    pub last_out: u64,
    pub total_in: u64,
    pub total_out: u64,
    pub window: u64,
}

#[derive(Clone)]
pub struct Ask {
    pub key: String,
    pub thread: String,
    pub item: String,
    pub question: bool,
    pub file_change: bool,
    pub headline: &'static str,
    pub brief: String,
    pub what: String,
    pub notes: Vec<String>,
    pub questions: Vec<Question>,
}

/// One question of a card, and its options with what they mean.
#[derive(Clone)]
pub struct Question {
    pub id: String,
    pub header: String,
    pub words: String,
    pub secret: bool,
    pub options: Vec<(String, String)>,
}

#[derive(Clone, PartialEq)]
pub struct Mark {
    pub x: f32,
    pub y: f32,
    pub text: String,
}

#[derive(Clone)]
pub struct Picture {
    pub id: String,
    pub prompt: String,
    pub edit: bool,
    pub from: Option<String>,   // the picture that was sent along or changed
    pub looked: Option<String>, // what was looked up on the web for it
    pub marks: Vec<Mark>,
    pub width: f32,
    pub height: f32,
    pub seconds: Option<u64>,
    pub percent: Option<u64>,
    pub stage: String,
    pub preview: u64,
}

impl Picture {
    pub fn plain(id: &str, width: f32, height: f32) -> Self {
        Picture { id: id.to_owned(), prompt: String::new(), edit: false, from: None, looked: None, marks: vec![], width, height, seconds: None, percent: None, stage: String::new(), preview: 0 }
    }
}

/// A file or picture that was uploaded or made.
#[derive(Clone)]
pub struct Kept {
    pub id: String,
    pub picture: bool,
    pub made: bool,
    pub in_chat: bool, // seen in a message, not in the Library
    pub name: String,
    pub size: u64,
    pub at: i64,
    pub thread: Option<String>,
    pub width: f32,
    pub height: f32,
}

impl Kept {
    /// A picture in a message.
    pub fn in_chat(m: &Media) -> Self {
        let name = if m.name.is_empty() { "picture.png".into() } else { m.name.clone() };
        Kept { id: m.id.clone(), picture: true, made: false, in_chat: true, name, size: m.size, at: 0, thread: None, width: m.width.max(1.), height: m.height.max(1.) }
    }
}

/// One hit of a search in the Library.
pub struct Found {
    pub id: String,
    pub why: String,
    pub snippet: String,
}

/// A message that was written while the AI works. It joins the reply at the AI's next step, or waits for the end of it.
#[derive(Clone, Debug)]
pub struct Queued {
    pub id: String,
    pub text: String,
    pub extra: u64,
    pub joins: bool,
}

pub enum Incoming {
    Queued { thread: String, held: bool, items: Vec<Queued> },
    Reading(String, Option<u64>, Option<String>),
    Priority(Vec<String>), // chats that the model serves first
    Quick(String, Vec<String>), // short answers to the last reply of a chat
    Paused(Vec<String>), // all chats that are held back by hand
    OpenAsks(Vec<String>), // everything that waits for a yes, in all chats
    Library(Vec<Kept>),
    Found { seq: u64, items: Vec<Found>, indexing: u64 },
    Ideas { mode: String, greetings: Vec<String>, ideas: Vec<String>, words: Vec<String> },
    Settings { model: Option<String>, think: Option<String>, voice: Option<String>, rights: Value },
    Think(String, String),
    Memory { on: bool, notes: Vec<Note> },
    Suggestion { thread: String, text: String },
    Said { thread: String, turn: Option<String>, id: String, text: String, undo: Option<Undo> },
    WebPictures { seq: u64, found: Vec<Web>, message: String },
    LibrarySaved,
    Browser(Value),
    Devices(Vec<Home>),
    ModelWait(String, Option<String>),
    /// `cursor` and `search` repeat what was asked for; `next` leads to older chats.
    Chats { chats: Vec<Chat>, busy: HashSet<String>, waiting: HashSet<String>, unread: HashSet<String>, cursor: Option<String>, search: Option<String>, next: Option<String> },
    Model { current: Option<String>, available: Vec<(String, String)>, switching: Option<String> },
    Folders { path: String, parent: Option<String>, folders: Vec<String>, shortcuts: Vec<String>, home: Option<String> },
    Conversation { id: String, title: String, cwd: String, items: Vec<Item>, busy: bool, usage: Option<Usage>, mode: Option<String>, think: Option<String>, home: Option<Home>, frozen: bool, temporary: bool, earlier: Option<Option<String>> },
    Earlier { thread: String, items: Vec<Item>, earlier: Option<String> },
    Whole { thread: String, item: String, text: String },
    Forked(String),
    Compacting(String),
    Vault(Value),
    Personal(Personal),
    Ask(Ask),
    Answered(String),
    /// The last one says that the AI made this title.
    Renamed(String, String, bool),
    Archived(String),
    Deleted(String),
    Deleting(String, bool),
    Browsing(Vec<(String, String)>), // chats with an open page, and what the AI does there
    /// This turn and everything after it is gone.
    Reverted { thread: String, turn: String },
    Pins(Pins),
    /// What picking.py says; read by picking.rs as it is.
    Models(Value),
    Relist,
    TurnStarted(String),
    TurnCompleted { thread: String, error: Option<String>, interrupted: bool },
    Item(String, Item),
    Delta { thread: String, item: String, text: String },
    Output { thread: String, item: String, text: String },
    Thought { thread: String, text: String, fresh: bool },
    Usage(String, Usage),
    Failure(Option<String>, String),
    Mode(String, String),
    Transfer { from: String, stage: String, to: Option<String>, problem: Option<String> },
    Images { ready: bool, pictures: Vec<Picture> },
    ImageJob { id: String, percent: u64, stage: String, preview: u64 },
    ImageDone(String),
    ImageFailed(String),
    More(Value),
}

pub fn text(v: &Value) -> String {
    v.as_str().unwrap_or_default().to_owned()
}

pub fn list(v: &Value) -> &[Value] {
    v.as_array().map(Vec::as_slice).unwrap_or_default()
}

pub fn strings<C: FromIterator<String>>(v: &Value) -> C {
    list(v).iter().filter_map(|s| s.as_str().map(str::to_owned)).collect()
}

pub fn last_part(path: &str) -> &str {
    path.rsplit(['\\', '/']).find(|p| !p.is_empty()).unwrap_or(path)
}

pub fn clip(text: &str, most: usize) -> String {
    text.chars().take(most).collect()
}

fn pretty(v: &Value) -> String {
    serde_json::to_string_pretty(v).unwrap_or_default()
}

fn title(t: &Value) -> String {
    ["name", "preview"]
        .iter()
        .find_map(|k| t[*k].as_str().map(str::trim).filter(|s| !s.is_empty()))
        .map(|s| crate::paste::plain(s))
        .map(|s| clip(s.trim().lines().next().unwrap_or(&s), 80))
        .unwrap_or_else(|| "New chat".into())
}

pub fn chats(threads: &Value) -> Vec<Chat> {
    list(threads)
        .iter()
        .filter_map(|t| {
            Some(Chat { id: t["id"].as_str()?.to_owned(), name: title(t), folder: last_part(t["cwd"].as_str().unwrap_or_default()).to_owned(), path: text(&t["cwd"]), updated: t["updatedAt"].as_i64().unwrap_or(0), home: home(&t["home"]), found: t["found"].as_str().map(crate::paste::plain) })
        })
        .collect()
}

/// The part after the PowerShell wrapper.
pub fn short_command(command: &str) -> String {
    let lower = command.to_ascii_lowercase();
    if lower.contains("powershell") || lower.contains("pwsh") {
        for flag in [" -command ", " -c "] {
            if let Some(at) = lower.find(flag) {
                let inner = command[at + flag.len()..].trim_matches(|c| "\"' \n".contains(c));
                if !inner.is_empty() {
                    return inner.to_owned();
                }
            }
        }
    }
    command.to_owned()
}

fn tool_title(name: &str, given: &Value) -> String {
    if name == "remember" {
        return format!("Memory: {}", text(&given["note"]));
    }
    let plain = name.replace('_', " ");
    ["url", "query", "path", "prompt", "text", "element"]
        .iter()
        .find_map(|k| given[*k].as_str().filter(|s| !s.is_empty()))
        .map(|v| format!("{plain}: {v}"))
        .unwrap_or(plain)
}

fn medium(v: &Value) -> Option<Media> {
    let name = text(&v["name"]);
    let picture = v["width"].is_number() || name.is_empty();
    let n = |k: &str| v[k].as_f64().unwrap_or(0.);
    Some(Media { id: v["media"].as_str()?.to_owned(), picture, name, size: n("size") as u64, width: n("width") as f32, height: n("height") as f32 })
}

fn web(v: &Value) -> Vec<Web> {
    let n = |v: &Value| v.as_f64().filter(|n| *n > 0.).unwrap_or(400.) as f32;
    let one = |p: &Value| Some(Web { media: p["media"].as_str()?.to_owned(), title: text(&p["title"]), site: text(&p["site"]), link: text(&p["link"]), width: n(&p["width"]), height: n(&p["height"]) });
    list(v).iter().filter_map(one).collect()
}

/// The items of these turns in order; a repeated id replaces the earlier copy.
fn items(turns: &Value) -> Vec<Item> {
    let mut out: Vec<Item> = Vec::new();
    let mut places: HashMap<String, usize> = HashMap::new();
    for turn in list(turns) {
        for new in list(&turn["items"]).iter().filter_map(|i| item(i, &turn["id"])) {
            match places.get(&new.id) {
                Some(&at) => out[at] = new,
                None => {
                    places.insert(new.id.clone(), out.len());
                    out.push(new);
                }
            }
        }
    }
    out
}

fn item(raw: &Value, turn: &Value) -> Option<Item> {
    let id = raw["id"].as_str()?.to_owned();
    let status = text(&raw["status"]);
    let running = status == "inProgress";
    let tool = |icon, title: String, detail: String| Kind::Tool { icon, title, detail: clip(&detail, 21_000), running, cut: None };
    let media = [raw].into_iter().chain(list(&raw["content"])).chain(list(&raw["result"]["content"])).filter_map(medium).collect();
    let kind = match raw["type"].as_str()? {
        "userMessage" => {
            let parts = list(&raw["content"]);
            let words: Vec<String> = parts.iter().filter(|p| p["type"] == "text").map(|p| text(&p["text"])).filter(|w| !w.is_empty()).collect();
            Kind::User { pictures: parts.iter().filter(|p| p["type"] != "text" && p["type"] != "skill" && !p["media"].is_string()).count(), text: words.join("\n") }
        }
        "agentMessage" => Kind::Agent(text(&raw["text"])),
        "reasoning" => return None,
        "commandExecution" => {
            let command = text(&raw["command"]);
            let output = raw["aggregatedOutput"].as_str().filter(|s| !s.is_empty()).unwrap_or(if running { "" } else { &status });
            let said = text(&raw["title"]);
            let icon = match said.split(' ').next().unwrap_or("") {
                "Editing" | "Writing" | "Creating" | "Changing" => icons::EDIT,
                "Reading" => icons::DOCUMENT,
                "Searching" => icons::SEARCH,
                _ => icons::TERMINAL,
            };
            let mut kind = tool(icon, if said.is_empty() { short_command(&command) } else { said }, format!("{command}\n\n{output}"));
            if let Kind::Tool { cut, .. } = &mut kind && raw["outputCut"] == true {
                *cut = Some(command.len() + 2);
            }
            kind
        }
        "mcpToolCall" => {
            let name = text(&raw["tool"]);
            let result: Vec<String> = list(&raw["result"]["content"]).iter().map(|c| c["text"].as_str().map(str::to_owned).unwrap_or_else(|| format!("[{}]", text(&c["type"])))).collect();
            let result = if result.is_empty() { raw["error"]["message"].as_str().unwrap_or(if running { "" } else { &status }).to_owned() } else { result.join("\n") };
            let icon = if name.contains("search") { icons::SEARCH } else if name.contains("web") || name.contains("browser") { icons::GLOBE } else { icons::WRENCH };
            let icon = if name == "edit_file" { icons::EDIT } else { icon };
            tool(icon, raw["title"].as_str().map_or_else(|| tool_title(&name, &raw["arguments"]), str::to_owned), format!("{}\n\n{result}", pretty(&raw["arguments"])))
        }
        "fileChange" => {
            let changes = list(&raw["changes"]);
            let names: Vec<&str> = changes.iter().filter_map(|c| c["path"].as_str()).map(last_part).collect();
            let detail: Vec<String> = changes.iter().map(|c| format!("{}\n{}", text(&c["path"]), text(&c["diff"]))).collect();
            tool(icons::EDIT, if names.is_empty() { "File change".into() } else { format!("Edited {}", names.join(", ")) }, detail.join("\n\n"))
        }
        "collabAgentToolCall" => {
            let task = text(&raw["prompt"]);
            let first: String = task.trim().lines().next().unwrap_or("started").chars().take(90).collect();
            let title = match raw["tool"].as_str() {
                Some("spawnAgent") => format!("Sub-agent: {first}"),
                Some("wait") => "Waiting for the sub-agents".into(),
                Some("closeAgent") => "Sub-agent closed".into(),
                _ => format!("Message to a sub-agent: {first}"),
            };
            tool(icons::PEOPLE, title, if task.is_empty() { text(&raw["status"]) } else { task })
        }
        "contextCompaction" => Kind::Line("Earlier messages were summarized to make room".into()),
        other => tool(icons::WRENCH, other.to_owned(), pretty(raw)),
    };
    let versions: Vec<String> = strings(&raw["versions"]["threads"]);
    let versions = Some((raw["versions"]["at"].as_u64().unwrap_or(1).max(1) as usize - 1, versions)).filter(|v| v.1.len() > 1 && v.0 < v.1.len());
    Some(Item { id, turn: text(turn), kind, media, versions, found: web(&raw["found"]) })
}

fn usage(v: &Value) -> Option<Usage> {
    let (last, total) = (v["last"].as_object()?, v["total"].as_object()?);
    let n = |m: &serde_json::Map<String, Value>, k: &str| m.get(k).and_then(Value::as_u64).unwrap_or(0);
    Some(Usage {
        context: n(last, "totalTokens"),
        last_out: n(last, "outputTokens"),
        total_in: n(total, "inputTokens"),
        total_out: n(total, "outputTokens"),
        window: v["modelContextWindow"].as_u64().unwrap_or(0),
    })
}

/// Some errors arrive as JSON around the words that matter.
fn plain_error(words: &str) -> String {
    let inner = serde_json::from_str::<Value>(words).ok().and_then(|v| v["error"]["message"].as_str().or(v["message"].as_str()).map(str::to_owned));
    inner.unwrap_or_else(|| words.to_owned())
}

fn ask(raw: &Value) -> Option<Ask> {
    let (method, p) = (raw["method"].as_str()?, &raw["params"]);
    let question = method == "item/tool/requestUserInput";
    let (mut headline, mut brief, mut notes) = ("Has a question for you", String::new(), Vec::new());
    let what;
    let mut questions = Vec::new();
    if question {
        questions = list(&p["questions"])
            .iter()
            .map(|q| Question {
                id: text(&q["id"]),
                header: text(&q["header"]),
                words: text(&q["question"]),
                secret: q["isSecret"] == true,
                options: list(&q["options"]).iter().map(|o| (text(&o["label"]), text(&o["description"]))).filter(|o| !o.0.is_empty()).collect(),
            })
            .collect();
        what = questions.iter().map(|q| q.words.as_str()).collect::<Vec<_>>().join("\n");
        brief.clone_from(&what);
    } else {
        let command = p["command"].as_str().map(str::to_owned).or_else(|| p["command"].as_array().map(|_| strings::<Vec<_>>(&p["command"]).join(" ")));
        let said = p["message"].as_str().or(p["reason"].as_str()).unwrap_or(method);
        // the path of the shell comes with doubled backslashes
        let command = command.map(|c| match c.strip_prefix('"').and_then(|r| r.split_once('"')) {
            Some((path, rest)) => format!("\"{}\"{rest}", path.replace("\\\\", "\\")),
            None => c,
        });
        what = command.clone().unwrap_or_else(|| said.to_owned());
        let given = &p["_meta"]["tool_params"];
        (headline, brief) = match &command {
            Some(c) => ("Wants to run a command", short_command(c)),
            None if method.contains("fileChange") || method == "applyPatchApproval" => ("Wants to change files", what.clone()),
            None if method.contains("permissions") => ("Wants more access", what.clone()),
            None if method.starts_with("mcpServer") => {
                let name = what.split("tool \"").nth(1).and_then(|r| r.split('"').next());
                ("Wants to use a tool", name.map(|n| tool_title(n, given)).unwrap_or_else(|| what.clone()))
            }
            None => ("Needs your approval", what.clone()),
        };
        if command.is_some() {
            notes.extend(p["reason"].as_str().map(str::to_owned));
        }
        notes.extend(p["device"].as_str().filter(|d| !what.starts_with(d)).map(|d| format!("On {d}")));
        notes.extend(p["cwd"].as_str().map(|c| format!("In {c}")));
        // everything that is about to be allowed has to be visible
        notes.extend([given, &p["permissions"], &p["networkApprovalContext"], &p["changes"]].iter().filter(|v| !v.is_null()).map(|v| pretty(v)));
    }
    Some(Ask {
        key: text(&raw["key"]),
        thread: text(&p["threadId"]),
        item: text(&p["itemId"]),
        question,
        file_change: method == "item/fileChange/requestApproval",
        headline,
        brief,
        what,
        notes,
        questions,
    })
}

fn picture(p: &Value) -> Option<Picture> {
    Some(Picture {
        id: p["id"].as_str()?.to_owned(),
        prompt: text(&p["prompt"]),
        edit: p["parent"].is_string(),
        from: p["from"].as_str().map(str::to_owned),
        looked: p["looked"].as_str().map(str::to_owned),
        marks: list(&p["marks"]).iter().map(|m| Mark { x: m["x"].as_f64().unwrap_or(0.) as f32, y: m["y"].as_f64().unwrap_or(0.) as f32, text: text(&m["text"]) }).collect(),
        width: p["width"].as_f64().unwrap_or(1.) as f32,
        height: p["height"].as_f64().unwrap_or(1.) as f32,
        seconds: p["seconds"].as_u64(),
        percent: p["percent"].as_u64(),
        stage: text(&p["stage"]),
        preview: p["preview"].as_u64().unwrap_or(0),
    })
}

pub fn parse(m: &Value) -> Option<Incoming> {
    let id = |k: &str| text(&m[k]);
    let some = |k: &str| m[k].as_str().map(str::to_owned);
    Some(match m["type"].as_str()? {
        "skills" | "skill" | "skillAdded" | "connectors" | "connectorOpen" | "schedule" | "undoPoints" | "changed" | "changes" | "work" | "projects" | "project" | "projectMade" | "many" | "research" | "undoPlan" | "undone" | "preview" | "exported" => Incoming::More(m.clone()),
        "threads" => Incoming::Chats {
            chats: chats(&m["threads"]),
            busy: strings(&m["busy"]),
            waiting: strings(&m["waiting"]),
            unread: strings(&m["unread"]),
            cursor: some("cursor"),
            search: some("search"),
            next: some("next"),
        },
        "models" => Incoming::Models(m.clone()),
        "model" => {
            let names: HashMap<String, String> = m["available"].as_object().map(|o| o.iter().map(|(k, v)| (k.clone(), text(v))).collect()).unwrap_or_default();
            let mut available: Vec<_> = names.into_iter().collect();
            available.sort_by(|a, b| b.1.cmp(&a.1));
            Incoming::Model { current: some("current"), available, switching: some("switching") }
        }
        "dirs" => Incoming::Folders { path: id("path"), parent: some("parent"), folders: strings(&m["folders"]), shortcuts: strings(&m["shortcuts"]), home: some("home") },
        "thread" => {
            let t = &m["thread"];
            Incoming::Conversation { id: t["id"].as_str()?.to_owned(), title: title(t), cwd: text(&t["cwd"]), items: items(&t["turns"]), busy: m["busy"] == true, usage: usage(&m["usage"]), mode: some("mode"), think: some("think").or_else(|| t["think"].as_str().map(str::to_owned)), home: home(&m["home"]).or_else(|| home(&t["home"])), frozen: m["readOnly"] == true, temporary: m["temporary"] == true, earlier: m.get("earlier").map(|e| e.as_str().map(str::to_owned)) }
        }
        "earlier" => Incoming::Earlier { thread: id("threadId"), items: items(&m["turns"]), earlier: some("earlier") },
        "output" => Incoming::Whole { thread: id("threadId"), item: id("itemId"), text: some("text").or_else(|| some("output"))? },
        "forked" => Incoming::Forked(some("to")?),
        kind if kind.starts_with("vault") || kind == "signins" => Incoming::Vault(m.clone()),
        "personal" => Incoming::Personal(Personal { name: id("name"), about: id("about"), all: id("all"), chat: id("chat"), coding: id("coding") }),
        "ask" => Incoming::Ask(ask(m)?),
        "answered" => Incoming::Answered(id("key")),
        "renamed" => Incoming::Renamed(id("threadId"), id("name"), m["made"] == true),
        "archived" => Incoming::Archived(id("threadId")),
        "deleted" => Incoming::Deleted(id("threadId")),
        "deleting" => Incoming::Deleting(id("threadId"), m["on"] == true),
        "browsing" => Incoming::Browsing(list(&m["chats"]).iter().map(|c| (text(&c["threadId"]), text(&c["doing"]))).collect()),
        "reverted" => Incoming::Reverted { thread: id("threadId"), turn: id("turnId") },
        "pins" => Incoming::Pins(Pins { chats: strings(&m["chats"]), folders: strings(&m["folders"]), files: strings(&m["files"]) }),
        "relist" => Incoming::Relist,
        "mode" => Incoming::Mode(id("threadId"), id("mode")),
        "transfer" => Incoming::Transfer { from: id("threadId"), stage: id("stage"), to: some("to"), problem: some("message") },
        "images" => Incoming::Images { ready: m["ready"] == true, pictures: list(&m["pictures"]).iter().chain(list(&m["jobs"])).filter_map(picture).collect() },
        "library" => Incoming::Library(
            list(&m["items"])
                .iter()
                .filter_map(|i| {
                    Some(Kept {
                        id: i["id"].as_str()?.to_owned(),
                        picture: i["kind"] == "image",
                        made: i["source"] == "generated",
                        in_chat: false,
                        name: text(&i["name"]),
                        size: i["size"].as_f64().unwrap_or(0.) as u64,
                        at: i["at"].as_f64().unwrap_or(0.) as i64,
                        thread: i["threadId"].as_str().map(str::to_owned),
                        width: i["width"].as_f64().unwrap_or(1.) as f32,
                        height: i["height"].as_f64().unwrap_or(1.) as f32,
                    })
                })
                .collect(),
        ),
        "ideas" => Incoming::Ideas { mode: id("mode"), greetings: strings(&m["greetings"]), ideas: strings(&m["ideas"]), words: strings(&m["words"]) },
        "settings" => Incoming::Settings { model: some("defaultModel"), think: some("think"), voice: some("voice"), rights: m["rights"].clone() },
        "think" => Incoming::Think(some("threadId")?, some("think")?),
        "memory" => Incoming::Memory {
            on: m["on"] == true,
            notes: list(&m["notes"]).iter().filter_map(|n| Some(Note { id: n["id"].as_str()?.to_owned(), text: text(&n["text"]), at: n["at"].as_f64().unwrap_or(0.) as i64, by: text(&n["by"]), thread: n["threadId"].as_str().filter(|t| !t.is_empty()).map(str::to_owned), chat: text(&n["chat"]) })).collect(),
        },
        "suggestion" => Incoming::Suggestion { thread: id("threadId"), text: id("text") },
        "remembered" => Incoming::Said { thread: id("threadId"), turn: some("turnId"), id: id("id"), text: format!("\u{2713} Saved to memory: {}", id("text")), undo: Some(Undo::Forget(id("id"))) },
        "forgot" => Incoming::Said { thread: id("threadId"), turn: some("turnId"), id: id("id"), text: format!("Removed from memory: {}", id("text")), undo: Some(Undo::Keep(id("text"))) },
        "notice" => Incoming::Said { thread: id("threadId"), turn: some("turnId"), id: String::new(), text: id("text"), undo: None },
        "pictures" => Incoming::WebPictures { seq: m["seq"].as_u64().unwrap_or(0), found: web(&m["found"]), message: id("message") },
        "librarySaved" => Incoming::LibrarySaved,
        "browser" | "look" | "coding" => Incoming::Browser(m.clone()),
        "devices" => Incoming::Devices(list(&m["devices"]).iter().filter(|d| d["home"] == true && d["steer"] == true).filter_map(home).collect()),
        "queued" => Incoming::Queued {
            thread: id("threadId"),
            held: m["held"] == true,
            items: list(&m["items"]).iter().filter_map(|i| Some(Queued { id: i["id"].as_str()?.to_owned(), text: text(&i["text"]), extra: i["extra"].as_u64().unwrap_or(0), joins: i["joins"] == true })).collect(),
        },
        "reading" => Incoming::Reading(id("threadId"), m["percent"].as_u64(), some("words").or_else(|| m["percent"].as_u64().map(|_| "Reading the chat".to_owned()))),
        "priority" => Incoming::Priority(strings(&m["chats"])),
        "quick" => Incoming::Quick(id("threadId"), strings(&m["answers"])),
        "paused" => Incoming::Paused(strings(&m["chats"])),
        "openAsks" => Incoming::OpenAsks(strings(&m["keys"])),
        "modelWait" => Incoming::ModelWait(id("threadId"), some("why")),
        "libraryResults" => Incoming::Found {
            seq: m["seq"].as_u64().unwrap_or(0),
            items: list(&m["items"]).iter().filter_map(|i| Some(Found { id: i["id"].as_str()?.to_owned(), why: text(&i["why"]), snippet: text(&i["snippet"]) })).collect(),
            indexing: m["indexing"].as_u64().unwrap_or(0),
        },
        "imageJob" => Incoming::ImageJob { id: id("id"), percent: m["percent"].as_u64().unwrap_or(0), stage: id("stage"), preview: m["preview"].as_u64().unwrap_or(0) },
        "imageDone" => Incoming::ImageDone(id("id")),
        "imageFailed" => Incoming::ImageFailed(id("message")),
        "error" => Incoming::Failure(None, id("message")),
        "event" => {
            let p = &m["params"];
            let thread = p["threadId"].as_str()?.to_owned();
            match m["method"].as_str()? {
                "turn/started" => Incoming::TurnStarted(thread),
                "turn/completed" => Incoming::TurnCompleted { thread, error: p["turn"]["error"]["message"].as_str().map(plain_error), interrupted: p["turn"]["status"] == "interrupted" },
                "item/started" if p["item"]["type"] == "contextCompaction" => Incoming::Compacting(thread),
                "item/started" | "item/completed" => Incoming::Item(thread, item(&p["item"], &p["turnId"])?),
                "item/agentMessage/delta" => Incoming::Delta { thread, item: text(&p["itemId"]), text: text(&p["delta"]) },
                "item/commandExecution/outputDelta" => Incoming::Output { thread, item: text(&p["itemId"]), text: text(&p["delta"]) },
                "item/reasoning/summaryTextDelta" | "item/reasoning/textDelta" => Incoming::Thought { thread, text: text(&p["delta"]), fresh: false },
                "item/reasoning/summaryPartAdded" => Incoming::Thought { thread, text: String::new(), fresh: true },
                "thread/tokenUsage/updated" => Incoming::Usage(thread, usage(&p["tokenUsage"])?),
                "error" if p["willRetry"] == true => Incoming::Reading(thread, None, Some("Connecting to the model again".into())), // Codex tries again by itself
                "error" => Incoming::Failure(Some(thread), p["error"]["message"].as_str().unwrap_or("Error").to_owned()),
                _ => return None,
            }
        }
        _ => return None,
    })
}
