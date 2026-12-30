"""Keeps the password vault for the user's devices. The design and the messages are in VAULT.md.

Everything secret arrives sealed and leaves sealed: this file has no key, and nothing in it can open an entry.
The devices do not trust it either. They check every seal themselves.
"""
import asyncio, base64, json, os, re, secrets, time

import private

ID = re.compile(r"[0-9a-f]{32}")
NAME = re.compile(r"[A-Z][A-Z0-9_]{0,63}")
# variables that Windows, shells and programs act on; a secret does not belong there
TAKEN = re.compile(r"PATH.*|COMSPEC|SYSTEM.*|WIN.*|TEMP|TMP|HOME.*|USER.*|APPDATA|LOCALAPPDATA|PROGRAM.*|PSMODULEPATH|ONYX_.*|CODEX_.*|"
                   r"NODE_OPTIONS|PYTHON.*|LD_.*|DYLD_.*|GIT_.*|RUST.*|CARGO.*|SHELL|IFS|ENV|BASH_ENV|EDITOR|PAGER|.*_PROXY")
MOST_ITEMS, MOST_TEXT, MOST_FILE = 5000, 90_000, 24 * 1024**2
CODE = re.compile(r"[0-9A-Za-z]{3,12}")
WINDOW_TIME = 900  # for signing in in a window on the PC
JOIN_TIME, PAGE_TIME, COMMAND_TIME = 600, 320, 1000  # 5 minutes to decide, then 20 seconds to fill in or 10 minutes for the command

S = {"type": "string"}
TOOLS = [
    {"name": "vault_fill",
     "description": "Sign in on the page that is open in your browser. Use it yourself as soon as a page needs the user's account. The user gets a private box in the chat: "
                    "a saved password, a typed one, or signing in themselves, such as with Google. You never see the secret. Never ask for a password in the chat.",
     "inputSchema": {"type": "object", "required": ["want"], "properties": {
         "want": {**S, "description": "What is needed, such as GitHub."}}}},
    {"name": "vault_code",
     "description": "The open page asks for a one-time code, from an app, an SMS or an email: the user gets a private box in the chat, and the code goes straight into the page. "
                    "You never see it. Use it yourself as soon as a page asks for a code.",
     "inputSchema": {"type": "object", "required": ["want"], "properties": {
         "want": {**S, "description": "Which code, in the page's words, such as: code sent to the phone ending in 12."}}}},
    {"name": "vault_run",
     "description": "Ask the user to run one command with a saved secret in an environment variable. The user sees the exact command. "
                    "You get only the exit code: neither the secret nor the output.",
     "inputSchema": {"type": "object", "required": ["command", "want", "variable"], "properties": {
         "command": {**S, "description": "PowerShell, on the PC."}, "want": {**S, "description": "What is needed, such as OpenAI key."},
         "variable": {**S, "description": "Capital letters, digits and _, such as SERVICE_KEY."}}}},
]
TOOL_NAMES = {t["name"] for t in TOOLS}


class Refused(Exception):
    """A reason the user may read."""


def brief(name, args):
    """What a chat shows for a tool call."""
    return (f"Sign in: {args.get('want', '')}" if name == "vault_fill" else f"Code: {args.get('want', '')}" if name == "vault_code" else f"Run with {args.get('want', '')}: {args.get('command', '')}")[:1500]


def an_id(value):
    if not isinstance(value, str) or not ID.fullmatch(value):
        raise Refused("The vault message was not understood.")
    return value


def number(value):
    if type(value) is not int or not 0 <= value < 2**53:
        raise Refused("The vault message was not understood.")
    return value


def version(item, base=0):
    """One more than before, or higher when a device puts back a copy that was newer than what is here."""
    new = number(item.get("version", base + 1))
    if new <= base:
        raise Refused("The vault message was not understood.")
    return new


def words(value, most=200):
    return " ".join(str(value or "").split())[:most]


def sealed(value, least=28):
    """Looks like nonce, text and tag. Whether it is genuine only a device can tell."""
    try:
        if isinstance(value, str) and len(value) <= MOST_TEXT and len(base64.b64decode(value, validate=True)) >= least:
            return value
    except ValueError:
        pass
    raise Refused("An entry is too large or not sealed.")


def code_seal(value):
    value = value if isinstance(value, dict) else {}
    return {"salt": sealed(value.get("salt"), 16), "sealed": sealed(value.get("sealed"), 60)}


