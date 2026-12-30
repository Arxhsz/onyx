# Onyx Link

Version 1. **Part 1 (chat homes) is ready for MAC, and built and tested on the server side.** Part 2 (computer control) and Part 3 (Reflex) are built for Windows.

- The language model always runs on the PC.
- Every chat has a **home** computer. Its commands, file edits, folder picker and tools run there, on that computer's files.
- Every chat is listed, readable and controllable on every device. The iPhone and the web page are never a home.
- `<pc>` is the server's Tailscale address. Everything uses the existing sign-in cookie and `wss://<pc>/ws`. Nothing opens a new port, on any computer.

---

# Part 1: chat homes (ready for MAC)

## 1.1 Where the agent runs

Each home runs its own `codex app-server` over stdin/stdout, started by the Onyx app, with a private `CODEX_HOME`. Use the same Codex version as the PC (0.180.0).

Codex also has remote environments (`environment/add` with `codex exec-server`). They were not chosen: the help text marks them experimental, and `deferred_executor`, `multi_environment_mcp` and `per_environment_context` are "under development" and off in 0.180.0. This is from its help, feature list and protocol; they were not tried out.

If the app quits, its running replies end. If only the connection drops, the agent keeps running, but its next model request fails until the PC is reachable again.

## 1.2 The model

    [model_providers.llamacpp-local]
    name = "Onyx"
    base_url = "https://<pc>/model/v1"
    wire_api = "responses"
    requires_openai_auth = false
    supports_websockets = false
    stream_idle_timeout_ms = 3600000
    env_key = "ONYX_KEY"          # the `key` from deviceOk (1.3), only in the child's environment

**Never give the sign-in cookie to Codex, a file or a command.** A command with full access can read the environment of the Codex process (tested), and with the cookie it could approve its own requests. `key` is good only for `POST /model/v1/responses` and `/link/mcp`; it opens no chats, approvals or files. Hide it from commands all the same:

    [shell_environment_policy]
    exclude = ["ONYX_*"]

So the order at the start is: connect, register (1.3), take `key` from `deviceOk`, start the app-server, then `homeSync`. The key stays the same until the device is forgotten.

`GET /model/config` (from the app itself, with the cookie) gives the rest: `{"model","contextWindow","compactsAt","compactPrompt","effort","catalog"}`. If `compactPrompt` is not null, set it as `compact_prompt`. Save `catalog` as a JSON file and name it in `model_catalog_json`. The other values are `model`, `model_context_window`, `model_auto_compact_token_limit` and `model_reasoning_effort`. Also set `web_search = "disabled"`, `features.plugins = false` and `features.apps = false`, as on the PC.

`POST /model/v1/responses` streams through the relay (8084) to the model. Ports 8081, 8084 and 8085 stay private to the PC. Codex's own `thread-id` header is passed on, so `/context?threadId=` works for every chat.

| Answer | When |
|---|---|
| 401 | not signed in |
| 403 | the request has an `Origin` header (a web page) |
| 413 | more than 64 MB |
| 200, then `: waiting` lines | a picture is being drawn, or a model is loading. The request is **held, not refused**, and starts by itself |
| 200, then `response.failed` | the model did not become free within 15 minutes, or it stopped |

**One at a time.** The model works on one request at a time, in order of arrival. A reply is many short requests (one after every tool call), so running chats take turns. Everyone sees who waits:

    {"type":"modelWait","threadId":"…","why":"chat"|"picture"|"loading"|null}

`null` means it is no longer waiting. Show "Waiting for the model" with the reason. Changing chats costs time, because the model has to read the other conversation again.

## 1.3 Registering

After connecting to `/ws`, a native app sends this, and again whenever something in it changes:

    {"op":"device","id":"<random, kept>","secret":"<random, kept>","name":"Mia's MacBook","system":"mac",
     "home":true,"steer":false,"control":"off","abilities":[]}

- `secret` proves that the id is the same device as before. Keep it in the Keychain.
- `home`: chats can live here. `steer`: other devices may control them. `control`: Part 2, `off`, `ask` or `full`.
- `steer` and `control` are off until the user switches them on **on that computer**.
- The server refuses the message on a connection with an `Origin` header, so a web page cannot become a device.

