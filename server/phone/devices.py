"""Lets the model use the user's other computers, and passes Onyx Reflex's words on. The protocol is in LINK.md, parts 2 and 3.

The tools are offered as an MCP server at /link/mcp: Codex on the PC reaches it with a token made at each start,
a home's Codex with a key that is good only for the model and these tools. No separate process and no new port are needed.

A command with full access can read such a token from the memory of Codex. So the token alone does nothing: a call counts only if
Codex itself has just announced exactly this call, in this chat, over its own connection.
"""
import asyncio, hmac, itertools, json, os, secrets, subprocess, sys, time

from aiohttp import web
import admin, brain, connectors, schedule, web_mcp, vault, browser_live, where, writer

S, N, B = {"type": "string"}, {"type": "integer"}, {"type": "boolean"}
D = {"type": "string", "description": "Name or id of the computer, from list_devices. Leave it out for the computer this chat runs on."}
WAIT_FOR_PERSON = 600  # seconds an approval stays open


def tool(name, description, required=(), /, **props):
    return {"name": name, "description": description, "inputSchema": {"type": "object", "properties": props, "required": list(required)}}


def on(name, description, required=(), /, **props):
    return tool(name, description, required, device=D, **props)


WEB = [{"name": n, "description": d, "inputSchema": {"type": "object", "properties": p, "required": r}} for n, (_, d, p, r) in web_mcp.TOOLS.items()]
TOOLS = [
    tool("list_devices", "The user's computers with Onyx, and what each allows."),
    on("run", "Run a terminal command on a computer (PowerShell on Windows, zsh on a Mac) as the signed-in user. It cannot answer questions or "
       "passwords. If it needs administrator rights, tell the user what to do.", ["command"], command=S, cwd=S,
       timeout={"type": "integer", "description": "Seconds, 120 unless given, at most 1800."}),
    on("read_file", "Read a text file or picture on a computer.", ["path"], path=S, offset=N),
    on("write_file", "Create or replace a text file on a computer.", ["path", "text"], path=S, text=S),
    tool("edit_file", "Write code: create or change a text file on this chat's computer. Always use this instead of shell commands for writing files: nothing has to be quoted, and line endings stay. "
         "To change a file give `edits`, each with the old text exactly as it is in the file (a few lines, enough to be found only once) and the new text. For a new file give `text`.",
         ["path"], path=S, text=S, edits={"type": "array", "items": {"type": "object", "properties": {"old": S, "new": S}, "required": ["old", "new"]}}),
    on("list_files", "List a folder on a computer.", ["path"], path=S),
    on("screenshot", "See a computer's screen, with the mouse in it. Look again after acting to check what happened.", screen=N),
    on("tree", "Read the controls of a window, with ids for click. Prefer this to a screenshot.", window=S),
    on("click", "Click a control by id or name, or a point of the last screenshot. Ask the user before anything that sends, buys, posts or deletes.",
       id=N, name=S, window=S, x=N, y=N, button={"type": "string", "enum": ["left", "right", "middle"]}, double=B),
    on("type", "Type text where the cursor is. Never type passwords.", ["text"], text=S),
    on("keys", "Press keys, such as ctrl+s or enter.", ["keys"], keys=S),
    on("move", "Move the mouse to a point of the last screenshot, to see what hovering shows.", ["x", "y"], x=N, y=N),
    on("drag", "Press at x, y of the last screenshot, move to to_x, to_y, and let go.", ["x", "y", "to_x", "to_y"], x=N, y=N, to_x=N, to_y=N),
    on("scroll", "Scroll a window, or what is at point x, y of the last screenshot. Positive steps go down.", steps=N, window=S, x=N, y=N),
    on("open", "Open an app, folder or web address on a computer.", ["name"], name=S),
]
ON_DEVICE = {t["name"] for t in TOOLS} - {"list_devices", "edit_file"}
STEPS = {"open", "click", "type", "keys", "scroll", "move", "drag", "wait"}
TOOLS.insert(6, on("act", "Do several things on a computer one after another in a single call, much faster than one call each. Use it whenever you know the next steps, "
                   "such as all buttons of a calculation or a whole form. Clicks go by the names `tree` lists. It ends at the first step that fails and then shows the window.",
                   ["steps"], window={"type": "string", "description": "The window to click in, by its title."},
                   steps={"type": "array", "maxItems": 40, "description": 'For example [{"do":"open","name":"Calculator"},{"do":"wait","seconds":1},{"do":"click","name":"Seven"},{"do":"keys","keys":"enter"}]',
                          "items": {"type": "object", "required": ["do"], "properties": {
                              "do": {"type": "string", "enum": sorted(STEPS)}, "name": S, "text": S, "keys": S, "x": N, "y": N, "to_x": N, "to_y": N, "steps": N, "double": B, "seconds": N}}}))