def device(value):
    value = value if isinstance(value, dict) else {}
    return {"id": an_id(value.get("id")), "name": words(value.get("name"), 80) or "Device", "system": words(value.get("system"), 20), "added": int(time.time())}


class Vault:
    """`path`: the sealed file. `phones`: gives the devices connected now. `browser`: has `address(chat)` and `fill(chat, origin, user, secret)`.
    `alert(thread, words)`: a notification on devices that are not looking.
    `full`: tells on which computers a Full PC chat is running, as a list of ids with "pc" for this one."""

    def __init__(self, path, phones, browser=None, full=lambda: [], alert=lambda thread, words: None):
        self.path, self.phones, self.browser, self.full, self.alert, self.lock = path, phones, browser, full, alert, asyncio.Lock()
        self.joins, self.ask, self.risky = {}, None, []  # join id -> (device's connection, ends at, name, system, its promise); the open request of a model
        self.pairs = {}  # join id -> the device that lets it in
        self.data = self.load()

    def load(self):
        try:
            with open(self.path, encoding="utf-8") as f:
                return json.load(f)
        except FileNotFoundError:
            return None  # an unreadable file is an error on purpose: an empty vault in its place would be saved over it

    async def keep(self, data):
        """First the disk, then the memory, so that nobody hears about a change that did not last."""
        text = json.dumps(data)
        if len(text) > MOST_FILE:
            raise Refused("The vault is full.")
        await asyncio.to_thread(private.write, self.path, text)
        self.data = data

    async def tell(self, message, but=None):
        for phone in list(self.phones()):
            if phone is not but and phone.get("native"):
                try:
                    await phone.send_json(message)
                except Exception:  # that one is just leaving
                    pass

    def now(self, msg):
        d = self.data
        if not d:
            return {"type": "vault", "exists": False}
        since = msg.get("since")
        if msg.get("vault") != d["vault"] or type(since) is not int or not 0 <= since <= d["rev"]:
            since = 0
        return {"type": "vault", "exists": True, "vault": d["vault"], "rev": d["rev"], "since": since, "recovery": d["recovery"],
                "items": [{"id": i, **e} for i, e in d["items"].items() if e["rev"] > since], "devices": d["devices"]}

    def current(self, msg, key="vault"):
        if not self.data or msg.get(key) != self.data["vault"]:
            raise Refused("The vault on the PC is a different one.")
        return self.data

    def fresh(self, msg, rev):
        """A whole vault, from one device."""
        items = msg.get("items") or []
        if not isinstance(items, list) or len(items) > MOST_ITEMS:
            raise Refused("The vault is full.")
        return {"vault": an_id(msg.get("vault")), "rev": rev, "recovery": code_seal(msg.get("recovery")), "devices": [device(msg.get("device"))],
                "items": {an_id(i.get("id")): {"version": version(i), "rev": rev, "card": sealed(i.get("card")), "secret": sealed(i.get("secret"))} for i in items}}

    async def handle(self, phone, msg):
        """True when the message was for the vault."""
        op = msg.get("op")
        if not isinstance(op, str) or not op.startswith("vault"):
            return False
        req = msg.get("req") if isinstance(msg.get("req"), str) else ""
        try:
            if op == "vaultCode":
                try:
                    await self.code(phone, msg)
                finally:
                    msg.clear()
                return True
            if not phone.get("native") and not (op == "vaultFilled" and self.ask and phone in self.ask["to"]):
                raise Refused("Passwords are only in the Onyx apps, not on the web page.")
            if op == "vaultFilled":
                self.answered(phone, msg)
                return True
            if op == "vaultFill":
                try:
                    await self.fill(phone, msg)
                finally:
                    msg.clear()  # nothing here refers to the secret any more
                return True
            async with self.lock:
                work = {"vault": self.ask_all, "vaultCreate": self.create, "vaultPut": self.put, "vaultRecovery": self.recovery, "vaultReplace": self.replace,
                        "vaultJoin": self.join, "vaultPair": self.pair, "vaultPairOpen": self.pair_open, "vaultAdmit": self.admit, "vaultJoined": self.joined, "vaultForget": self.forget}.get(op)
                if not work:
                    raise Refused("This Onyx is older than your app.")
                before = self.data
                answer = await work(phone, msg)
            if answer:
                await phone.send_json({**answer, "req": req})
            if self.data is not before:
                await self.tell({"type": "vaultChanged", "rev": self.data["rev"]}, but=phone)
        except Refused as e:
            await phone.send_json({"type": "vaultFailed", "req": req, "message": str(e)})
        except Exception as e:  # never the message itself, not even sealed
            await phone.send_json({"type": "vaultFailed", "req": req, "message": f"The PC could not save the vault ({type(e).__name__})."})
        return True

    async def ask_all(self, phone, msg):
        await phone.send_json(self.now(msg))
        await phone.send_json({"type": "vaultRisk", "computers": self.risky})
        for join, (other, ends, name, system, promise) in self.joins.items():
            if ends > time.monotonic() and other is not phone and join not in self.pairs:
                await phone.send_json({"type": "vaultJoinAsk", "join": join, "name": name, "system": system, "promise": promise})
        await self.late(phone)

    async def late(self, phone):
        """A device that comes while the user is being asked can answer too."""
        ask = self.ask
        if ask and not ask["near"] and phone not in ask["to"] and (phone.get("native") or ask["message"]["kind"] == "code"):
            ask["to"].append(phone)
            await phone.send_json(ask["message"])

    def saved(self):
        return {"type": "vaultSaved", "rev": self.data["rev"]}

    async def create(self, phone, msg):
        if self.data:
            raise Refused("There is a vault already. Add this device to it.")
        await self.keep(self.fresh(msg, 1))
        return self.saved()

    async def put(self, phone, msg):
        d, items = self.current(msg), msg.get("items")
        if not isinstance(items, list) or not items or not all(isinstance(i, dict) for i in items) or len({an_id(i.get("id")) for i in items}) != len(items):
            raise Refused("The vault message was not understood.")
        rev, new, late = d["rev"] + 1, dict(d["items"]), []
        for i in items:
            old = d["items"].get(i["id"])
            if number(i.get("base")) != (old["version"] if old else 0):
                late.append({"id": i["id"], **(old or {"version": 0})})
            new[i["id"]] = {"version": version(i, i["base"]), "rev": rev, "card": sealed(i.get("card")), "secret": sealed(i.get("secret"))}
        if late:
            return {"type": "vaultConflict", "rev": d["rev"], "items": late}
        if len(new) > MOST_ITEMS:
            raise Refused(f"The vault holds at most {MOST_ITEMS} entries.")
        await self.keep({**d, "rev": rev, "items": new})
        return self.saved()

    async def recovery(self, phone, msg):
        d = self.current(msg)
        if number(msg.get("rev")) != d["rev"]:
            raise Refused("The vault changed just now. Try again.")
        await self.keep({**d, "rev": d["rev"] + 1, "recovery": code_seal(msg.get("recovery"))})
        return self.saved()

    async def replace(self, phone, msg):
        d = self.current(msg, "old")
        if number(msg.get("rev")) != d["rev"]:
            raise Refused("The vault changed just now. Try again.")
        new = self.fresh(msg, d["rev"] + 1)
        if new["vault"] == d["vault"]:
            raise Refused("The vault message was not understood.")
        root, end = os.path.splitext(self.path)
        await asyncio.to_thread(private.write, root + ".old" + end, json.dumps(d))
        await self.keep(new)
        return self.saved()

    async def join(self, phone, msg):
        join, name, system = an_id(msg.get("join")), words(msg.get("name"), 80) or "Device", words(msg.get("system"), 20)
        if not self.data:
            raise Refused("There is no vault yet.")
        promise = msg.get("promise") if isinstance(msg.get("promise"), str) and len(msg["promise"]) == 44 else ""
        self.joins = {j: v for j, v in self.joins.items() if v[1] > time.monotonic() and v[0] is not phone}
        self.pairs = {j: p for j, p in self.pairs.items() if j in self.joins}
        if len(self.joins) >= 5 or join in self.joins:
            raise Refused("Too many devices are waiting. Try again in 10 minutes.")
        self.joins[join] = (phone, time.monotonic() + JOIN_TIME, name, system, promise)
        await self.tell({"type": "vaultJoinAsk", "join": join, "name": name, "system": system, "promise": promise}, but=phone)

    async def pair(self, phone, msg):
        """A device of the vault answers the new one with its half of a key. Only the first one may: both people-readable numbers belong to one pair."""
        join, other = self.waiting(msg)
        if other is phone or self.pairs.setdefault(join, phone) is not phone:
            raise Refused("Another device is letting it in.")
        await other.send_json({"type": "vaultPair", "join": join, "vault": self.current(msg)["vault"], "key": sealed(msg.get("key"), 32)})

    async def pair_open(self, phone, msg):
        """Only now the new device shows its half, which it had promised before."""
        join, other = self.waiting(msg)
        if other is not phone or join not in self.pairs:
            raise Refused("The vault message was not understood.")
        await self.pairs[join].send_json({"type": "vaultPairOpen", "join": join, "key": sealed(msg.get("key"), 32), "nonce": sealed(msg.get("nonce"), 32)})

    def waiting(self, msg):
        join = an_id(msg.get("join"))
        found = self.joins.get(join)
        if not found or found[1] < time.monotonic():
            raise Refused("The new device is no longer waiting. Start again there.")
        return join, found[0]

    async def admit(self, phone, msg):
        # The device keeps waiting until it could really open the answer: anybody signed in can send a wrong one.
        join, other = self.waiting(msg)
        await other.send_json({"type": "vaultAdmitted", "join": join, "vault": self.current(msg)["vault"], **code_seal(msg)})
        return self.saved()

    async def joined(self, phone, msg):
        """After a join, or after the recovery code was used (then there is no join)."""
        d, new = self.current(msg), device(msg.get("device"))
        if msg.get("join"):
            join, other = self.waiting(msg)
            if other is not phone:
                raise Refused("The vault message was not understood.")
            del self.joins[join]
            self.pairs.pop(join, None)
        await self.keep({**d, "rev": d["rev"] + 1, "devices": [x for x in d["devices"] if x["id"] != new["id"]][-19:] + [new]})
        return self.saved()

    async def forget(self, phone, msg):
        d, gone = self.current(msg), an_id(msg.get("device"))
        await self.keep({**d, "rev": d["rev"] + 1, "devices": [x for x in d["devices"] if x["id"] != gone]})
        return self.saved()

    # Filling in, for the model's tools

    async def watch(self):
        while True:
            await self.running()
            await asyncio.sleep(1)

    async def running(self):
        """The apps warn while a Full PC chat runs on their computer."""
        now = sorted(set(self.full()))
        if now != self.risky:
            self.risky = now
            await self.tell({"type": "vaultRisk", "computers": now})

    async def use(self, name, args, thread, chat=""):
        """`thread` is the chat that asks, `chat` its name. Returns what the model may know."""
        ask, near = {"type": "vaultAsk", "ask": secrets.token_hex(16), "want": words(args.get("want")), "chat": words(chat), "threadId": thread}, False
        if name == "vault_run":
            command, variable = str(args.get("command") or ""), str(args.get("variable") or "")
            if not command.strip() or len(command) > 4000:
                return "failed: the command is empty or longer than 4000 characters"
            if any(not c.isprintable() and c not in "\n\t" for c in command):  # nothing may hide from the person who reads it
                return "failed: the command has invisible characters"
            if not NAME.fullmatch(variable) or TAKEN.fullmatch(variable):
                return "failed: choose another variable name, such as SERVICE_KEY"
            ask |= {"kind": "command", "command": command, "variable": variable}
            near = True  # only the app on this PC runs it
        elif name in ("vault_fill", "vault_code"):
            address = await self.browser.address(thread) if self.browser else None
            if not address:
                return "failed: no page is open in your browser"
            if name == "vault_code" and not await self.browser.code_wanted(thread):
                return "failed: the open page has no field for a code. Read the page again"
            ask |= {"kind": "page" if name == "vault_fill" else "code", "address": address}
        else:
            return "failed: unknown tool"
        to = [p for p in self.phones() if (p.get("native") or ask["kind"] == "code") and not p.closed and (p.get("here") or not near)]
        if not to and near:
            return "failed: Onyx is not open on the PC"
        if self.ask:
            return "failed: the user is already being asked"
        self.ask = {"id": ask["ask"], "to": to, "thread": thread, "address": ask.get("address"), "message": ask, "near": near, "kind": ask["kind"], "answer": asyncio.get_running_loop().create_future()}
        result = "failed"
        try:
            self.alert(thread, "Needs a code" if ask["kind"] == "code" else "Needs a sign-in" if ask["kind"] == "page" else "Needs a saved key")
            for phone in list(to):
                try:
                    await phone.send_json(ask)
                except (ConnectionError, RuntimeError):  # just leaving
                    pass
            result = await asyncio.wait_for(self.ask["answer"], COMMAND_TIME if near else PAGE_TIME)
        except TimeoutError:
            result = "declined: nobody answered"
        finally:
            now, self.ask = self.ask, None
            for phone in now["to"] if ask["kind"] == "code" else []:
                if not phone.get("native"):
                    try:
                        await phone.send_json({"type": "vaultAskGone", "ask": ask["ask"], "result": result.split(":")[0]})
                    except Exception:
                        pass
            await self.tell({"type": "vaultAskGone", "ask": ask["ask"], "result": result.split(":")[0]})
        if result == "self":
            self.browser.hand(thread, now["by"])
            return "The user signs in themselves in your browser now. Call browser_read next: it waits until they give the browser back."
        if result in ("window", "here"):
            try:
                await self.browser.window(self.browser.at(thread) or ask["address"] + "/", WINDOW_TIME, now["by"] if result == "here" else None)
            except RuntimeError as e:
                return f"failed: {e}"
            return "done: the user has finished in the sign-in window. Open the page again with browser_open and see whether it is signed in."
        if result == "done" and ask["kind"] == "page":
            return "done: filled in. Press the sign-in button of the page now (the user has agreed to that). If only the name was filled in, go on to the password page and call vault_fill again."
        if result == "done" and ask["kind"] == "code":
            if now.get("went"):
                return "done: the code went into the page and was sent at once. Read the page to see what came of it."
            return "done: the code is in the page. If the page has not gone on by itself, press its button to go on."
        if result == "failed" and ask["kind"] == "page":
            return "failed: the page has no field that could be filled in, or its address has changed. Read it again."
        return result

    async def code(self, phone, msg):
        """A one-time code, from any device into the page. It is not kept, and the model does not get it."""
        ask = self.ask
        if not ask or msg.get("ask") != ask["id"] or phone not in ask["to"] or ask["kind"] != "code" or ask.get("filling") or ask["answer"].done():
            return
        code = re.sub(r"[\s-]", "", str(msg.get("code") or ""))
        if not CODE.fullmatch(code):
            return await phone.send_json({"type": "vaultFailed", "req": "", "message": "That does not look like a code."})
        ask["filling"], done = True, False
        try:
            done = await asyncio.wait_for(self.browser.fill_code(ask["thread"], ask["address"], code), 20) is True
            if done:  # at once: a code may be good for half a minute only
                ask["went"] = await asyncio.wait_for(self.browser.send_code(ask["thread"], ask["address"]), 20)
        except Exception:
            pass
        if not ask["answer"].done():
            ask["answer"].set_result("done" if done else "failed")

    async def fill(self, phone, msg):
        """The one moment in which this PC's server holds a secret: from the person's device straight into the page."""
        ask = self.ask
        if not ask or msg.get("ask") != ask["id"] or phone not in ask["to"] or ask["kind"] != "page" or ask.get("filling") or ask["answer"].done():
            return
        ask["filling"], done = True, False
        try:
            if msg.get("origin") == ask["address"] and isinstance(msg.get("user"), str) and isinstance(msg.get("secret"), str):
                done = await asyncio.wait_for(self.browser.fill(ask["thread"], ask["address"], msg["user"], msg["secret"]), 20) is True
        except Exception:  # its words could repeat the secret
            pass
        if not ask["answer"].done():
            ask["answer"].set_result("done" if done else "failed")

    def answered(self, phone, msg):
        """Only fixed words go on to the model, never text from the device."""
        ask = self.ask
        if not ask or msg.get("ask") != ask["id"] or phone not in ask["to"] or ask.get("filling") or ask["answer"].done():
            return
        result, code = msg.get("result"), msg.get("code")
        if ask["address"]:  # a page is filled in here, so a device can only say no, or that the person does it themselves
            ask["by"] = phone
            ask["answer"].set_result(result if ask["kind"] == "page" and result in ("self", "window", "here") else "declined")
        else:
            result = result if result in ("done", "declined") else "failed"
            ask["answer"].set_result(f"done: exit code {code}" if result == "done" and type(code) is int else result)

    def gone(self, phone):
        """The device disconnected."""
        self.joins = {j: v for j, v in self.joins.items() if v[0] is not phone}
        self.pairs = {j: p for j, p in self.pairs.items() if j in self.joins and p is not phone}
        if self.ask and phone in self.ask["to"]:
            self.ask["to"].remove(phone)
            if not self.ask["to"] and self.ask["near"] and not self.ask["answer"].done():
                self.ask["answer"].set_result("failed: Onyx was closed")