Reply: `{"type":"deviceOk","id","key"}` (`key` only for homes), or an ordinary `error`. Everyone then gets this, and also after every `list`:

    {"type":"devices","devices":[{"id","name","system","online","home","steer","control","you"}]}

The PC is always in it as `{"id":"pc","name":"HOME-PC","system":"windows","online":true,"home":true,"steer":true}`. `you` marks the receiver's own entry. `{"op":"deviceForget","id"}` removes a device that is offline, with the server's copies of its chats.

## 1.4 What every client sees

The messages stay as they are today. New:

- Every entry of `threads` has `"home":{"id","name","system","online","steer"}`.
- `{"op":"new","home":"<device id>","cwd":"…"}` and `{"op":"dirs","home":"<device id>","path":"…"}`. Without `home`, or with `"pc"`, it is the PC. The answer to `dirs` carries `home`, except for the PC.
- `open` works as before. If the home is offline, or `steer` is off, the server answers from its copy: `{"type":"thread",…,"home":{…},"offline":true|false,"readOnly":true}`. Show "MacBook is offline. This is the last saved state." and disable the input.
- All other operations (`send`, `stop`, `answer`, `mode`, `rename`, `archive`, `compact`, `earlier`, `output`, `fork`, `transfer`) need only `threadId` or `key`, as today. The server knows the home. They work the same from the iPhone, the web page, the PC and the Mac.
- If the home cannot act, the answer is an ordinary `error` with a readable reason. Nothing is queued for later: a message that runs hours later on somebody's files would be a surprise.

Thread ids are used unchanged, since Codex makes them unique. Approval keys of homes look like `<device id>:<key>`; treat them as plain text.

## 1.5 Between server and home

**The home's own window talks only to the server**, like a phone. It never needs a second path.

Server to home:

    {"type":"homeDo","req":"17","from":{"id":"…","name":"…"},"msg":{"op":"send","threadId":"…","text":"…",…}}

`msg` is the operation as the device sent it: `open`, `new`, `send`, `stop`, `answer`, `mode`, `rename`, `archive`, `compact`, `dirs`, `earlier`, `output`, `fork`, `transfer` or `media` (1.10). For `answer`, `key` is the home's own key again. For `send`, `files`, `images` and `library` are replaced, see 1.7.

Home to server, exactly one per request, within 30 seconds:

    {"op":"homeReply","req":"17","messages":[…]}          only for the device that asked: thread, dirs, earlier, output, forked
    {"op":"homeReply","req":"17","error":"readable reason"}

`messages` may be empty. A `send` is answered once `turn/start` was accepted, not when the reply is complete.

Home to server, for everyone, at any time:

    {"op":"homeSay","message":{…}}

with the same messages phone_app.py sends today:

| Message | When |
|---|---|
| `{"type":"event","method","params"}` | every Codex notification with a `threadId`. Collect the live ones (`item/commandExecution/outputDelta`, `item/fileChange/outputDelta`, `item/reasoning/*Delta`) for 0.25 s and send at most the last 6000 characters |
| `{"type":"ask","key","method","params"}` | Codex asks something |
| `{"type":"answered","key"}` | answered, or no longer needed |
| `{"type":"mode","threadId","mode"}`, `renamed`, `archived` | changed |
| `{"type":"transfer","threadId","stage",…}`, `{"type":"thread","thread":{…}}` | 1.10 |

The server passes live text only to devices that have the chat open, sends notifications, and keeps `busy`, `waiting` and `unread`.

## 1.6 Copies, and coming back

The server keeps a copy of every home chat, so it stays readable while the home sleeps. The home is always right and the copy is **replaced, never added to**. That is why nothing can be lost or doubled.

1. After `deviceOk`, the home sends all its chats that are not archived (newest 200), without turns:

       {"op":"homeSync","threads":[Thread…],"busy":[ids],"asks":[ask messages],"modes":{"id":"safe"|"full"}}

2. The server answers `{"type":"homeWant","threads":[ids]}`: chats of which it has no copy, or whose `recencyAt` differs (without that field, `updatedAt`).
3. For each of them, and after every `turn/completed`, the home sends the whole chat as JSON:

       PUT /link/chat/<threadId>        body: Thread with turns, up to 20 MB
       PUT /link/chat/<threadId>?from=N body: the same, but `turns` holds only turn N and later
       PUT /link/chat/<threadId>?from=N&more=1   one piece of a long chat; the last piece comes without more=1
       headers: the cookie, X-Onyx-Device: <id>, X-Onyx-Secret: <secret>

   409 means the server lacks the earlier turns: send it whole. 404 means the chat is not in the list any more: forget it. A chat becomes listed by the `homeReply` to `new` or by `homeSync`. Cut single tool outputs to 20,000 characters and leave out image data.