def brief(name, args):
    if name in vault.TOOL_NAMES:
        return vault.brief(name, args)
    """What an approval shows."""
    if name == "apps_use":
        return (f"{args.get('tool')}\n" + "\n".join(f"{k}: {v if isinstance(v, str) else json.dumps(v, ensure_ascii=False)}" for k, v in (args.get("arguments") or {}).items()))[:1500]
    if name == "mcp_servers":
        keys = args.get("keys") or []
        return (f"{args.get('action')}\n{args.get('source')}" + (f"\nYou enter afterwards: {', '.join(keys)}" if keys else ""))[:1500]
    if name == "schedule_add":
        return f"{args.get('when')}: {args.get('name')}\n{args.get('prompt')}"[:1500]
    if name == "click":
        where = args.get("name") or (f"item {args['id']}" if "id" in args else f"at {args.get('x')}, {args.get('y')}")
        return f"Click {where}"[:1500]
    if name in ("remember", "forget"):
        return str(args.get("note", ""))[:1500]
    if name in ("move", "drag"):
        return f"Move the mouse to {args.get('x')}, {args.get('y')}" if name == "move" else \
            f"Drag from {args.get('x')}, {args.get('y')} to {args.get('to_x')}, {args.get('to_y')}"
    word, key = {"run": ("Run:", "command"), "read_file": ("Read", "path"), "write_file": ("Write", "path"), "edit_file": ("Change", "path"), "list_files": ("List", "path"),
                 "screenshot": ("Look at the screen", ""), "tree": ("Read a window", "window"), "type": ("Type:", "text"), "keys": ("Press", "keys"),
                 "scroll": ("Scroll", "window"), "open": ("Open", "name"), "web_fetch": ("Read", "url")}[name]
    return f"{word} {args.get(key, '')}".strip()[:1500]


