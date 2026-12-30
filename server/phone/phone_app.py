"""Phone app for local Codex.

Phone browser  <->  this server (127.0.0.1:8787, published by `tailscale serve`)  <->  codex app-server (8085).
The desktop Codex window connects to the same app-server, so both see the same chats.
"""
import asyncio, base64, contextlib, ctypes, hashlib, hmac, io, json, os, re, secrets, socket, subprocess, sys, tempfile, time
os.environ.setdefault("OPENBLAS_NUM_THREADS", "1")  # numpy would set aside 380 MB for threads that pictures here do not need
from urllib.parse import urlsplit
import aiohttp
from aiohttp import web
from cryptography.hazmat.primitives import serialization
from py_vapid import Vapid
import private
from pywebpush import WebPushException, webpush

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
import codex_server_args
import finder
import ideas
import history
import images
import keeper as keeping
import library as files
import models
import personal
import brain as brains
import bench as benches, codeview
import transfer
import temporary
import devices
import homes
import vault, browser_live, asking
import waiting
import projects as grouping
import many as together
import picking, updates, wizard
import rights as permissions
import work as working
import admin, connectors, talks, lookup, pausing, preview, research, schedule, skills, speak, undo, where

HOME = os.path.expanduser("~")
QUESTION = "item/tool/requestUserInput"
DOOR = os.path.join(HOME, ".codex", "onyx-video-door.json")  # see signins.py
STATE = os.path.join(HOME, ".codex", "phone-app.json")        # passcode hash and logins
WS_TOKEN = os.path.join(HOME, ".codex", "phone-ws-token")     # lets the desktop window join
SETUP = os.path.join(HOME, ".codex", "phone-setup-code.txt")  # one-time, only until a passcode exists
VAPID = os.path.join(HOME, ".codex", "phone-push-key.pem")  # signs the notifications
PUSH_SERVICES = (".push.apple.com", ".googleapis.com", ".push.services.mozilla.com")
WORKSPACE = os.path.join(HOME, "codex-workspace")
UPLOADS = os.path.join(WORKSPACE, "uploads")
CHATS = os.path.join(WORKSPACE, "chats")        # where chat-model conversations live, so no folder has to be picked
PROJECTS = os.path.join(WORKSPACE, "projects")  # one folder for each transferred chat
CHAT_RULES = """# Chat

You are in a conversation, not a coding session.

- Talk naturally: think ideas through with the user, ask when it helps, and give your own opinion.
- For anything current, factual or worth checking, search the web first, open the best pages, and link what you used.
- You can look at files and settings on this PC when the user asks or when it clearly helps. Do not start there.
- Do not write project code or files unless asked. When an idea is ready to build, suggest `/transfer coding`.
"""
PORT, CODEX_PORT = 8787, 8085
RELAY = 8084
HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"} | set(sys.argv[1:]) | set(wizard.load().get("hosts", []))  # argv: the Tailscale name
HIDDEN = ["*API_KEY*", "*TOKEN*", "*SECRET*", "ONYX_*"]  # variables that commands run by the model do not get
MODES = {
    # normal work: writes stay in the workspace, no network
    "safe": {"approvalPolicy": "on-request", "sandboxPolicy": {"type": "workspaceWrite", "networkAccess": False}},
    # whole PC without questions, as the user asked; tools that still ask are answered in Codex.read
    "full": {"approvalPolicy": "on-request", "sandboxPolicy": {"type": "dangerFullAccess"}},
}