4. Devices that have the chat open get a fresh `thread` message.

A chat missing from `homeSync` is removed from the server too. Send `homeSync` again after every reconnect. When the connection is lost, the server marks the home offline, clears its `busy` and approvals, and tells everyone.

## 1.7 Files, pictures and the Library

The Library lives on the PC. When a message with attachments goes to another home, from any device, `msg` has this instead of `files`, `images` and `library`:

    "attachments":[{"kind":"image"|"file","name":"plan.pdf","size":12345,"url":"/library/ab12"}]

The home downloads each `url` from `<pc>` with the session cookie, saves it in its own Onyx uploads folder, and only then starts the turn: `localImage` for pictures, `Attached file: <path>` in the text for files, as phone_app.py does. Accept only addresses that begin with `/library/` or `/link/file/`, keep only the last part of `name`, add something random in front, and never open or run the file. If one download fails, answer the request with an error and start nothing.

A home's own window uploads through `/upload` like every device, so its files are in the Library too.

## 1.8 Tools on a home

| Tool | On a home that is not the PC |
|---|---|
| Terminal, edits, files | local, through Codex |
| Web search, reading pages, controlling computers (Part 2) | on the PC, over the MCP address below |
| Documents, screen, speech, browser | not from the PC, because they need the home's files and screen. The app may offer its own MCP server; without one, the model uses the terminal |
| Pictures | the app's own picture feature, on the PC. Not a tool for homes: drawing needs the graphics memory of the running reply |

    [mcp_servers.onyx]
    url = "https://<pc>/link/mcp"
    bearer_token_env_var = "ONYX_KEY"
    tool_timeout_sec = 1900
    default_tools_approval_mode = "approve"

The server itself asks where it is needed (on every device, as an ordinary `ask`), so Codex must not ask a second time.

A tool call counts only if the home has announced exactly this call: the server waits up to 5 seconds for Codex's own `item/started` with the `mcpToolCall` in that chat, passed on as an `event`, and uses it up. So pass `item/started` on at once and unchanged, or the tools answer "No chat has asked for this."

## 1.9 Safety

- **Folder** mode (`safe`): `on-request` with `workspaceWrite` and no network, or `untrusted` if the folder is as wide as the home folder. It asks.
- **Full** mode: `on-request` with `dangerFullAccess`, and the home answers all approvals itself, except questions meant for the user. It never asks.
- **Steering is decided at the home, not only on the server.** The app adds a random `"local":"<value>"` to every operation of its own window and remembers it. If `steer` is off, the home refuses each `homeDo` without a value it made itself. The server never shows `local` to other devices.
- With `steer` on, every signed-in device may send, stop, approve, rename, archive and change access.
- System prompts (Touch ID, passwords, privacy permissions, UAC) are answered by the user at the home. The app never answers them, never asks for or keeps a password, and never changes a security setting to avoid them. `sudo` has no terminal to ask in, so it fails; the model then tells the user what to run.
- Signing out ends the app-server and forgets the cookie.

## 1.10 Long chats, pictures, fork, transfer, instructions, compacting

For DELIGHT.md sections 9 to 13. The server lets `earlier`, `output` and `media` through also when `steer` is off, because they only read; the home must allow them too.

**Long chats.** `open` may have `limit`. The home answers with the newest turns and `"earlier": cursor or null`, and `earlier` with `{"type":"earlier","threadId","turns","earlier"}`, oldest first. In Codex: `thread/resume` with `excludeTurns`, then `thread/turns/list` with `"itemsView":"full"`, which returns the newest first. If the home is offline or `steer` is off, the server pages from its copy; its cursors begin with `copy:` and never reach a home. `output` is answered with `{"type":"output","threadId","itemId","text"}`. A chat has no size limit, only each piece of its copy (20 MB).