class Control:
    def __init__(self, homes):
        self.homes, self.app = homes, homes.app
        homes.control = self
        self.token = secrets.token_urlsafe(32)
        self.calls, self.asks, self.numbers = {}, {}, itertools.count(1)
        self.announced = []  # tool calls Codex has announced and that have not arrived yet: (time, home or None, thread, tool, arguments)
        self.halted = set()  # chats that were stopped while they did several steps
        self.listeners = {}  # Reflex session -> (device that listens to the words, connection that speaks)

    # For Codex on the PC: phone_app.py adds these to its command line and environment

    def codex_args(self):
        pairs = {"url": f"http://127.0.0.1:{self.app.PORT}/link/mcp", "bearer_token_env_var": "ONYX_LINK_TOKEN",
                 "tool_timeout_sec": 1900, "default_tools_approval_mode": "approve", "disabled_tools": [t["name"] for t in WEB]}
        # the app hides ONYX_* and other secrets from commands (HIDDEN in phone_app.py)
        # the browser that the user can see in the apps takes the place of the hidden one
        return [x for k, v in pairs.items() for x in ("-c", f"mcp_servers.onyx.{k}={json.dumps(v)}")] + [
            "-c", "mcp_servers.browser.enabled=false",
            # the AI may ask with a card in every chat, not only while it plans; Codex would warn of it in each chat
            "-c", "features.default_mode_request_user_input=true", "-c", "suppress_unstable_features_warning=true"]

    def codex_env(self):
        return {**os.environ, "ONYX_LINK_TOKEN": self.token}

    def trusted(self, request):
        """The PC's own Codex (its token, on this PC, not passed on by Tailscale), or a home's Codex with its key."""
        given = request.headers.get("Authorization", "").removeprefix("Bearer ")
        if request.path in ("/link/mcp", "/model/v1/responses") and self.homes.key_owner(given):
            return True
        return (request.path == "/link/mcp" and request.host == f"127.0.0.1:{self.app.PORT}" and request.remote == "127.0.0.1"
                and not any(h.lower().startswith(("x-forwarded", "tailscale-")) for h in request.headers)
                and hmac.compare_digest(given.encode(), self.token.encode()))

    def routes(self):
        return [web.post("/link/mcp", self.mcp)]

    async def mcp(self, request):
        msg = await request.json()
        if "id" not in msg:
            return web.Response(status=202)
        method, params = msg.get("method"), msg.get("params") or {}
        if method == "initialize":
            result = {"protocolVersion": params.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                      "serverInfo": {"name": "onyx", "version": "1"}}
        elif method == "tools/list":
            here = self.homes.key_owner(request.headers.get("Authorization", "").removeprefix("Bearer ")) is None  # the Mac's own chats write there themselves
            result = {"tools": WEB + [t for t in TOOLS if here or t["name"] != "edit_file"] + brain.TOOLS + browser_live.TOOLS + vault.TOOLS + connectors.TOOLS + schedule.TOOLS + where.TOOLS + [admin.TOOL]}
        elif method == "tools/call":
            result = await self.use(str(params.get("name")), params.get("arguments") or {}, self.chat_of(params.get("_meta") or {}), request)
        else:
            result = {}
        return web.json_response({"jsonrpc": "2.0", "id": msg["id"], "result": result})

    def announce(self, home, method, params):
        """Called for each Codex event, of the PC (home is None) and of the homes."""
        item = params.get("item") or {}
        if method == "item/started" and item.get("type") == "mcpToolCall" and item.get("server") == "onyx":
            self.announced = [a for a in self.announced if a[0] > time.monotonic() - 60][-200:]
            self.announced.append((time.monotonic(), home, params.get("threadId"), item.get("tool"), item.get("arguments") or {}))

    async def expect(self, name, args, thread, request):
        """Uses up the announcement that belongs to this call."""
        given = request.headers.get("Authorization", "").removeprefix("Bearer ")
        home = self.homes.key_owner(given) or self.homes.chats.get(thread, {}).get("home")
        for _ in range(100):  # the announcement of a home may arrive a little later than the call
            for a in self.announced:
                if a[1:] == (home, thread, name, args):
                    self.announced.remove(a)
                    return
            await asyncio.sleep(0.05)
        raise RuntimeError("No chat has asked for this.")

    @staticmethod
    def chat_of(meta):
        """Codex says which chat a tool call belongs to."""
        turn = meta.get("x-codex-turn-metadata") or {}
        if isinstance(turn, str):
            try:
                turn = json.loads(turn)
            except ValueError:
                turn = {}
        return meta.get("threadId") or turn.get("thread_id")

    async def use(self, name, args, thread, request):
        try:
            await self.expect(name, args, thread, request)
            if name in browser_live.NAMES:
                return await self.app.browser.use(name, args, thread)
            if name in vault.TOOL_NAMES:
                return {"content": [{"type": "text", "text": await self.app.safe.use(name, args, thread)}]}
            if name in connectors.NAMES or name in schedule.NAMES:
                ask = lambda where, shown, must=True: self.approve(thread, where, name, shown, must)
                text = await (self.app.apps.use(name, args, thread, ask) if name in connectors.NAMES else self.app.plans.use(args, thread, ask))
                return {"content": [{"type": "text", "text": text}]}
            if name in where.NAMES:
                return {"content": [{"type": "text", "text": await self.app.places.use(args, thread)}]}
            if name in brain.NAMES:
                return await self.app.brain.use(name, args, thread)
            if name == "admin":
                text, bad = await self.app.admins.use(args, thread, lambda where, shown, must: self.approve(thread, where, name, shown, must))
                return {"content": [{"type": "text", "text": text}], "isError": bad}
            if name == "list_devices":
                return {"content": [{"type": "text", "text": self.overview(thread)}]}
            if name == "web_search":
                return await asyncio.to_thread(self.web, name, args)
            if name == "web_fetch":
                await self.approve(thread, "Web", name, args, False)
                return await asyncio.to_thread(self.web, name, args)
            if name == "edit_file":
                return await self.edit(args, thread)
            if name == "act":
                return await self.act(args, thread)
            if name in ON_DEVICE:
                return await self.on_device(name, args, thread)
            raise RuntimeError("There is no such tool.")
        except (RuntimeError, subprocess.TimeoutExpired) as e:
            return {"content": [{"type": "text", "text": str(e)}], "isError": True}

    def web(self, name, args):
        line = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}})
        run = subprocess.run([sys.executable, os.path.join(self.app.ROOT, "web_mcp.py")], input=line + "\n", capture_output=True,
                             encoding="utf-8", timeout=90, creationflags=subprocess.CREATE_NO_WINDOW)
        try:
            return json.loads(run.stdout)["result"]
        except (ValueError, KeyError):
            raise RuntimeError("The web tool failed.")

    async def edit(self, args, thread):
        """Writes a file for the coder. In Folder mode only inside the chat's folder, as its commands do; anything else is asked."""
        if not thread or thread in self.homes.chats:
            raise RuntimeError("This tool writes files on the PC only.")
        root = os.path.realpath(self.app.codex.cwds.get(self.app.work.root(thread)) or self.app.WORKSPACE)
        path = os.path.realpath(os.path.join(root, str(args.get("path") or "")))
        within = os.path.normcase(path).startswith(os.path.normcase(root).rstrip(os.sep) + os.sep) and not self.app.broad(root)
        hidden = any(p.startswith(".") for p in os.path.relpath(path, root).split(os.sep)) if within else True
        if path.startswith("\\\\") or not args.get("path"):
            raise RuntimeError("Give the path of a file on this PC.")
        if hidden:
            await self.approve(thread, "This PC", "edit_file", {"path": path}, False)
        before, said = await asyncio.to_thread(writer.write, path, args.get("text"), args.get("edits"))
        self.app.points.touched(thread, path, before)
        return {"content": [{"type": "text", "text": said}]}

    def own(self, thread):
        """The computer a chat runs on, if Onyx is open there: a home, or this PC."""
        home = self.homes.chats.get(thread, {}).get("home")
        for d in self.homes.devices.values():
            phone = self.homes.phones.get(d["id"])
            if "run" in d["abilities"] and (d["id"] == home if home else phone is not None and phone.get("here")):
                return d
        return None

    def overview(self, thread=None):
        rows, own = [], self.own(thread)
        for d in self.homes.devices.values():
            if "run" in d["abilities"]:
                state = "offline" if d["id"] not in self.homes.phones else {
                    "off": "control is off; the user can switch it on in Onyx there", "ask": "the user approves each action", "full": "ready"}[d["control"]]
                missing = [w for k, w in (("see", "Screen Recording"), ("act", "Accessibility")) if d.get(k) is False]
                if missing and state != "offline":
                    state += f"; macOS has not allowed Onyx {' and '.join(missing)} yet, the user can do that there under System Settings, Privacy & Security"
                rows.append(f"{d['name']} ({d['system']}, id {d['id']}{', this chat runs here' if d is own else ''}): {state}")
        return "\n".join(rows) or "No computer has the Onyx app open."

    def find(self, wanted, thread=None):
        if not str(wanted or "").strip():
            own = self.own(thread)
            if not own:
                raise RuntimeError("The Onyx app is not open on this chat's computer, and only the app can use its screen, mouse and keyboard. Ask the user to open it.")
            wanted = own["id"]
        wanted, known = str(wanted or "").strip().lower(), list(self.homes.devices.values())
        hits = [d for d in known if d["id"].lower() == wanted] or [d for d in known if d["name"].lower() == wanted]
        if len(hits) != 1:
            raise RuntimeError("Which computer?\n" + self.overview(thread))
        d = hits[0]
        if d["id"] not in self.homes.phones:
            raise RuntimeError(f"{d['name']} is offline.")
        if d["control"] == "off":
            raise RuntimeError(f"Computer control is off on {d['name']}. Tell the user: open Onyx there, Settings, and switch on control of this computer.")
        return d

    def full_chat(self, thread):
        if thread in self.homes.chats:
            return self.homes.chats[thread].get("mode") == "full"
        return thread in self.app.codex.unasked

    async def approve(self, thread, where, name, args, must):
        """Asks on all devices. `must`: also when the chat itself has full access."""
        if not must and self.full_chat(thread) and not self.app.rights.tool_asks(name, args):
            return
        if not thread:
            raise RuntimeError("This needs the user's approval, but the chat it belongs to is not known.")
        key = "device:" + str(next(self.numbers))
        params = {"threadId": thread, "message": f"{where}: {brief(name, args)}", "device": where}
        future = asyncio.get_running_loop().create_future()
        self.asks[key] = {"type": "ask", "key": key, "id": key, "method": "mcpServer/elicitation/request", "params": params, "future": future}
        try:
            await self.app.codex.tell(self.shown(self.asks[key]))
            if not await asyncio.wait_for(future, WAIT_FOR_PERSON):
                raise RuntimeError("The user said no.")
        except asyncio.TimeoutError:
            raise RuntimeError("Nobody approved it within ten minutes.")
        finally:
            self.asks.pop(key, None)
            await self.app.codex.tell({"type": "answered", "key": key})

    @staticmethod
    def shown(ask):
        return {k: v for k, v in ask.items() if k != "future"}

    async def act(self, args, thread):
        """Several steps in one call. Each one is checked, approved and shown exactly as if it had come alone."""
        steps, same = args.get("steps"), {k: args[k] for k in ("device",) if args.get(k)}
        if not isinstance(steps, list) or not 0 < len(steps) <= 40 or not all(isinstance(s, dict) and s.get("do") in STEPS for s in steps):
            raise RuntimeError("Give 1 to 40 steps, each with `do`: " + ", ".join(sorted(STEPS)) + ".")
        self.halted.discard(thread)
        said, failed = [], False
        for n, step in enumerate(steps, 1):
            if thread in self.halted:
                raise RuntimeError("Stopped by the user.")
            what = step["do"]
            if what == "wait":
                await asyncio.sleep(min(max(int(step.get("seconds") or 1), 0), 10))
                continue
            give = {k: v for k, v in step.items() if k != "do"} | same
            if args.get("window") and (what == "click" and "name" in step or what == "scroll"):
                give.setdefault("window", args["window"])
            try:
                reply = await self.on_device(what, give, thread)
                text, failed = " ".join(c["text"] for c in reply["content"] if c["type"] == "text"), reply["isError"]
            except RuntimeError as e:
                text, failed = str(e), True
            said.append(f"{n}. {what}: {text}")
            if failed:
                said.append(f"Stopped there; {len(steps) - n} steps were not done.")
                break
            await asyncio.sleep(0.6 if what == "open" else 0.05)
        try:  # what it looks like now
            seen = await self.on_device("tree", same | ({"window": args["window"]} if args.get("window") else {}), thread)
            said += ["", *(c["text"] for c in seen["content"] if c["type"] == "text")]
        except RuntimeError:
            pass
        return {"content": [{"type": "text", "text": "\n".join(said)}], "isError": failed}

    async def on_device(self, name, args, thread):
        device = self.find(args.get("device"), thread)
        args = {k: v for k, v in args.items() if k != "device"}
        await self.approve(thread, device["name"], name, args, device["control"] == "ask")
        device = self.find(device["id"])  # it may have been switched off meanwhile
        number = "c" + str(next(self.numbers))
        future = asyncio.get_running_loop().create_future()
        self.calls[number] = {"device": device["id"], "thread": thread, "future": future}
        try:
            limit = min(max(int(args.get("timeout") or 120), 1), 1800) + 30 if name == "run" else 90
            await self.app.codex.tell({"type": "deviceCall", "call": number, "tool": name, "args": args, "approved": True, "chat": thread},
                                      [self.homes.phones[device["id"]]])
            reply = await asyncio.wait_for(future, limit)
        except asyncio.TimeoutError:
            await self.stop(device["id"], number)
            raise RuntimeError(f"{device['name']} did not answer in time.")
        except asyncio.CancelledError:
            await self.stop(device["id"], number)
            raise
        finally:
            del self.calls[number]
        content = [c for c in reply.get("content", []) if c.get("type") in ("text", "image")]
        for c in content:
            if c["type"] == "text" and len(c["text"]) > 20000:  # Codex cuts at 24000 bytes; the end matters most
                c["text"] = c["text"][:4000] + "\n[…]\n" + c["text"][-15000:]
        return {"content": content or [{"type": "text", "text": "Done."}], "isError": reply.get("ok") is not True}

    async def stop(self, device, call=None):
        if device in self.homes.phones:
            await self.app.codex.tell({"type": "deviceStop", **({"call": call} if call else {})}, [self.homes.phones[device]])

    async def gone(self, device):
        for call in list(self.calls.values()):
            if call["device"] == device and not call["future"].done():
                call["future"].set_result({"ok": False, "content": [{"type": "text", "text": "The computer went offline."}]})

    async def handle(self, phone, msg):
        """Operations about control. True means it was handled here."""
        op, tell = msg.get("op"), self.app.codex.tell
        if op == "answer" and str(msg.get("key", "")).startswith("device:"):
            ask = self.asks.get(msg["key"])
            if ask and not ask["future"].done():
                ask["future"].set_result(msg.get("ok") is True)
        elif op in ("deviceResult", "deviceOutput"):
            call = self.calls.get(str(msg.get("call")))
            if call and call["device"] == phone.get("device"):
                if op == "deviceOutput":
                    await tell({"type": "deviceOutput", "threadId": call["thread"], "device": call["device"], "call": msg["call"],
                                "text": str(msg.get("text", ""))[-6000:]}, [p for p in self.app.codex.phones if p.get("thread") == call["thread"]])
                elif not call["future"].done():
                    call["future"].set_result(msg)
        elif op == "deviceStop":
            await self.stop(str(msg.get("device")))
        elif op in ("reflex", "reflexAnswer"):
            await self.reflex(phone, msg)
        elif op == "reflexDid":
            session = str(msg.get("session"))
            device, speaker = self.listeners.get(session, (None, None))
            if speaker is not None and device == phone.get("device"):
                await tell({**{k: v for k, v in msg.items() if k != "op"}, "type": "reflexDid", "device": device}, [speaker])
        else:
            if op == "stop":  # also ends what the chat is doing on other computers
                self.halted.add(msg.get("threadId"))
                self.app.admins.stop(msg.get("threadId"))
                for number, call in list(self.calls.items()):
                    if call["thread"] == msg.get("threadId"):
                        await self.stop(call["device"], number)
                for ask in list(self.asks.values()):
                    if ask["params"]["threadId"] == msg.get("threadId") and not ask["future"].done():
                        ask["future"].set_result(False)
            elif op == "open":
                self.app.in_background(self.show_asks(phone, msg.get("threadId")))
            return False
        return True

    async def show_asks(self, phone, thread):
        await asyncio.sleep(1)  # after the chat itself
        for ask in [a for a in self.asks.values() if a["params"]["threadId"] == thread]:
            await self.app.codex.tell(self.shown(ask), [phone])

    async def reflex(self, phone, msg):
        """Words go straight through; nothing here waits, because every millisecond counts."""
        session = str(msg.get("session"))[:64]
        if msg["op"] == "reflex":
            device = self.find(msg.get("device"))["id"]
            self.listeners.pop(session, None)
            self.listeners[session] = (device, phone)
            while len(self.listeners) > 100:
                del self.listeners[next(iter(self.listeners))]
            out = {"type": "reflex", "session": session, "text": str(msg.get("text", ""))[:4000], "final": msg.get("final") is True}
        else:
            device, speaker = self.listeners.get(session, (None, None))
            if speaker is not phone or device not in self.homes.phones:
                return
            out = {"type": "reflexAnswer", "session": session, "ok": msg.get("ok") is True}
        await self.app.codex.tell(out, [self.homes.phones[device]])