def load_state():
    try:
        with open(STATE, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {"sessions": {}}


def save_state(s):
    private.write(STATE, json.dumps(s))


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


pass_hash = private.pass_hash


def broad(cwd):
    """Folders so wide that "folder only" access would really mean the whole user account."""
    cwd = os.path.normcase(os.path.realpath(cwd))
    private = [os.path.normcase(p) for p in (os.path.join(HOME, ".codex"), ROOT)]
    return any(p == cwd or p.startswith(cwd.rstrip("\\") + "\\") for p in private + [cwd[:3]] if cwd) \
        or any(cwd == p or cwd.startswith(p + "\\") for p in private)


def folders(path):
    if not path:
        drives = [f"{c}:\\" for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" if os.path.isdir(f"{c}:\\")]
        return {"path": "", "parent": None, "folders": drives, "shortcuts": [HOME, WORKSPACE] + [
            d for d in (os.path.join(HOME, n) for n in ("Desktop", "Documents", "Downloads")) if os.path.isdir(d)]}
    path = os.path.abspath(path)
    with os.scandir(path) as entries:
        names = sorted((e.name for e in entries if e.is_dir() and not e.name.startswith("$")), key=str.lower)
    parent = os.path.dirname(path)
    return {"path": path, "parent": "" if parent == path else parent,
            "folders": [os.path.join(path, n) for n in names[:500]], "shortcuts": []}


# live text that can come very fast: sent a few times a second, and only to devices with that chat open
LIVE = {"item/commandExecution/outputDelta", "item/fileChange/outputDelta", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta"}
LIVE_PAUSE, LIVE_MOST = 0.25, 6000  # seconds between two sends, and the most characters in one


def doing(item):
    kind = item.get("type")
    if kind == "mcpToolCall":
        if item.get("tool") == "edit_file":
            return "Writing " + codeview.last(str((item.get("arguments") or {}).get("path") or "a file"))
        return "Using " + str(item.get("tool") or "a tool").replace("_", " ")
    if kind == "commandExecution":
        return codeview.title(str(item.get("command") or "")) or "Running a command"
    return {"commandExecution": "Running a command", "fileChange": "Editing files", "webSearch": "Searching the web",
            "agentMessage": "Writing", "contextCompaction": "Compacting"}.get(kind, "Thinking")


class Codex:
    """One connection to app-server. Phones subscribe to what it receives."""

    def __init__(self):
        self.ws, self.next_id, self.waiting = None, 0, {}
        self.phones, self.requests, self.turns, self.cwds = set(), {}, {}, {}
        self.switching = None
        self.usage = {}  # latest token counts per chat
        self.unread = set()  # finished, not looked at yet
        self.visible = set()  # phones with the app on screen
        self.alerts = set()  # notifications being sent
        self.live, self.live_task = {}, None  # live text waiting for the next send
        self.thought = {}  # chat -> when the devices last heard what the AI thinks, and what they have not heard yet
        self.tails = {}  # the end of what is still running, for a device that opens the chat halfway
        self.said, self.endings = {}, {}  # latest reply per chat, and who waits for a chat to finish
        self.started, self.doing = {}, {}  # since when a chat runs, and what it does right now
        self.wanted = {}  # chats waiting for another model
        self.loading, self.loaded = {}, set()  # chats Codex is loading right now, and has loaded
        self.now = None  # the loaded model, as last seen
        self.unasked = set()  # chats in Full PC mode: approvals are given without showing them

    async def connect(self, token):
        self.session = aiohttp.ClientSession()
        for _ in range(60):
            try:
                self.ws = await self.session.ws_connect(f"ws://127.0.0.1:{CODEX_PORT}", max_msg_size=0,
                                                        headers={"Authorization": f"Bearer {token}"})
                break
            except aiohttp.ClientError:
                await asyncio.sleep(1)
        else:
            raise RuntimeError("codex app-server did not start")
        self.reader = asyncio.create_task(self.read())
        await self.call("initialize", {"clientInfo": {"name": "phone", "title": "Phone app", "version": "1"},
                                       "capabilities": {"experimentalApi": True}})
        await self.ws.send_json({"method": "initialized"})

    async def turn(self, thread, content, **settings):
        """Starts a reply. What the user wrote under Personal goes along each time, so a change counts from the next message on."""
        pool.chat_active()
        want = await other_kind(thread)
        if want:
            await when_ready(want)
        await remember_kind(thread)
        own = personal.instructions(load_state(), self.now or await asyncio.to_thread(models.current))
        settings["collaborationMode"] = brain.settings_for(thread, self.now or "chat", own, effort())
        return await self.call("turn/start", {"threadId": thread, "input": content, **settings})

    async def ready(self, thread):
        """A chat that was only looked at may not be loaded in Codex yet."""
        if thread not in self.loaded:
            self.load(thread)[1].set()
            await asyncio.shield(self.loading[thread][0])

    def load(self, thread):
        """Loads a chat behind the scenes: at once when it is needed, else when a device has stayed in it for a moment.
        A long chat takes Codex seconds, and it answers nothing else well during that time."""
        if thread not in self.loading:
            needed = asyncio.Event()

            async def work():
                try:
                    try:
                        await asyncio.wait_for(needed.wait(), 1.5)
                    except asyncio.TimeoutError:
                        if not any(p.get("thread") == thread for p in self.phones) and not needed.is_set():
                            return
                    await self.call("thread/resume", {"threadId": thread, "excludeTurns": True})
                    self.loaded.add(thread)
                finally:
                    self.loading.pop(thread, None)
            task = asyncio.create_task(work())
            task.add_done_callback(lambda t: t.cancelled() or t.exception())  # whoever needs the chat gets the reason
            self.loading[thread] = task, needed
        return self.loading[thread]

    async def call(self, method, params):
        self.next_id += 1
        key, future = self.next_id, asyncio.get_running_loop().create_future()
        self.waiting[key] = future
        await self.ws.send_json({"id": key, "method": method, "params": params})
        reply = await asyncio.wait_for(future, 120)
        if "error" in reply:
            raise RuntimeError(reply["error"].get("message", "request failed"))
        return reply["result"]

    async def read(self):
        async for raw in self.ws:
            msg = json.loads(raw.data)
            method, params = msg.get("method"), msg.get("params") or {}
            if method is None:
                future = self.waiting.pop(msg.get("id"), None)
                if future and not future.done():
                    future.set_result(msg)
            elif "id" in msg:  # Codex is asking a person something
                key = str(msg["id"])
                request = {"key": key, "id": msg["id"], "method": method, "params": params}
                if rights.given(work.root(params.get("threadId")), method, params):
                    result = self.answer_for(request, True, "")
                    if result is not None:
                        await self.ws.send_json({"id": msg["id"], "result": result})
                        continue
                request = work.asked(request)
                params = request["params"]
                self.requests[key] = request
                await self.tell({"type": "ask", **self.requests[key]}, self.watchers(params.get("threadId")))
                self.alert(params.get("threadId"), "Has a question for you" if method == QUESTION else "Needs your approval")
            else:
                thread = params.get("threadId")
                if self.quiet(method, params):
                    continue
                if method == "thread/closed":
                    self.loaded.discard(thread)
                    self.turns.pop(thread, None)
                if method == "thread/tokenUsage/updated":
                    self.usage[thread] = params.get("tokenUsage")
                if method == "turn/started":
                    self.turns[thread] = params["turn"]["id"]
                    keeper.started(thread, params["turn"]["id"])
                    points.started(thread, params["turn"]["id"])
                    self.started[thread], self.doing[thread] = time.time(), "Thinking"
                elif method == "item/started":
                    self.doing[thread] = doing(params.get("item") or {})
                elif method == "item/completed" and params.get("item", {}).get("type") == "agentMessage":
                    self.said[thread] = params["item"].get("text", "")
                elif method == "turn/completed":
                    self.turns.pop(thread, None)
                    self.started.pop(thread, None)
                    self.doing.pop(thread, None)
                    self.thought.pop(thread, None)
                    ending = self.endings.pop(thread, None)
                    if ending and not ending.done():
                        ending.set_result(params["turn"].get("status"))
                    if thread not in temp:
                        self.unread.add(thread)
                    if params["turn"].get("status") == "interrupted":
                        in_background(stop_helpers(thread))
                    else:
                        self.alert(thread, "Reply ready" if not params["turn"].get("error") else "Stopped with an error")
                    self.requests = {k: r for k, r in self.requests.items() if r["params"].get("threadId") != thread}
                elif method == "serverRequest/resolved":
                    self.requests.pop(str(params.get("requestId")), None)
                link.observe(method, params)
                brain.observe(method, params)
                asks.observe(method, params)
                titles.observe(method, params)
                if method == "turn/completed":
                    browser.over(thread)
                temp.observe(method, params)
                shows.observe(method, params)
                work.observe(method, params)
                if method in ("item/started", "item/completed") and (params.get("item") or {}).get("clientId"):
                    await lineup.joined(thread, params["item"]["clientId"])
                if method == "turn/completed":
                    in_background(points.ended(thread, params["turn"]["id"]))
                    lineup.done(thread, params["turn"].get("status"))
                hidden = study.hides(method, params)
                await study.observe(method, params)
                if hidden:
                    continue
                if method in LIVE:
                    self.stream(method, params)
                    continue
                if self.live and method != "item/agentMessage/delta":
                    await self.send_live()  # what a command printed comes before the news that it finished
                if method in ("item/completed", "turn/completed"):
                    done = (params.get("item") or {}).get("id")
                    for key in [k for k in self.tails if k[0] == params.get("threadId") and done in (None, k[2])]:
                        del self.tails[key]
                await self.tell({"type": "event", "method": method, "params": await chats.event(params)}, self.watchers(thread))
        os._exit(1)  # app-server went away; a restart rebuilds everything

    def watchers(self, thread):
        """Who hears about a chat: every device, but of a temporary one only those that are in it."""
        return [p for p in self.phones if p.get("thread") == thread] if thread in temp else None

    @staticmethod
    def quiet(method, params):
        """A temporary chat being made is nobody's news."""
        return method == "thread/started" and params.get("thread", {}).get("ephemeral")

    def stream(self, method, params):
        """Collects live text. Of a flood only the end is kept; the finished item brings the real output."""
        key = (params.get("threadId"), method, params.get("itemId"))
        text = self.live.get(key, "") + params.get("delta", "")
        self.live[key] = text if len(text) <= LIVE_MOST else "…\n" + text[-LIVE_MOST:]
        if not self.live_task or self.live_task.done():
            self.live_task = asyncio.create_task(self.send_live(LIVE_PAUSE))

    async def send_live(self, pause=0):
        await asyncio.sleep(pause)
        now, self.live = self.live, {}
        ready = [(self.live_message(key, text), [p for p in self.phones if p.get("thread") == key[0]]) for key, text in now.items()]
        for key, text in now.items():
            self.tails[key] = (self.tails.get(key, "") + text)[-LIVE_MOST:]
        for message, phones in ready:
            await self.tell(message, phones)
        for (thread, method, _), text in now.items():  # a Live Activity shows every chat's thinking, not only the open one's
            if "reasoning" in method and thread not in temp:
                last, unsaid = self.thought.get(thread, (0, ""))
                unsaid = (unsaid + text)[-600:]
                if time.time() - last > 1.5:
                    await self.tell({"type": "thought", "threadId": thread, "text": unsaid}, [p for p in self.phones if p.get("native") and p.get("thread") != thread])
                    last, unsaid = time.time(), ""
                self.thought[thread] = (last, unsaid)

    def live_message(self, key, text):
        return {"type": "event", "method": key[1], "params": {"threadId": key[0], "itemId": key[2], "delta": text}}

    def alert(self, thread, what):
        if not self.visible:  # nothing to announce while you are looking at the app
            task = asyncio.create_task(self.notify(thread, what))
            self.alerts.add(task)
            task.add_done_callback(self.alerts.discard)

    async def notify(self, thread, what):
        try:
            result = await self.call("thread/list", {"modelProviders": ["llamacpp-local"], "limit": 60,
                                                     "sourceKinds": ["cli", "vscode", "appServer"]})
            chat = next((t for t in result["data"] if t["id"] == thread), None)
            if chat:  # helper agents are not listed, so they stay quiet
                name = (chat.get("name") or chat.get("preview") or "Chat").translate(private.MARKS).split("\n")[0][:60]
                await push({"title": what, "body": name, "chat": thread})
        except (RuntimeError, asyncio.TimeoutError, ConnectionError) as e:
            print("notification failed:", e)

    async def tell(self, message, phones=None):
        """To every device, or to these. After an answer they all ask for the list again, or a chat would go on showing that it waits."""
        await self.pass_on(message, phones)
        if message.get("type") == "answered":
            await self.pass_on({"type": "relist"})

    async def pass_on(self, message, phones=None):
        for phone in list(self.phones if phones is None else phones):
            try:
                await phone.send_json(message)  # only puts it in that device's queue, see Phone
            except (ConnectionError, RuntimeError):
                self.phones.discard(phone)

    def answer_for(self, request, ok, text):
        method, params = request["method"], request["params"]
        if method in ("item/commandExecution/requestApproval", "item/fileChange/requestApproval"):
            return {"decision": "accept" if ok else "decline"}
        if method in ("execCommandApproval", "applyPatchApproval"):
            return {"decision": "approved" if ok else "denied"}
        if method == "mcpServer/elicitation/request":
            return {"action": "accept", "content": {}} if ok else {"action": "decline"}
        if method == "item/permissions/requestApproval":
            return {"permissions": params.get("permissions", {}) if ok else {}, "scope": "turn"}
        if method == "item/tool/requestUserInput":
            return asking.Asking.given(params, {"ok": ok, "text": text})
        return None


class Phone(web.WebSocketResponse):
    """The connection of one device. Messages wait in a queue of its own, in order: a phone that iOS has paused does not read,
    and the news for all other devices used to wait until its connection was given up."""
    MOST = 256 * 1024**2  # characters that may wait for a slow device

    def __init__(self, **more):
        super().__init__(**more)
        self.line, self.waiting, self.writer = asyncio.Queue(), 0, None

    async def send_json(self, data, *_, **__):
        if self.closed or self.writer and self.writer.done():
            raise ConnectionError("This device is gone.")
        text = json.dumps(data)
        if self.waiting + len(text) > self.MOST:
            self.writer.cancel()  # it connects again and gets the present state
            raise ConnectionError("This device does not keep up.")
        self.waiting += len(text)
        self.line.put_nowait(text)
        self.writer = self.writer or asyncio.create_task(self.write_on())

    async def write_on(self):
        try:
            while True:
                text = await self.line.get()
                await self.send_str(text)
                self.waiting -= len(text)
        except (ConnectionError, RuntimeError):
            pass  # the reader notices as well and cleans up
        finally:
            transport = self._req and self._req.transport
            if transport and not self.closed:
                transport.abort()


async def stop_helpers(thread):
    """A stopped chat takes its helpers along. Codex lets them go on, and one of them keeps the only model busy for everybody."""
    children, cursor = {}, None
    for _ in range(5):  # the newest 500 helpers; one that runs is among them
        got = await codex.call("thread/list", {"sourceKinds": ["subAgentThreadSpawn"], "modelProviders": ["llamacpp-local"], "limit": 100,
                                               "sortKey": "updated_at", "cursor": cursor})
        for t in got["data"]:
            children.setdefault(t.get("parentThreadId"), []).append(t)
        cursor = got.get("nextCursor")
        if not cursor:
            break
    family, seen = [thread], {thread}
    for parent in family:
        for t in children.get(parent, []):
            if t["id"] in seen:
                continue
            seen.add(t["id"])
            family.append(t["id"])
            turn = codex.turns.get(t["id"])
            if not turn and (t.get("status") or {}).get("type") == "active":
                last = (await codex.call("thread/turns/list", {"threadId": t["id"], "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"}))["data"]
                turn = last[0]["id"] if last and last[0]["status"] == "inProgress" else None
            if turn:
                try:
                    await codex.call("turn/interrupt", {"threadId": t["id"], "turnId": turn})
                except RuntimeError:  # it finished in the same moment
                    pass


def vapid():
    if not os.path.exists(VAPID):
        key = Vapid()
        key.generate_keys()
        private.write(VAPID, key.private_pem().decode())
    return Vapid.from_file(VAPID)


def send_push(subscription, message):
    """True if the phone is still subscribed."""
    try:
        webpush(subscription, json.dumps(message), vapid_private_key=vapid(), ttl=3600, timeout=15,
                vapid_claims={"sub": "mailto:onyx@example.com"})  # required, deliberately not a real address
    except WebPushException as e:
        status = getattr(e.response, "status_code", None)
        print("push failed:", status, getattr(e.response, "text", "")[:200])
        return status not in (404, 410)
    except OSError as e:
        print("push failed:", e)
    return True


async def push(message):
    subscriptions = load_state().get("push", [])
    kept = await asyncio.gather(*[asyncio.to_thread(send_push, s, message) for s in subscriptions])
    gone = [s["endpoint"] for s, keep in zip(subscriptions, kept) if not keep]
    if gone:
        state = load_state()
        state["push"] = [s for s in state.get("push", []) if s["endpoint"] not in gone]
        save_state(state)


async def push_key(request):
    public = vapid().public_key.public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    return web.json_response({"key": base64.urlsafe_b64encode(public).decode().rstrip("=")})


async def push_subscribe(request):
    body = await request.json()
    endpoint, keys = str(body.get("endpoint", "")), body.get("keys") or {}
    parts = urlsplit(endpoint)
    # only real push services, so this cannot be used to make the PC call other addresses
    if parts.scheme != "https" or not (parts.hostname or "").endswith(PUSH_SERVICES) or not keys.get("p256dh") \
            or not keys.get("auth"):
        return web.json_response({"error": "Not a push subscription."}, status=400)
    state = load_state()
    others = [s for s in state.get("push", []) if s["endpoint"] != endpoint]
    state["push"] = others[-4:] + [{"endpoint": endpoint, "keys": {k: str(keys[k]) for k in ("p256dh", "auth")}}]
    save_state(state)
    await push({"title": "Notifications are on", "body": "You will hear when a chat finishes or needs you."})
    return web.json_response({"ok": True})


codex = Codex()
last_model = {"name": "coding"}


async def unload_model():
    await pool.let_go()
    last_model["name"] = await asyncio.to_thread(models.current) or last_model["name"]
    await models.stop()
    await codex.tell(await model_state())


async def reload_model():
    if not codex.switching:
        await change_model(last_model["name"])


async def studio_tell(message):
    await codex.tell(message)
    if message["type"] == "imageDone":
        in_background(library.changed())


studio = images.Studio(os.path.join(WORKSPACE, "images", "studio"), UPLOADS, studio_tell,
                       lambda: bool(codex.switching) or pauses.at_work(), unload_model, reload_model,
                       lambda prompt, tell: lookup.look(codex.session, pool.server, prompt, tell))
library = files.Library(UPLOADS, studio, os.path.join(WORKSPACE, "images"),
                        os.path.join(WORKSPACE, "library", "library.json"), codex.tell)


chats = history.History(os.path.join(WORKSPACE, "library", "chat-media"), lambda: (library.uploads, studio.folder, library.extra),
                        lambda file: library.notes.get(file, {}))
COMPACT_PROMPT = personal.COMPACT


def personal_text(kind):
    """For the chats of other computers; homes.py adds it to their requests."""
    return personal.text(load_state(), kind)


def effort():
    with open(os.path.join(codex_server_args.HOME, ".codex", "local.config.toml"), "rb") as f:
        return codex_server_args.tomllib.load(f).get("model_reasoning_effort")


def nobody_needs_it():
    return not (codex.turns or codex.switching or codex.endings or codex.wanted or studio.job or studio.queue or studio.away
                or link.busy())


async def model_is_idle():
    return (await model_load()).get("busy") is False


def greeted(texts):
    """Puts the name into greetings that have a place for it. The model that wrote them never saw it."""
    name = personal.message(load_state())["name"]
    fill = lambda t: t.replace("{name}", name) if name else re.sub(r"\s+([?!.])", r"\1", re.sub(r",?\s*\{name\},?", "", t)).strip()
    return {**texts, "greetings": [t[:1].upper() + t[1:] for t in map(fill, texts["greetings"]) if t]}


async def first_ideas(mode):
    phones = [p for p in codex.phones if p.get("ideas") == mode]
    if phones:
        await codex.tell({"type": "ideas", "mode": mode, **greeted(pool.take(mode))}, phones)


pool = ideas.Pool(os.path.join(HOME, ".codex", "onyx-ideas.json"), "http://127.0.0.1:8081", nobody_needs_it,
                  lambda: codex.now or "chat", first_ideas)


def default_model():
    """chat, coding or last."""
    return load_state().get("defaultModel", "last")


async def load_default():
    """After a start of the server. 'Last used' only counts when the PC itself was just started."""
    state, want = load_state(), default_model()
    if want == "last":
        want = state.get("lastModel") if ctypes.windll.kernel32.GetTickCount64() < 15 * 60000 else None
    if want in models.available() and await asyncio.to_thread(models.current) not in (want, None) \
            and nobody_needs_it() and await model_is_idle():
        try:
            await change_model(want)
        except RuntimeError as e:
            print("default model:", e)


async def when_ready(want=None):
    """Waits for pictures being made, then for the chat model, or for the model this chat was started for."""
    while studio.job or studio.queue or codex.switching:
        await asyncio.sleep(1)
    await studio.bring_back()
    while codex.switching:
        await asyncio.sleep(1)
    while want and await asyncio.to_thread(models.current) != want:
        if codex.turns or codex.switching or studio.job or link.modelling() or await asyncio.to_thread(models.working):
            await asyncio.sleep(1)  # never interrupts a reply
        else:
            await change_model(want)


async def send_later(phone, thread, content, settings):
    try:
        await when_ready(codex.wanted.get(thread))
        codex.wanted.pop(thread, None)
        await codex.ready(thread)
        await undo_point(thread)
        await codex.turn(thread, content, **settings)
    except Exception as e:
        await phone.send_json({"type": "error", "message": str(e) or type(e).__name__})


def chat_folder():
    os.makedirs(CHATS, exist_ok=True)
    rules = os.path.join(CHATS, "AGENTS.md")
    if not os.path.exists(rules):  # yours to edit afterwards
        with open(rules, "w", encoding="utf-8") as f:
            f.write(CHAT_RULES)
    return CHATS


async def hand_over(phone, thread, to, mode):
    """The loaded model writes the brief inside the chat, then the other model starts from it."""
    async def note(stage, **more):
        await codex.tell({"type": "transfer", "threadId": thread, "stage": stage, **more})
    try:
        await when_ready()
        await note("Writing the handoff")
        codex.said.pop(thread, None)
        ending = codex.endings[thread] = asyncio.get_running_loop().create_future()
        await codex.ready(thread)
        await codex.turn(thread, [{"type": "text", "text": transfer.BRIEF}], **MODES["safe"])
        if await ending != "completed" or not codex.said.get(thread, "").strip():
            raise RuntimeError("The handoff was stopped, so nothing was transferred.")
        parts, cursor = [], None
        while True:  # a long chat is read in pages, so nothing else has to wait for it
            page = await codex.call("thread/turns/list", {"threadId": thread, "cursor": cursor, "limit": 100, "sortDirection": "desc", "itemsView": "full"})
            turns = page["data"][0 if parts else 1:][::-1]  # the newest turn is the request for the brief itself
            parts.append(await asyncio.to_thread(transfer.transcript, {"turns": turns}))
            cursor = page["nextCursor"]
            if not cursor:
                break
        folder, brief, chat = await asyncio.to_thread(transfer.write, codex.said[thread], "\n".join(parts[::-1]), PROJECTS)
        await note("Loading " + models.MODELS[to]["label"])
        if await asyncio.to_thread(models.current) != to:
            await change_model(to)
        cwd = folder if to == "coding" else chat_folder()
        new = (await codex.call("thread/start", {"cwd": cwd}))["thread"]
        codex.cwds[new["id"]] = cwd
        codex.loaded.add(new["id"])
        await remember_mode(new["id"], "full" if mode == "full" else "safe")
        where = "Build it in this folder." if to == "coding" else ""
        (codex.unasked.add if mode == "full" else codex.unasked.discard)(new["id"])
        await codex.turn(new["id"], [{"type": "text", "text": transfer.START.format(brief=brief, chat=chat, where=where)}],
                         **MODES["full" if mode == "full" else "safe"])
        await many.rename([(new["id"], os.path.basename(folder).replace("-", " ").capitalize())])
        await note("Done", to=new["id"])
    except Exception as e:
        codex.endings.pop(thread, None)
        await note("Failed", message=str(e) or type(e).__name__)


async def fork(phone, thread):
    """An exact copy. While a reply is running, up to the last finished turn."""
    await codex.ready(thread)
    settings = {"threadId": thread, "excludeTurns": True}
    if thread in codex.turns:
        newest = await codex.call("thread/turns/list", {"threadId": thread, "limit": 5, "sortDirection": "desc", "itemsView": "notLoaded"})
        done = next((t["id"] for t in newest["data"] if t["status"] != "inProgress"), None)
        if not done:
            raise RuntimeError("Wait for the first reply, then fork.")
        settings["lastTurnId"] = done
    old = (await codex.call("thread/read", {"threadId": thread}))["thread"]
    new = (await codex.call("thread/fork", settings))["thread"]
    name = (old.get("name") or old.get("preview") or "Chat").translate(private.MARKS).split("\n")[0].strip()[:70] + " (fork)"
    await many.rename([(new["id"], name)])
    codex.cwds[new["id"]] = new.get("cwd") or WORKSPACE
    codex.loaded.add(new["id"])
    if codex.usage.get(thread):
        codex.usage[new["id"]] = codex.usage[thread]
    brain.copied(thread, new["id"])
    if projects.of(thread):
        projects.join(new["id"], projects.of(thread)["id"])
        await projects.changed()
    mode = load_state().get("modes", {}).get(thread)
    if mode:
        await remember_mode(new["id"], mode)
    await codex.tell({"type": "relist"})
    await codex.tell({"type": "forked", "from": thread, "to": new["id"]}, [phone])


async def open_page(thread, limit):
    """The newest part of a chat, without waiting until Codex has loaded all of it."""
    page = asyncio.create_task(chats.page(codex.call, thread, None, limit))
    try:
        found = await codex.call("thread/read", {"threadId": thread})
    except RuntimeError as e:
        await asyncio.gather(page, return_exceptions=True)
        if "not loaded" in str(e):  # the apps start a new chat when they read "not found"
            raise RuntimeError("This chat was not found on the PC.")
        raise
    try:
        turns, earlier = await page
    except RuntimeError as e:
        if "ephemeral" in str(e):  # a temporary chat that has ended
            raise RuntimeError("This chat was not found on the PC.")
        if "not loaded" not in str(e) and "not materialized" not in str(e) and "first user message" not in str(e):
            raise
        turns, earlier = [], None  # nothing was said in it yet
    if thread not in codex.loaded:
        codex.load(thread)
    return {**found["thread"], "turns": turns}, earlier


async def remember_mode(thread, mode):
    """Every device shows the same access for a chat."""
    state = load_state()
    modes = state.setdefault("modes", {})
    if modes.get(thread) != mode:
        modes.pop(thread, None)
        modes[thread] = mode
        state["modes"] = dict(list(modes.items())[-300:])
        save_state(state)
        await codex.tell({"type": "mode", "threadId": thread, "mode": mode}, codex.watchers(thread))


async def other_kind(thread):
    """Chat or Coding, when this chat belongs to the one that is not set right now, else None. The two differ in their tools, and those come first in
    what the model reads: a long chat that goes on as the other kind is read again from its beginning, which takes many minutes."""
    now = await asyncio.to_thread(models.current)
    kind = load_state().get("kinds", {}).get(thread) or ("chat" if os.path.normcase(codex.cwds.get(thread, "")) == os.path.normcase(CHATS) else "coding")
    return kind if now and kind != now and await asyncio.to_thread(models.shared) else None


async def remember_kind(thread, kind=None):
    kind, state = kind or await asyncio.to_thread(models.current), load_state()
    kinds = state.setdefault("kinds", {})
    if kind and thread not in temp and kinds.get(thread) != kind:
        kinds.pop(thread, None)
        kinds[thread] = kind
        state["kinds"] = dict(list(kinds.items())[-300:])
        save_state(state)


def in_background(work):
    task = asyncio.create_task(work)
    codex.alerts.add(task)
    task.add_done_callback(codex.alerts.discard)


async def picture(request):
    path = studio.file(request.match_info["name"])
    if not path:
        raise web.HTTPNotFound()
    return web.FileResponse(path)

attempts = []  # times of wrong passcodes


def logged_in(request):
    token = request.cookies.get("session", "")
    return load_state()["sessions"].get(digest(token), 0) > time.time()


@web.middleware
async def guard(request, handler):
    if request.host not in HOSTS:
        raise web.HTTPForbidden(text="unknown host")
    origin = request.headers.get("Origin")
    if origin and origin.split("://", 1)[-1] != request.host:
        raise web.HTTPForbidden(text="wrong origin")
    if request.path.startswith(("/model/", "/link/")) and not link.allowed(request):
        raise web.HTTPUnauthorized()
    if request.path.startswith(("/image/", "/library/", "/media/")) or request.path in (
            "/ws", "/ended", "/transcribe", "/say", "/upload", "/stats", "/context", "/summary", "/push/key", "/push/subscribe", "/setup/ask"):
        if not logged_in(request):
            raise web.HTTPUnauthorized()
    response = await handler(request)
    if not response.prepared:
        response.headers["Content-Security-Policy"] = ("default-src 'self'; img-src 'self' data: blob:; "
                                                       "frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers.setdefault("Cache-Control", "no-store")
    return response


async def media(request):
    if link.owns(request.match_info["id"]):
        return await link.serve_media(request)
    return await chats.serve(request)


async def status(request):
    return web.json_response({"loggedIn": logged_in(request), "needsSetup": "hash" not in load_state(),
                              "power": "on" if "ONYX_SWITCH" in os.environ else None})  # None: nothing would be left to start it again


leaving = asyncio.Event()  # somebody pressed Shut down or Restart; switch.py starts it again
comes_back = False  # it was Restart
only_this = False  # only this program starts anew, the model stays loaded


def renew():
    global only_this
    if "ONYX_SWITCH" in os.environ:
        only_this = True
        leaving.set()


async def at_work():
    """The names of everything that a shutdown would cut off."""
    names = list(await chats_at_work())
    return names + ["A picture"] * bool(studio.job or studio.queue) + ["A chat of another computer"] * bool(link.busy_chats)


async def power(request):
    """Shut down: gives the memory and the graphics card back. `when`: "now" cuts off what is running, "done" waits for it, otherwise it only says what runs.
    With `restart` it comes back by itself."""
    global comes_back
    if not logged_in(request):
        raise web.HTTPUnauthorized()
    if "ONYX_SWITCH" not in os.environ:
        return web.json_response({"error": "Start Onyx once with phone.cmd on the PC first. Then it can be switched off and on from here."}, status=409)
    body = await request.json()
    if body.get("on") is not False:
        return web.json_response({"power": "on"})
    busy, when = await at_work(), body.get("when")
    if when not in ("now", "done"):
        return web.json_response({"power": "on", "busy": busy})

    comes_back = body.get("restart") is True

    async def leave():
        while when == "done" and await at_work():
            await asyncio.sleep(3)
        await asyncio.sleep(0.5)  # the answer to this request goes out first
        leaving.set()
    in_background(leave())
    return web.json_response({"power": "waiting" if busy and when == "done" else "closing", "restart": comes_back})


async def update(request):
    """GET: whether there is a newer Onyx. POST: installs it, and lets this one end when its chats are done."""
    if not logged_in(request):
        raise web.HTTPUnauthorized()

    def ready():
        async def leave():
            while await at_work():
                await asyncio.sleep(3)
            leaving.set()
        in_background(leave())
    if request.method == "POST":
        in_background(updates.install(ready))
    return web.json_response(await updates.look("now" in request.query))


async def login(request):
    body, state = await request.json(), load_state()
    attempts[:] = [t for t in attempts if t > time.time() - 600]
    if len(attempts) >= 5:
        return web.json_response({"error": "Too many tries. Wait 10 minutes."}, status=429)
    passcode = str(body.get("passcode", ""))
    if "hash" not in state:
        try:
            with open(SETUP, encoding="utf-8") as f:
                code = f.read().strip()
        except FileNotFoundError:
            code = ""
        if not code or not hmac.compare_digest(str(body.get("code", "")).strip().upper(), code):
            attempts.append(time.time())
            return web.json_response({"error": "Wrong setup code."}, status=403)
        if len(passcode) < 8:
            return web.json_response({"error": "Use at least 8 characters."}, status=400)
        state["salt"] = secrets.token_hex(16)
        state["hash"] = pass_hash(passcode, state["salt"])
        os.remove(SETUP)
    elif not hmac.compare_digest(pass_hash(passcode, state["salt"]), state["hash"]):
        attempts.append(time.time())
        return web.json_response({"error": "Wrong passcode."}, status=403)
    token = secrets.token_urlsafe(32)
    state["sessions"] = {k: v for k, v in state["sessions"].items() if v > time.time()}
    state["sessions"][digest(token)] = time.time() + 30 * 86400
    save_state(state)
    response = web.json_response({"ok": True})
    response.set_cookie("session", token, max_age=30 * 86400, httponly=True, secure=True, samesite="Strict")
    return response


async def transcribe(request):
    kind = request.content_type
    suffix = ".mp4" if "mp4" in kind else ".ogg" if "ogg" in kind else ".wav" if "wav" in kind else ".webm"
    fd, path = tempfile.mkstemp(suffix)
    with os.fdopen(fd, "wb") as f:
        f.write(await request.read())
    try:
        proc = await asyncio.create_subprocess_exec(
            sys.executable, os.path.join(ROOT, "desk_mcp.py"), "--transcribe", path,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, creationflags=subprocess.CREATE_NO_WINDOW,
            env={**os.environ, "PYTHONIOENCODING": "utf-8"})
        out, err = await asyncio.wait_for(proc.communicate(), 600)
        if proc.returncode:
            return web.json_response({"error": err.decode("utf-8", "replace")[-300:]}, status=500)
        return web.json_response({"text": out.decode("utf-8").strip()})
    finally:
        os.remove(path)


FILMS = (".mp4", ".mov", ".m4v", ".webm", ".mkv", ".avi", ".mp3", ".m4a", ".wav")  # these may be big


def keep_picture(raw):
    """Saves an uploaded picture as a JPEG of at most 1600 points and returns its name, width and height."""
    from PIL import Image, ImageOps
    os.makedirs(UPLOADS, exist_ok=True)
    name = secrets.token_hex(8) + ".jpg"
    path = os.path.join(UPLOADS, name)
    image = Image.open(io.BytesIO(raw))
    plain = image.format == "JPEG" and image.mode == "RGB" and max(image.size) <= 1600 and not image.getexif() and "icc_profile" not in image.info
    if plain:  # the app has made it small already
        image.load()  # a broken one is noticed here
        with open(path, "wb") as f:
            f.write(raw)
    else:
        image.draft("RGB", (1600, 1600))
        image = ImageOps.exif_transpose(image).convert("RGB")
        image.thumbnail((1600, 1600))
        image.save(path, quality=88)
    return name, image.width, image.height


async def upload(request):
    wanted = request.query.get("name")
    if wanted is not None:  # a document: stored as is, never opened or run here
        clean = re.sub(r"[^\w. ()-]", "_", os.path.basename(wanted.replace("\\", "/"))).strip(" .")[-80:] or "file"
        name = secrets.token_hex(3) + "-" + clean
        os.makedirs(UPLOADS, exist_ok=True)
        most = 1024**3 if os.path.splitext(clean)[1].lower() in FILMS else 25 * 1024**2
        path, size = os.path.join(UPLOADS, name), 0
        try:
            with open(path, "wb") as f:  # piece by piece: a video does not fit into memory
                async for piece in request.content.iter_chunked(1 << 20):
                    size += len(piece)
                    if size > most:
                        raise web.HTTPRequestEntityTooLarge(max_size=most, actual_size=size)
                    await asyncio.to_thread(f.write, piece)
        except BaseException:
            with contextlib.suppress(OSError):
                os.remove(path)
            raise
        library.note(name, name=os.path.basename(wanted.replace("\\", "/"))[-120:] or clean)
        in_background(library.changed())
        return web.json_response({"name": name})
    try:
        name, width, height = await asyncio.to_thread(keep_picture, await request.read())
    except Exception:  # broken, or far too big
        return web.json_response({"error": "That is not a picture I can read."}, status=400)
    title = os.path.splitext(os.path.basename(request.query.get("title", "").replace("\\", "/")))[0].strip()[:100]
    library.note(name, width=width, height=height, **({"name": title + ".jpg"} if title else {}))
    in_background(library.changed())
    return web.json_response({"name": name})


async def model_state():
    now = await asyncio.to_thread(models.current)
    if now and now != codex.now:
        codex.now = now
        state = load_state()
        if state.get("lastModel") != now:
            save_state({**state, "lastModel": now})
    return {"type": "model", "current": now, "available": models.available(), "switching": codex.switching, "percent": models.percent() if codex.switching else None}


async def chats_at_work(clear=False):
    """The names of the chats that really work now. A reply that ended without a word is forgotten here.
    `clear` also stops helpers whose own chat is not running: nobody sees them, but they keep the model busy."""
    lost = False
    for thread, turn in list(codex.turns.items()):
        if time.time() - codex.started.get(thread, 0) < 10:
            continue  # too new to be in the list below
        if thread in temp:
            continue  # Codex cannot list its turns
        try:
            last = (await codex.call("thread/turns/list", {"threadId": thread, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"}))["data"]
            alive = bool(last) and last[0]["status"] == "inProgress"
        except RuntimeError:  # deleted or archived meanwhile
            alive = False
        if not alive and codex.turns.get(thread) == turn:
            for kept in (codex.turns, codex.started, codex.doing):
                kept.pop(thread, None)
            lost = True
    if lost:
        await codex.tell({"type": "relist"})
    names, parents = [], {}
    if codex.turns:
        found = await codex.call("thread/list", {"sourceKinds": ["subAgentThreadSpawn"], "modelProviders": ["llamacpp-local"], "limit": 100, "sortKey": "updated_at"})
        parents = {t["id"]: t.get("parentThreadId") for t in found["data"]}
    for thread, turn in list(codex.turns.items()):
        if thread in parents:
            top, seen = thread, set()
            while parents.get(top) and top not in seen:
                seen.add(top)
                top = parents[top]
            if clear and top not in codex.turns:
                try:
                    await codex.call("turn/interrupt", {"threadId": thread, "turnId": turn})
                except RuntimeError:  # it finished in the same moment
                    pass
            elif not clear and top not in codex.turns:
                names.append("A helper")
            continue
        about = (await codex.call("thread/read", {"threadId": thread}))["thread"]
        names.append((about.get("name") or about.get("preview") or "A chat").translate(private.MARKS).split("\n")[0][:60])
    for thread in link.busy_chats:
        about = link.chats.get(thread, {}).get("thread", {})
        names.append((about.get("name") or about.get("preview") or "A chat").translate(private.MARKS).split("\n")[0][:60])
    return names


def other_codex():
    """Codex in a terminal window uses the same model, but its chats are not known here."""
    look = "@(Get-CimInstance Win32_Process -Filter \"Name='codex.exe'\" | Where-Object { $_.CommandLine -notmatch 'app-server|exec-server|mcp-server' }).Count"
    out = subprocess.run(["powershell", "-NoProfile", "-Command", look], capture_output=True, text=True, creationflags=subprocess.CREATE_NO_WINDOW).stdout
    return out.strip() not in ("", "0")


async def tell_percent():
    while codex.switching:
        await asyncio.sleep(2)
        if codex.switching and models.percent() is not None:
            await codex.tell(await model_state())


async def change_model(name, asked=False):
    """`asked`: somebody chose this model, so only a chat that really works, or a picture, is a reason to refuse."""
    if studio.job:
        raise RuntimeError("A picture is being made. Wait for it, or stop it, then switch.")
    if codex.switching:
        raise RuntimeError("Another model is being loaded. Wait a moment.")
    codex.switching = name
    try:
        at_work = await chats_at_work(clear=asked)
        if at_work:
            first, more = at_work[0], len(at_work) - 1
            raise RuntimeError(f"“{first}”" + (f" and {more} more are" if more else " is") + " still working. Stop it or wait, then switch.")
        if not asked and link.modelling():
            raise RuntimeError("The model is still working for another computer.")
        studio.away = False
        await codex.tell(await model_state())
        await pool.let_go()
        if asked:
            for _ in range(12):  # what was just stopped needs a moment
                if not await asyncio.to_thread(models.working):
                    break
                await asyncio.sleep(0.5)
            else:
                if await asyncio.to_thread(other_codex):
                    raise RuntimeError("Codex in a terminal window is using the model. Stop it there, then switch.")
        in_background(tell_percent())
        await models.switch(name, force=asked)
    finally:
        codex.switching = None
        await codex.tell(await model_state())
    in_background(read_ahead())


async def read_ahead():
    """The model reads what every new chat begins with, so the first answer does not wait for that."""
    try:
        async with codex.session.get(f"http://127.0.0.1:{RELAY}/ready", params={"think": brain.default()}, timeout=aiohttp.ClientTimeout(total=15)) as reply:
            await reply.read()
    except (aiohttp.ClientError, asyncio.TimeoutError):
        pass


async def library_search(phone, msg):
    try:
        answer = await library.search(msg.get("query"), msg.get("seq"))
    except Exception as e:  # the devices still find names by themselves
        print("search:", type(e).__name__, e)
        answer = {"type": "libraryResults", "seq": msg.get("seq"), "query": str(msg.get("query", ""))[:300], "items": [], "indexing": 0}
    await codex.tell(answer, [phone])


async def content_of(thread, msg):
    """What a device sends, as Codex wants it: text, pictures and files. Files are named by their ids, never by a path."""
    text = str(msg.get("text", "")).strip()
    paths = [os.path.join(UPLOADS, os.path.basename(str(n))) for n in msg.get("files", [])[:4]]
    picked = await library.chosen(msg.get("library"))
    paths += [i["path"] for i in picked if i["kind"] == "file"]
    again = [chats.items[m] for m in msg.get("media", [])[:8] if isinstance(m, str) and m in chats.items]  # already in a chat
    again = [i for i in again if os.path.isfile(i["path"])]
    paths += [i["path"] for i in again if i["kind"] == "file"]
    shown = [os.path.join(UPLOADS, os.path.basename(str(n))) for n in msg.get("images", [])[:4]] + [i["path"] for i in picked + again if i["kind"] == "image"]
    copied = {} if thread in temp else await projects.keep(thread, paths + shown)
    attached = "\n".join("Attached file: " + copied.get(p, p) for p in paths if os.path.isfile(p))
    text = "\n\n".join(filter(None, [text, attached]))
    content = [{"type": "text", "text": text}] if text else []
    for name in msg.get("images", [])[:4]:
        path = os.path.join(UPLOADS, os.path.basename(str(name)))
        if os.path.isfile(path):
            content.append({"type": "localImage", "path": path})
            paths.append(path)
    content += [{"type": "localImage", "path": i["path"]} for i in picked if i["kind"] == "image"]
    content += [{"type": "localImage", "path": i["path"]} for i in again if i["kind"] == "image"]
    if content and isinstance(msg.get("skills"), list):
        content += await skilled.content(msg["skills"])
    if thread in temp:
        temp.uses(thread, msg)
        return content
    for path in paths:  # the library shows which chat something was last used in
        library.note(os.path.basename(path), thread=thread)
    for i in picked:
        library.note(i["file"], thread=thread)
    if paths or picked:
        in_background(library.changed())
    return content


async def send_content(phone, thread, content, msg):
    await brain.sending(thread, content, msg)
    titles.sending(thread, content)
    full = msg.get("mode") == "full"
    await remember_mode(thread, "full" if full else "safe")
    settings = dict(MODES["full" if full else "safe"])
    folder = projects.folder(thread)
    if folder:  # the chat may have been moved into the project later
        settings["cwd"] = codex.cwds[thread] = folder
    (codex.unasked.add if full else codex.unasked.discard)(thread)
    if not full and broad(codex.cwds.get(thread, WORKSPACE)) or full and rights.limited():  # then Codex shows each command here first
        settings["approvalPolicy"] = "untrusted"
    note = spoken(msg)  # such a note stays with the chat until the next one, so an empty list takes the last one away
    settings["additionalContext"] = {"onyx-reflex": {"kind": "application", "value": note}} if note else {}
    if phone.pop("picked", None) == thread:
        await remember_kind(thread)  # changed by hand while looking at this chat
    want = None if thread in codex.turns or studio.away or codex.switching or thread in codex.wanted else await other_kind(thread)
    if want and nobody_needs_it():
        await change_model(want)  # takes no time
    elif want and codex.turns:
        await phone.send_json({"type": "error", "message": "Your message is next, after the chat that is still working."})
        codex.wanted[thread] = want
        return in_background(send_later(phone, thread, content, settings))
    if studio.away or codex.switching or thread in codex.wanted:
        await phone.send_json({"type": "error", "message": "Loading the model. Your message is next."})
        in_background(send_later(phone, thread, content, settings))
    else:
        await codex.ready(thread)
        if thread in codex.turns:  # the AI reads it at its next step and takes it into what it is doing
            if await lineup.join(phone, thread, content, msg):
                return
        await undo_point(thread)
        await codex.turn(thread, content, **settings)


async def undo_point(thread):
    """The files as they are now, so that this message can be undone. Only for the coder."""
    if thread not in temp and codex.now == "coding":
        await points.before(thread)


def full_computers():
    chats = link.chats
    return ["pc" for t in codex.turns if t in codex.unasked] + [chats[t]["home"] for t in link.busy_chats if chats.get(t, {}).get("mode") == "full"]


CAREFUL = "Ask me before anything is sent, bought, posted or deleted."


def spoken(msg):
    """What Reflex did before it passed the words on: for the AI, not for the chat on the screen."""
    said = msg.get("reflex")
    if not isinstance(said, dict):
        return None
    did = "; ".join(str(d)[:120] for d in (said.get("did") if isinstance(said.get("did"), list) else [])[:12])
    parts = ["The user spoke this message."]
    if did:
        parts.append(f"While they spoke, these parts of it were already done on their computer, so do not do them again: {did}.")
    if said.get("careful"):
        parts.append("Ask the user before anything is sent, bought, posted or deleted.")
    return " ".join(parts)


async def handle(phone, msg):
    temp.check(msg.get("op"), msg.get("threadId"))
    if msg.get("op") in ("send", "edit") and msg.get("threadId"):
        places.sent(phone, str(msg["threadId"]))
    if msg.get("op") == "send" and msg.get("threadId"):
        browser.asked(str(msg["threadId"]), str(msg.get("text", ""))[:4000])
    if msg.get("op") == "send" and isinstance(msg.get("reflex"), dict) and msg.get("threadId") in link.chats and msg["reflex"].get("careful"):
        msg["text"] = f"{msg.get('text', '')}\n\n{CAREFUL}"  # a chat of another computer gets only the text
    if msg.get("temporary"):
        msg.pop("home", None)  # these chats are on the PC
    if await pauses.handle(phone, msg) or await places.handle(phone, msg) or await lineup.handle(phone, msg) or await many.handle(phone, msg) or await safe.handle(phone, msg) or await browser.handle(phone, msg) or await bench.handle(phone, msg):
        return
    if await apps.handle(phone, msg) or await skilled.handle(phone, msg) or await points.handle(phone, msg) or await shows.handle(phone, msg) or await plans.handle(phone, msg) or await work.handle(phone, msg) or await projects.handle(phone, msg) or await study.handle(phone, msg):
        return
    if await control.handle(phone, msg) or await link.handle(phone, msg) or await brain.handle(phone, msg):
        return
    op, thread = msg.get("op"), msg.get("threadId")
    if op == "list":
        theirs, before = link.cursor(msg.get("cursor"))
        search = str(msg.get("search") or "").strip()[:200]
        found, following = await keeper.listing(theirs, search)
        waiting = [r["params"].get("threadId") for r in codex.requests.values()]
        extra = {k: msg[k] for k in ("cursor", "search") if msg.get(k)}  # so a device knows which question this answers
        listed = link.merged({"type": "threads", "threads": found, "busy": [t for t in codex.turns if t not in temp or t == phone.get("thread")], "waiting": [t for t in waiting if t not in temp],
                                           "unread": list(codex.unread), "next": following, **extra}, before, search)
        if search and "cursor" not in extra:
            listed = await titles.search(listed, search)
        if not extra:
            listed = await keeper.with_pinned(listed)
        if "cursor" not in extra:
            await phone.send_json(keeper.pins_message())
            await phone.send_json(projects.message())
        await phone.send_json(listed)
        await phone.send_json(await model_state())
    elif op == "dirs":
        await phone.send_json({"type": "dirs", **folders(str(msg.get("path", "")))})
    elif op == "models":
        await picks.heard(phone, msg)
    elif op == "model" and msg.get("name") in models.available():
        codex.wanted.clear()
        await change_model(msg["name"], asked=True)
        phone["picked"] = phone.get("thread")
    elif op == "settings":
        if msg.get("defaultModel") in ("chat", "coding", "last"):
            save_state({**load_state(), "defaultModel": msg["defaultModel"]})
            await codex.tell(settings_message())
        elif msg.get("voice") in speak.PEOPLE:
            save_state({**load_state(), "voice": msg["voice"]})
            await codex.tell(settings_message())
        elif isinstance(msg.get("rights"), dict):
            wanted = msg["rights"].pop("admin", None)
            if rights.set(msg["rights"]):
                await codex.tell(settings_message())
            if wanted in ("off", "ask", "free") and wanted != admins.level:
                in_background(admins.choose(phone, wanted))  # Windows may have to ask at the PC first
        else:
            await phone.send_json(settings_message())
    elif op == "ideas":
        mode = msg.get("mode") if msg.get("mode") in ideas.MODES else codex.now or "chat"
        phone["ideas"] = mode  # gets the first ones as soon as they are written
        await phone.send_json({"type": "ideas", "mode": mode, **greeted(pool.take(mode))})
    elif op in ("open", "new"):
        want, more = None, {}
        limit = msg.get("limit") if op == "open" else None
        if op == "open" and thread in temp:
            result = {"thread": temp.opened(thread)}
            result["thread"]["turns"] = await asyncio.to_thread(chats.turns, result["thread"]["turns"], thread)
        elif limit:
            opened, earlier = await open_page(thread, limit)
            result, more = {"thread": opened}, {"earlier": earlier}
        elif op == "open":
            result = await codex.call("thread/resume", {"threadId": thread})
            codex.loaded.add(thread)
            result["thread"]["turns"] = await asyncio.to_thread(chats.turns, result["thread"].get("turns", []), thread)
        else:
            alone = msg.get("temporary") is True
            now, want = codex.switching or await asyncio.to_thread(models.current), "chat" if alone else default_model()
            want = want if want in models.available() and want != now else None
            usual = chat_folder() if (want or now) == "chat" else WORKSPACE
            project = projects.get(msg["project"]) if msg.get("project") and not alone else None
            cwd = os.path.abspath(project["folder"] if project else not alone and msg.get("cwd") or usual)
            if not os.path.isdir(cwd):
                raise RuntimeError("That folder does not exist.")
            result = await codex.call("thread/start", {"cwd": cwd, **({"ephemeral": True} if alone else {})})
            codex.loaded.add(result["thread"]["id"])
            if alone:
                temp.add(result["thread"])
                result["thread"]["name"] = temporary.NAME
            else:
                await remember_kind(result["thread"]["id"], want or now)
            if project:
                projects.join(result["thread"]["id"], project["id"])
                await projects.changed()
            if not want:
                in_background(read_ahead())
        thread = result["thread"]["id"]
        codex.unread.discard(thread)
        phone["thread"] = None
        phone.pop("picked", None)
        if want:
            at_work = await chats_at_work()
            free = not (at_work or codex.switching or codex.endings or studio.job or studio.queue)
            codex.wanted[thread] = want
        codex.cwds[thread] = result["thread"].get("cwd") or WORKSPACE
        if thread in temp:
            more["temporary"] = True
        await phone.send_json({"type": "thread", "thread": result["thread"], **more, "busy": thread in codex.turns,
                               "usage": codex.usage.get(thread), "mode": load_state().get("modes", {}).get(thread), "think": brain.think(thread)})
        running = [codex.live_message(k, v) for k, v in codex.tails.items() if k[0] == thread]
        phone["thread"] = thread  # from here on live output goes to this device too
        for message in running:
            await phone.send_json(message)
        await phone.send_json(lineup.message(thread))
        await brain.show_lines(thread, [phone])
        await phone.send_json(points.message(thread))
        await phone.send_json(work.message(thread))
        await phone.send_json(study.message(thread))
        await phone.send_json(asks.message(thread))
        for request in list(codex.requests.values()):
            if request["params"].get("threadId") == thread:
                await phone.send_json({"type": "ask", **request})
        if want and free:
            codex.wanted.pop(thread, None)
            await change_model(want, asked=True)
        elif want:
            why = f"“{at_work[0]}” is still working" if at_work else "A picture is being made" if studio.job or studio.queue else "Another model is being loaded"
            await phone.send_json({"type": "error", "message": f"{why}. This chat gets the {want} model right after."})
    elif op == "send":
        if thread in keeper.editing:
            raise RuntimeError("A message of this chat is being changed on another device.")
        await study.sending(thread, msg)
        try:
            content = await content_of(thread, msg)
            if content:
                await keeper.used(thread)
                await send_content(phone, thread, content, msg)
            else:
                await study.failed(thread)
        except Exception:
            await study.failed(thread)
            raise
    elif op == "edit":
        await keeper.edit(phone, msg)
    elif op == "pin":
        await keeper.pin(msg)
    elif op in ("delete", "archive") and thread in temp:
        await temp.end(thread)
    elif op == "delete" and thread:
        in_background(later(phone, keeper.delete(thread)))  # the device can go on meanwhile
    elif op in ("signinInput", "signinDone"):
        await browser.accounts(phone, msg)
    elif op in ("signins", "signin", "signout"):
        in_background(later(phone, browser.accounts(phone, msg)))
    elif op == "earlier":
        cursor = msg.get("cursor")
        turns, earlier = await chats.page(codex.call, thread, str(cursor) if cursor else None, msg.get("limit") or 30)
        await phone.send_json({"type": "earlier", "threadId": thread, "cursor": cursor, "turns": turns, "earlier": earlier})
    elif op == "output":
        text = temp.output(thread, msg.get("itemId")) if thread in temp else await chats.output(codex.call, thread, msg.get("itemId"))
        await phone.send_json({"type": "output", "threadId": thread, "itemId": msg.get("itemId"), "output": text})
    elif op == "fork":
        await fork(phone, thread)
    elif op == "export" and thread:
        in_background(later(phone, export(phone, thread)))
    elif op == "personal":
        await phone.send_json(personal.message(load_state()))
    elif op == "personalSet":
        before = load_state()
        now = personal.clean({**personal.message(before), **{k: v for k, v in msg.items() if k in personal.LIMITS}})
        if any(now.values()) or "personal" in before:
            save_state({**before, "personal": now})
        await codex.tell(personal.message(load_state()))
    elif op == "transfer" and msg.get("to") in models.available():
        if thread in codex.turns or thread in codex.endings:
            raise RuntimeError("Wait for the reply to finish, then transfer.")
        in_background(hand_over(phone, thread, msg["to"], msg.get("mode")))
    elif op == "images":
        await phone.send_json(studio.state())
    elif op == "imagine":
        picked = await library.chosen(msg.get("library"))
        if any(i["kind"] != "image" for i in picked):
            raise RuntimeError("Pick a picture to start from.")
        await studio.add(msg, picked[0] if picked else None)
    elif op == "imagineStop":
        await studio.cancel(msg.get("id"))
    elif op == "imageRemove":
        await studio.remove(str(msg.get("id")))
        await library.changed()
    elif op == "library":
        await phone.send_json(await library.message())
        library.finder.wake()
    elif op == "librarySearch":
        in_background(library_search(phone, msg))  # typing goes on while it looks
    elif op == "libraryRemove":
        await library.remove(msg.get("id"))
    elif op == "mode" and thread and msg.get("mode") in MODES:
        (codex.unasked.add if msg["mode"] == "full" else codex.unasked.discard)(thread)  # counts for a running reply too
        await remember_mode(thread, msg["mode"])
    elif op == "compact":
        if thread in codex.turns or codex.switching:
            raise RuntimeError("Wait for the chat to finish first.")
        await codex.ready(thread)
        await codex.call("thread/compact/start", {"threadId": thread})
    elif op == "visible":
        (codex.visible.add if msg.get("on") else codex.visible.discard)(phone)
    elif op == "seen":
        codex.unread.discard(thread)
        await codex.tell({"type": "relist"})
    elif op == "archive" and thread and thread not in codex.turns:
        await codex.call("thread/archive", {"threadId": thread})
        keeper.forget({thread})
        keeper.save()
        await codex.tell({"type": "archived", "threadId": thread})
    elif op == "stop" and thread:
        if thread in codex.turns:
            await codex.call("turn/interrupt", {"threadId": thread, "turnId": codex.turns[thread]})
        await stop_helpers(thread)
    elif op == "answer":
        request = codex.requests.pop(str(msg.get("key")), None)
        if request:
            card = request["method"] == QUESTION
            result = asks.given(request["params"], msg) if card else codex.answer_for(request, msg.get("ok") is True, str(msg.get("text", "")))
            if result is not None:
                await codex.ws.send_json({"id": request["id"], "result": result})
            if card:
                await asks.answered(request["params"], result)
            await codex.tell({"type": "answered", "key": request["key"]})


async def export(phone, thread):
    """The whole chat as a Markdown file in the library."""
    if thread in link.chats:
        raise RuntimeError("Only chats that run on the PC can be saved as a file.")
    if thread in temp:
        raise RuntimeError("A temporary chat is not saved.")
    about = (await codex.call("thread/read", {"threadId": thread}))["thread"]
    title = (about.get("name") or about.get("preview") or "Chat").translate(private.MARKS).split("\n")[0].strip()[:60]
    parts, cursor = [], None
    while True:
        page = await codex.call("thread/turns/list", {"threadId": thread, "cursor": cursor, "limit": 100, "sortDirection": "desc", "itemsView": "full"})
        parts.append(await asyncio.to_thread(transfer.transcript, {"turns": page["data"][::-1]}))
        cursor = page["nextCursor"]
        if not cursor:
            break
    name = secrets.token_hex(3) + "-" + (re.sub(r"[^\w. ()-]", "_", title).strip(" .") or "chat") + ".md"
    os.makedirs(UPLOADS, exist_ok=True)
    with open(os.path.join(UPLOADS, name), "w", encoding="utf-8", newline="\n") as f:
        f.write(f"# {title}\n\n" + "\n".join(parts[::-1]))
    library.note(name, name=title + ".md", thread=thread)
    await library.changed()
    item = next((i for i in (await library.items()).values() if i["file"] == name), None)
    await phone.send_json({"type": "exported", "threadId": thread, "name": title + ".md", "id": item and item["id"]})


async def later(phone, work):
    """Work that takes a moment, with its reason told to the device when it fails."""
    try:
        await work
    except Exception as e:
        await codex.tell({"type": "error", "message": str(e) or type(e).__name__}, [phone])


async def websocket(request):
    phone = Phone(heartbeat=30, max_msg_size=32 * 1024**2)
    phone["here"] = request.host == f"127.0.0.1:{PORT}" and request.remote == "127.0.0.1"
    phone["native"] = "Origin" not in request.headers
    phone["mark"] = request.query.get("device", "")[:64]  # only for /ended; "device" is the computer it registers as, see homes.py
    await phone.prepare(request)
    codex.phones.add(phone)
    try:
        await phone.send_json(settings_message())
        if not phone["native"]:  # the apps get it with their vault
            await safe.late(phone)
        else:
            await phone.send_json(work.at_work())
            await phone.send_json(pauses.message(phone))
            await phone.send_json(pauses.first_message())
        await phone.send_json(browser.browsing())
        for message in lineup.all(phone):
            await phone.send_json(message)
        asking = [m for m in [{"type": "ask", **r} for r in codex.requests.values()] + [control.shown(a) for a in control.asks.values()]
                  + [link.ask_message(a) for a in link.asks.values()] if m["params"].get("threadId") not in temp]
        await phone.send_json({"type": "openAsks", "keys": [m["key"] for m in asking]})
        for message in asking:  # of every chat: the apps show them in front of whatever is open
            await phone.send_json(message)
        async for raw in phone:
            if not logged_in(request):
                break
            try:
                await handle(phone, json.loads(raw.data))
            except Exception as e:  # show the reason on the phone instead of dropping the connection
                await phone.send_json({"type": "error", "message": str(e) or type(e).__name__})
    finally:
        if phone.writer:
            phone.writer.cancel()
        codex.phones.discard(phone)
        codex.visible.discard(phone)
        safe.gone(phone)
        places.gone(phone)
        bench.leave(phone)
        await browser.gone(phone)
        await link.gone(phone)
    return phone


cpu_last = [0, 0]  # idle and total time at the previous reading
stats_cache = {"at": 0, "data": {}}


def pc_load():
    """CPU and memory from Windows itself."""
    class Memory(ctypes.Structure):
        _fields_ = [("length", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [
            (n, ctypes.c_ulonglong) for n in ("total", "free", "a", "b", "c", "d", "e")]
    memory = Memory(length=ctypes.sizeof(Memory))
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(memory))
    times = [ctypes.c_ulonglong() for _ in range(3)]  # idle, kernel (includes idle), user
    ctypes.windll.kernel32.GetSystemTimes(*[ctypes.byref(t) for t in times])
    idle, total = times[0].value, times[1].value + times[2].value
    spent, resting = total - cpu_last[1], idle - cpu_last[0]
    cpu = 100 * (1 - resting / spent) if cpu_last[1] and spent else None
    cpu_last[:] = idle, total
    return {"cpu": cpu, "ramUsed": (memory.total - memory.free) / 2**30, "ramTotal": memory.total / 2**30}


def gpu_load():
    try:
        out = subprocess.run(["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw",
                              "--format=csv,noheader,nounits"], capture_output=True, text=True, timeout=5,
                             creationflags=subprocess.CREATE_NO_WINDOW).stdout.splitlines()[0]
        return dict(zip(("gpu", "vramUsed", "vramTotal", "temperature", "power"), (float(v) for v in out.split(","))))
    except (OSError, ValueError, IndexError, subprocess.TimeoutExpired):
        return {}


async def model_load():
    """Only counts from the model server, never the chat text."""
    try:
        async with codex.session.get("http://127.0.0.1:8081/slots", timeout=aiohttp.ClientTimeout(total=3)) as reply:
            slots = await reply.json()
            slot = next((s for s in slots if s.get("is_processing")), slots[0])
        if "phase" in slot:  # PolyStrata tells the rest elsewhere
            async with codex.session.get("http://127.0.0.1:8081/status", timeout=aiohttp.ClientTimeout(total=3)) as reply:
                now = await reply.json()
            return {"busy": bool(slot.get("is_processing")), "task": 0, "generated": now.get("generated") or 0}
        token = (slot.get("next_token") or [{}])[0]
        return {"busy": bool(slot.get("is_processing")), "task": slot.get("id_task"),
                "generated": token.get("n_decoded", 0)}
    except (aiohttp.ClientError, asyncio.TimeoutError, ValueError, IndexError, KeyError):
        return {}


async def stats(request):
    if time.time() - stats_cache["at"] > 1:
        gpu, pc = await asyncio.gather(asyncio.to_thread(gpu_load), asyncio.to_thread(pc_load))
        stats_cache.update(at=time.time(), data={**gpu, **pc, **await model_load()})
    response = web.json_response(stats_cache["data"])
    return response


def compacts_at():
    """Codex compacts at its configured limit, but never later than 90% of the window."""
    with open(os.path.join(codex_server_args.HOME, ".codex", "local.config.toml"), "rb") as f:
        profile = codex_server_args.tomllib.load(f)
    limits = [profile.get("model_auto_compact_token_limit"), (profile.get("model_context_window") or 0) * 9 // 10]
    return min((n for n in limits if n), default=None), profile.get("model_context_window")


def settings_message():
    return {"type": "settings", "defaultModel": default_model(), "rights": {**rights.all(), "admin": admins.level}, "voice": load_state().get("voice", "female"), **brain.settings()}


speak.chosen = lambda: load_state().get("voice", "female")


async def summary(request):
    """A short overview for widgets."""
    listed, _ = await keeper.listing(None, "")
    chats = sorted([c for c in listed if c["id"] not in link.chats] + [c["thread"] for c in link.chats.values() if not c["thread"].get("hidden")],
                   key=lambda c: c.get("updatedAt") or 0, reverse=True)
    titles = {c["id"]: (c.get("name") or c.get("preview") or "New chat").translate(private.MARKS).split("\n")[0][:60] for c in chats}
    running = [{"threadId": t, "title": titles[t], "doing": pauses.doing(t),
                "startedAt": int(codex.started.get(t, time.time())), "percent": None, "minutesLeft": None}
               for t in codex.turns if t in titles]
    for t in link.busy_chats:
        if t in link.chats:
            running.append({"threadId": t, "title": titles[t], "doing": pauses.doing(t),
                            "startedAt": int(codex.started.get(t) or link.chats[t]["thread"].get("updatedAt") or time.time()),
                            "percent": None, "minutesLeft": None})
    for job in ([studio.job] if studio.job else []) + studio.queue:
        known = studio.times.get(job.get("kind") or ("edit" if job["source"] else "new"))  # measured on earlier pictures
        seconds = (known["start"] + images.STEPS * known["step"] + known["end"]) * (1 - job["percent"] / 100) if known else None
        running.append({"threadId": None, "title": (job["prompt"] or "Changed picture")[:60], "doing": job["stage"],
                        "startedAt": int(job["added"]), "percent": job["percent"],
                        "minutesLeft": round(seconds / 60, 1) if seconds and job is studio.job else None})
    waiting = []
    for r in [*codex.requests.values(), *link.asks.values(), *control.asks.values()]:
        p = r["params"]
        what = p.get("command") or p.get("message") or p.get("reason") or " ".join(q["question"] for q in p.get("questions") or []) or "A question for you"
        waiting.append({"threadId": p.get("threadId"), "title": titles.get(p.get("threadId"), "Chat"),
                        "headline": " ".join(what if isinstance(what, list) else str(what).split())[:100]})
    recent = [{"threadId": c["id"], "title": titles[c["id"]], "at": int(c.get("updatedAt") or c.get("createdAt") or 0)} for c in chats[:8]]
    thread = next((r["threadId"] for r in running if r["threadId"]), recent[0]["threadId"] if recent else None)
    full = await context_of(thread) if thread else {"used": 0, "window": 0, "compactsAt": None}
    now = codex.switching or codex.now
    return web.json_response({"model": models.MODELS[now]["label"] if now in models.MODELS else "", "online": True, "running": running,
                              "waiting": waiting, "recent": recent, "idea": pool.peek(codex.now or "chat"),
                              "context": {"threadId": thread, **{k: full[k] for k in ("used", "window", "compactsAt")}}})


async def context(request):
    return web.json_response(await context_of(request.query.get("threadId", "")))


async def context_of(thread):
    """What fills a chat's context. The relay sees every request and keeps only the counts."""
    try:
        async with codex.session.get(f"http://127.0.0.1:{RELAY}/context", params={"thread": thread},
                                     timeout=aiohttp.ClientTimeout(total=5)) as reply:
            counted = await reply.json(content_type=None)
    except (aiohttp.ClientError, asyncio.TimeoutError, ValueError):
        counted = {"used": 0, "parts": []}
    limit, window = await asyncio.to_thread(compacts_at)
    window = (codex.usage.get(thread) or {}).get("modelContextWindow") or (window or 0) * 95 // 100
    return {"window": window, "used": counted["used"], "compactsAt": limit, "parts": counted["parts"]}


async def ended(request):
    """Answers as soon as one of these chats does not work any more. iOS keeps waiting for this while the app itself is paused, and wakes the app
    then, so that its Live Activity can end. The same when the app has not been connected for a minute, so that its card gets news and the app a
    new chance to stay awake; not more often than every two minutes, or iOS would hold it back. The blanks keep the connection open."""
    device, silent = request.query.get("device", "")[:64], 0
    watched = set(request.query.get("chats", "").split(",")[:20]) - {""}
    response = web.StreamResponse(headers={"Content-Type": "text/plain", "Cache-Control": "no-store"})
    await response.prepare(request)
    await response.write(b" ")
    for second in range(6 * 3600):
        if watched - set(codex.turns) - link.busy_chats:
            break
        silent = 0 if not device or any(p.get("mark") == device for p in codex.phones) else silent + 1
        if silent > 60 and second > 120:
            break
        if second % 20 == 19:
            await response.write(b" ")
        await asyncio.sleep(1)
    await response.write(b"look")
    return response


def page(name):
    async def serve(request):
        return web.FileResponse(os.path.join(HERE, name))
    return serve


def ensure_relay():
    """The relay stands between Codex and the model. Starts it only when nothing answers on its port."""
    try:
        socket.create_connection(("127.0.0.1", RELAY), timeout=2).close()
    except OSError:
        pythonw = os.path.join(HOME, r"AppData\Local\Programs\Python\Python311\pythonw.exe")
        pythonw = pythonw if os.path.exists(pythonw) else os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
        subprocess.Popen([pythonw, os.path.join(ROOT, "codex_proxy.py")], creationflags=subprocess.CREATE_NO_WINDOW)


async def main():
    global picks, link, control, keeper, brain, safe, browser, temp, lineup, apps, skilled, points, places, shows, plans, titles, admins, study, work, rights, projects, many, bench, pauses, asks
    temp = temporary.Temporary(sys.modules[__name__])
    # finds things by what is in them; library.changed() tells it about news
    search = library.finder = finder.Finder(library, studio, os.path.dirname(library.index),
                                            lambda: bool(codex.turns or codex.switching or studio.job))
    link = homes.Homes(sys.modules[__name__])
    control = devices.Control(link)
    keeper = keeping.Keeper(sys.modules[__name__])
    chats.versions = keeper.of
    brain = brains.Brain(sys.modules[__name__])
    lineup = waiting.Line(sys.modules[__name__])
    own = os.path.join(HOME, ".codex")
    apps = connectors.Connectors(sys.modules[__name__], os.path.join(own, "onyx-connectors.json"))
    skilled = skills.Skills(sys.modules[__name__], os.path.join(own, "onyx-skills"), os.path.join(os.path.dirname(HERE), "onyx-skills"))
    rights = permissions.Rights(sys.modules[__name__], lambda thread: control.full_chat(work.root(thread)))
    work = working.Work(sys.modules[__name__], os.path.join(own, "onyx-work.json"))
    projects = grouping.Projects(sys.modules[__name__], os.path.join(own, "onyx-projects.json"))
    many = together.Many(sys.modules[__name__])
    bench = benches.Bench(sys.modules[__name__])
    points = undo.Undo(sys.modules[__name__], os.path.join(own, "onyx-undo"))
    places = where.Where(sys.modules[__name__])
    pauses = pausing.Pauses(sys.modules[__name__])
    admins = admin.Admin(sys.modules[__name__], os.path.join(own, "onyx-admin"))
    titles = talks.Talks(sys.modules[__name__], os.path.join(own, "onyx-chat-search.db"), os.path.join(os.environ.get("CODEX_HOME") or own, "sessions"), link.copies.folder)
    asks = asking.Asking(sys.modules[__name__], os.path.join(own, "onyx-answers.json"))
    chats.answers = asks.insert
    plans = schedule.Schedule(sys.modules[__name__], os.path.join(own, "onyx-schedule.json"))
    study = research.Research(sys.modules[__name__], os.path.join(own, "onyx-research.json"))
    chats.found, chats.hide = brain.found, study.turns
    token = secrets.token_urlsafe(32)
    private.write(WS_TOKEN, token)  # a new one at every start
    if os.path.exists(STATE):  # an older file gets its permissions now, its text stays as it is
        with open(STATE, encoding="utf-8") as f:
            known = f.read()
        private.write(STATE, known)
    if "hash" not in load_state() and not os.path.exists(SETUP):  # the setup page may have made one already
        alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
        private.write(SETUP, "".join(secrets.choice(alphabet) for _ in range(8)))
    if PORT == 8787:
        await asyncio.to_thread(ensure_relay)
    log = open(os.path.join(ROOT, "phone-codex-server.log"), "wb")
    server = subprocess.Popen(
        codex_server_args.command(f"ws://127.0.0.1:{CODEX_PORT}", "--ws-auth", "capability-token",
                                  "--ws-token-sha256", digest(token), "-c", "shell_environment_policy.exclude=" + json.dumps(HIDDEN), *control.codex_args(), "-c", "tools.update_plan={enabled=true}", "-c", "mcp_servers.desk.tools.watch_video.approval_mode=\"approve\"", *working.codex_args(rights.all()["helpers"]),
                                  "-c", "compact_prompt=" + json.dumps(COMPACT_PROMPT)),
        env=control.codex_env(), cwd=WORKSPACE, stdout=log, stderr=log, creationflags=subprocess.CREATE_NO_WINDOW)
    try:
        browser = browser_live.Browser(sys.modules[__name__], control, lambda: server.pid)
        shows = preview.Preview(sys.modules[__name__], browser)
        safe = vault.Vault(os.path.join(HOME, ".codex", "onyx-vault.json"), lambda: codex.phones, browser, full_computers, codex.alert)
        await codex.connect(token)
        in_background(keeper.warm())
        in_background(skilled.start())
        in_background(plans.watch())
        in_background(titles.warm())
        search.start()
        setting = wizard.Wizard(running=True)
        picks = picking.Picking(sys.modules[__name__], setting)
        app = web.Application(middlewares=[guard], client_max_size=25 * 1024**2)
        app.add_routes([web.get("/", page("index.html")), web.get("/app.js", page("app.js")),
                        web.get("/style.css", page("style.css")), web.get("/pictures.js", page("pictures.js")), web.get("/mark.js", page("mark.js")), web.get("/tidy.js", page("tidy.js")), web.get("/more.js", page("more.js")), web.get("/work.js", page("work.js")), web.get("/select.js", page("select.js")), web.get("/orb.js", page("orb.js")), web.get("/tour.js", page("tour.js")), web.get("/shell.js", page("shell.js")), web.get("/gallery.js", page("gallery.js")), *setting.routes(HERE), *picks.routes(), web.get("/icon.png", page("icon.png")), web.get("/onyx-listen.wav", page("onyx-listen.wav")), web.get("/onyx-heard.wav", page("onyx-heard.wav")),
                        web.get("/manifest.webmanifest", page("manifest.webmanifest")),
                        web.get("/status", status), web.post("/power", power), web.get("/update", update), web.post("/update", update), web.post("/login", login), web.get("/stats", stats),
                        web.get("/context", context), web.get("/summary", summary),
                        web.get("/sw.js", page("sw.js")), web.get("/push/key", push_key),
                        web.post("/push/subscribe", push_subscribe),
                        web.post("/transcribe", transcribe), web.post("/say", speak.say), web.post("/upload", upload),
                        web.get("/image/{name}", picture), web.get("/library/{id}", library.serve), web.get("/media/{id}", media), web.get("/ws", websocket), web.get("/ended", ended), web.get("/connect/done", apps.done), *link.routes(), *browser.routes(), *bench.routes()])
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", PORT).start()
        await model_state()
        in_background(read_ahead())
        in_background(temp.watch())
        in_background(safe.watch())
        in_background(load_default())
        in_background(pool.run(codex.session, model_is_idle))
        await leaving.wait()
    finally:
        if studio.proc and studio.proc.returncode is None:
            studio.proc.kill()
        search.close()
        await apps.close()
        if "browser" in globals():
            await browser.shut()
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(server.pid)], capture_output=True)


if __name__ == "__main__":
    asyncio.run(main())
    os._exit((77 if only_this else 76 if comes_back else 75) if leaving.is_set() else 0)  # tells switch.py that it was meant, and whether to start again