**Pictures and files.** The home adds `"media","width","height"` to every picture and `"media","name","size"` to every attached file, in history, events and copies. `media` is `h` and the first 31 hexadecimal digits of the SHA-256 of the content.

    {"op":"media","threadId","media":"<id>","thumb":true|false}     in homeDo: a device wants to see it
    PUT /link/media/<id>[?thumb=1]                                  home to server, headers as for 1.6; then homeReply

- The home sends only files it put into a chat itself, and answers with an error if one is gone.
- It sends thumbnails (JPEG, at most 640 pixels) by itself after the chat's copy, so that they show while it sleeps.
- The server refuses ids that are in none of the home's chats (404), full files that do not match their id (400) or have more than 25 MB, and thumbnails over 500 KB.
- Devices use `GET /media/<id>[?thumb=1]` as for chats on the PC. Without a copy the server asks the home; if that fails, 404. Full files are kept up to 1 GB in all, oldest out first.

**Fork.** `messages` is `[{"type":"thread","thread":{… new chat, turns may be empty}},{"type":"forked","from","to"}]`. The server lists the chat, and the asking device opens it.

**Transfer.** Done by the home, because the handoff and the old chat are files there. Answer `homeDo` at once with no messages, then send the stages of `hand_over` in phone_app.py as `homeSay`. If the model has to change, send `{"op":"model","name":"chat"|"coding"}` after the handoff is written and wait for `{"type":"model","current":…,"switching":null}`. Send the new chat as `{"type":"thread"}` before the stage `Done` with `to`.

**The user's own instructions.** A home does nothing. The server adds them to each model request, after the app's own rules. So a change counts from the next message, compacting cannot lose them, and they are not stored on the home.

**Compacting.** The home's Codex compacts at `compactsAt` by itself, also in the middle of a task, in the same chat. The `compact` operation is `thread/compact/start`. Pass `contextCompaction` items on like all others. Requests that are still too long are to be shortened by the relay on the PC, for all homes alike. Never start a new chat because the context is full.
---

# Part 2: controlling a computer

The AI in any chat can use another computer on which Onyx is open. Built and tested for Windows (`windows-app\src\host.rs`, `phone-next\devices.py`). A Mac needs the same behaviour in the Mac app; until then it registers with `"control":"off","abilities":[]` and is not offered.

## 2.1 Rules that every device enforces itself

- `control` is `off` until the user switches it on **on that computer**: `ask` (every action is approved, on any Onyx device) or `full`. No message can change it.
- While it is used, a small sign is always in front, says what is being done, and has a **Stop** button. Stop, or Esc twice within a second, ends everything that is running **and sets `control` to `off`**.
- Everything is written to a local log, with refusals and Stop.
- It ends with the connection: on sign-out, when the app closes **or crashes**, and when the network is lost, running commands are ended.
- If it is not clear which program a window belongs to, it is left alone. Store apps on Windows are shown inside a window of another program, so look at the one inside.
- `full` on a computer means trust in every chat with full access. A command with full access on the PC can read what the PC's user can read, also the server's own files. Use `ask` where that matters.
- Never touch windows of the system's own prompts, and never Onyx's own window: the AI must not press its own Approve button. Windows: `consent.exe`, `CredentialUIBroker.exe`, `LogonUI.exe`, `LockApp.exe`, `SecHealthUI.exe`, Onyx. Mac: `SecurityAgent`, `loginwindow`, `coreauthd`, `UserNotificationCenter`, System Settings under Privacy & Security, Onyx.
- Password fields are marked and their content is never read. Commands run as the signed-in user, without input, so a password question ends instead of waiting.

## 2.2 Messages

Server to device:

    {"type":"deviceCall","call":"c7","tool":"run","args":{…},"approved":true,"chat":"<threadId>"}
    {"type":"deviceStop","call":"c7"}        this call; without `call`: everything, as if Stop was pressed

Device to server:

    {"op":"deviceOutput","call":"c7","text":"…"}                         live, a few times a second, `run` only
    {"op":"deviceResult","call":"c7","ok":true,"content":[
        {"type":"text","text":"…"} | {"type":"image","mimeType":"image/jpeg","data":"<base64>"}]}

With `ask`, the device refuses every call without `"approved":true`. Clients see approvals as an ordinary `ask` whose key begins with `device:` and whose `params` have `message` and `device`. They can also send `{"op":"deviceStop","device":"<id>"}` and receive `{"type":"deviceOutput","threadId","device","call","text"}` for the open chat.

## 2.3 Tools

| Tool | Arguments | Answer |
|---|---|---|
| `run` | `command`, `cwd`, `timeout` (120, at most 1800 s) | output and `[exit code N]`. PowerShell on Windows, `/bin/zsh -lc` on a Mac |
| `read_file` | `path`, `offset` | text (18,000 characters at a time) or a picture |
| `write_file` | `path`, `text` | writes a new file next to it, then swaps |
| `list_files` | `path` | at most 500 names |
| `screenshot` | `screen` | title of the front window, and a JPEG at most 1600 wide |
| `tree` | `window` | numbered controls (`[3] Button "Save"`) and all window titles |
| `click` | `id`, or `name` and `window`, or `x` and `y` in the last screenshot; `button`, `double` | uses the control's own action where possible, not the mouse |
| `type`, `keys`, `scroll`, `open` | `text` / `keys` ("cmd+s enter") / `steps`, `window` / `name` | |

Mac: `Process` for `run`; `ScreenCaptureKit` for `screenshot` (Screen Recording permission); `AXUIElement` for `tree` and `click`, `CGEvent` for the rest (Accessibility permission). The user grants both in System Settings. Without them, answer with an error that says so, and never open or press the permission prompt for the user.

---

**Several steps in one call.** `act{window, steps:[{do, ...}]}` exists only on the server (`phone/devices.py`). Each step goes to the computer as an ordinary tool call, with its own approval, and Stop ends the rest. It ends at the first failure and answers with what was done and the window's controls. A local model needs seconds of thinking before every call, so this is what makes it quick.

# Part 3: Onyx Reflex

Acts on simple commands while the user is still speaking. No language model is involved until the end of the sentence.

    {"op":"reflex","device":"<id>","session":"<new for each time the user speaks>","text":"all words so far","final":false}
    {"op":"reflexAnswer","session":"…","ok":true}

- Speech becomes text **on the device that hears it**. Send the whole text every time it changes, with `final` once at the end. The target must have `control` on. A computer's own microphone feeds its matcher directly, without the server and with `control` off, since the person is there.
- Answers go only to the device that speaks:

      {"type":"reflexDid","device","session","state","words","ms"}

| `state` | Show |
|---|---|
| `done`, `failed` | `words`, briefly: "Opened Firefox" |
| `ask` | `words` with Yes and No, then send `reflexAnswer`. Yes counts for 60 seconds |
| `model` | nothing. Send `words` as a normal message to the current chat, with its access. `careful` true: the sentence sends, buys, posts or deletes something, so add "Ask me before anything is sent, bought, posted or deleted." `did` lists what was already done; add it too |
| `stopped` | why |
| `end` | the session is over |

**When something runs**

| When | What |
|---|---|
| At once | Open or switch to an app by its full name, scroll, new/next/previous tab, back "a page", play, pause and skip "the music", volume, mute, minimize, maximize, move left or right, show the desktop, select a tab or list item by name |
| After half a second without a new word, or when a next command begins | The same where more words could change the meaning: "open word" (WordPad), "play", "go back", a bare number |
| At the end of the sentence | Search, typing, web addresses, buttons, closing a tab or window |
| Only after Yes | Buttons with words such as Send, Buy, Post, Delete, Accept or Install, and Enter |
| The language model | Everything else, and everything after the first part that was not understood |

Corrected words change what was done instead of adding to it. "No, Discord", "no, the other one" and "never mind" take the last action back first. "Stop", Esc twice, the Stop button, or a hand on the mouse end it at once.

More commands, from comparing with Freefall:

- "Again", "a little more", "a lot more", "keep going": the last scroll, zoom, volume, page or tab step once more, also when you speak the next time. Enter, buttons and typing are never repeated by themselves.
- "Zoom in", "zoom out", "reset the zoom".
- "Copy that", "paste", "select all", "save the file", "undo", "redo", and keys such as "press control T" (Command on a Mac). Keys that send, close or delete something ask first.
- "Where is the Send button": moves the mouse there and shakes it a little. Nothing is pressed.

The rules and their tests are in `windows-app\src\reflex.rs` and `macos-native/Onyx/Reflex.swift`, neither with any code of the system in it. Change both together.
