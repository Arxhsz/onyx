"""Chats that live on other computers, and the model for them. The protocol is in LINK.md, part 1.

A home (the Mac app, for example) runs its own Codex on its own files and is connected here like a phone.
Devices talk only to this server: it passes operations to the home, and what the home says to everyone.
"""
import asyncio, hashlib, hmac, itertools, json, os, re, secrets, socket, threading, time, tomllib

import aiohttp
from aiohttp import web

import private

PASSED = {"open", "new", "send", "stop", "answer", "mode", "rename", "archive", "compact", "dirs", "earlier", "output", "fork", "transfer", "edit", "delete"}
READS = {"earlier", "output"}  # parts of a chat that can be read anyway
SAID = {"event", "ask", "answered", "mode", "renamed", "archived", "transfer", "thread", "reverted", "deleted"}
LIVE = {"item/commandExecution/outputDelta", "item/fileChange/outputDelta", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta"}
DEVICE, CHAT = re.compile(r"[0-9A-Za-z-]{16,64}"), re.compile(r"[0-9A-Za-z-]{8,64}")
MOST_MODEL, HELD, BEAT = 64 << 20, 900, 8  # bytes of one model request, seconds it may be held, seconds between signs of life
ANSWER = 30  # seconds a home has to answer
MEDIA = re.compile(r"h[0-9a-f]{31}")  # "h" and the start of the SHA-256 of the content
MOST_THUMB, MOST_KEPT = 500 << 10, 1 << 30  # bytes of one thumbnail, and of all full pictures kept here
SIGNS = {b"\xff\xd8\xff": "image/jpeg", b"\x89PNG": "image/png", b"GIF8": "image/gif"}


def version(thread):
    """Changes with every reply. `updatedAt` would not do: it also changes when a chat is only opened."""
    return thread.get("recencyAt") or thread.get("updatedAt")


class Copies:
    """The turns of home chats, one per line, so that a page or a new turn of a very long chat touches only its own lines."""

    def __init__(self, folder):
        self.folder, self.lock, self.starts = folder, threading.Lock(), {}
        os.makedirs(folder, exist_ok=True)

    def path(self, thread):
        return os.path.join(self.folder, thread + ".turns")

    def index(self, thread):
        """Where each turn begins, and the end. None if there is no copy."""
        if thread not in self.starts:
            starts = [0]
            try:
                with open(self.path(thread), "rb") as f:
                    for line in f:
                        if line.endswith(b"\n"):  # a half line is from a write that was cut off
                            starts.append(starts[-1] + len(line))
            except OSError:
                return None
            self.starts[thread] = starts
        return self.starts[thread]

    def write(self, thread, start, turns):
        """Replaces everything from turn `start` on. False if the earlier turns are missing."""
        with self.lock:
            starts = self.index(thread) if start else [0]
            if starts is None or len(starts) <= start:
                return False
            starts = starts[:start + 1]
            lines = [json.dumps(t).encode() + b"\n" for t in turns]
            path = self.path(thread)
            with open(path if start else path + ".new", "r+b" if start else "wb") as f:
                f.seek(starts[-1])
                f.truncate()
                f.writelines(lines)
            if not start:
                os.replace(path + ".new", path)
            for line in lines:
                starts.append(starts[-1] + len(line))
            self.starts[thread] = starts
            return True

    def read(self, thread, end=None, limit=None):
        """Turns up to `end` and the number of the first one; None if there is no copy."""
        with self.lock:
            starts = self.index(thread)
            if starts is None:
                return None
            end = len(starts) - 1 if end is None else max(0, min(end, len(starts) - 1))
            first = max(0, end - limit) if limit else 0
            with open(self.path(thread), "rb") as f:
                f.seek(starts[first])
                return first, [json.loads(line) for line in f.read(starts[end] - starts[first]).splitlines()]

    def remove(self, thread):
        with self.lock:
            self.starts.pop(thread, None)
            try:
                os.remove(self.path(thread))
            except OSError:
                pass


def picture_type(data):
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return next((kind for sign, kind in SIGNS.items() if data.startswith(sign)), None)


def page_size(msg):
    return min(max(int(msg["limit"]), 1), 200) if msg.get("limit") else None


class Homes:
    def __init__(self, app):
        """app is the phone_app module: its settings, `codex` and `library` are used, never changed."""
        self.app = app
        self.folder = os.path.join(os.path.dirname(app.STATE), "onyx-link")
        self.phones = {}    # device id -> its connection, while it is online
        self.chats = {}     # thread id -> {"home", "thread" without turns, "saved": version of the copy, "mode"}
        self.busy_chats, self.asks, self.wanted = set(), {}, set()
        self.begun = {}  # since when they are busy
        self.requests, self.numbers = {}, itertools.count(1)
        self.jobs = {}      # model requests of homes: number -> {"thread", "held"}
        self.control = None  # devices.Control adds itself
        self.copies = Copies(os.path.join(self.folder, "chats"))
        self.media_folder = os.path.join(self.folder, "media")
        self.media, self.fetching = {}, {}  # picture or file id -> chats it is in; id -> request to its home
        os.makedirs(self.media_folder, exist_ok=True)
        try:
            with open(os.path.join(self.folder, "devices.json"), encoding="utf-8") as f:
                saved = json.load(f)
            self.devices, self.chats, self.media, self.seed = saved["devices"], saved["chats"], saved["media"], saved["seed"]
        except (OSError, ValueError, KeyError):
            self.devices, self.seed = {}, secrets.token_hex(32)

    # What is kept on disk

    def save(self):
        path = os.path.join(self.folder, "devices.json")
        private.write(path, json.dumps({"devices": self.devices, "chats": self.chats, "media": self.media, "seed": self.seed}))

    # The key of a home's Codex: good only for the model and the tools, never for chats, approvals or /ws

    def key_for(self, device):
        text = device + self.devices[device]["secret"]
        return f"{device}.{hmac.new(self.seed.encode(), text.encode(), hashlib.sha256).hexdigest()}"

    def key_owner(self, key):
        device = key.partition(".")[0]
        if self.devices.get(device, {}).get("home") and hmac.compare_digest(key.encode(), self.key_for(device).encode()):
            return device

    def forget_chat(self, thread):
        self.chats.pop(thread, None)
        self.busy_chats.discard(thread)
        self.copies.remove(thread)
        for name in [m for m, chats in self.media.items() if thread in chats]:
            self.media[name].remove(thread)
            if not self.media[name]:
                del self.media[name]
                for end in ("", ".thumb"):
                    try:
                        os.remove(os.path.join(self.media_folder, name + end))
                    except OSError:
                        pass

    # What devices are told

    def public(self, device, phone=None):
        if device == "pc":
            return {"id": "pc", "name": socket.gethostname(), "system": "windows", "online": True, "home": True, "steer": True,
                    "control": "off", "you": False}
        d = self.devices[device]
        return {**{k: d[k] for k in ("id", "name", "system", "home", "steer", "control")}, "online": device in self.phones,
                "you": phone is not None and phone.get("device") == device}

    def home_of(self, thread):
        chat = self.chats.get(thread)
        d = self.public(chat["home"] if chat else "pc")
        return {k: d[k] for k in ("id", "name", "system", "online", "steer")}

    async def tell_devices(self, phones=None):
        for phone in list(self.app.codex.phones if phones is None else phones):
            message = {"type": "devices", "devices": [self.public(d, phone) for d in ("pc", *self.devices)]}
            await self.app.codex.tell(message, [phone])

    @staticmethod
    def cursor(cursor):
        """Takes a list cursor made by `merged` apart: Codex's own cursor, and the date the page begins below."""
        theirs, _, before = str(cursor or "").rpartition("|")
        return theirs or None, float(before) if before else None

    def merged(self, message, before=None, search=""):
        """The PC's `threads` message (one page, `next` is Codex's cursor) with the home chats of the same dates in it."""
        ours = [t for t in message["threads"] if t["id"] not in self.chats]
        date = lambda t: t.get("updatedAt") or 0
        after = date(message["threads"][-1]) if message.get("next") and message["threads"] else 0
        theirs = [t for t in (c["thread"] for c in self.chats.values()) if not t.get("hidden") and after <= date(t) and (before is None or date(t) < before)
                  and search.lower() in f"{t.get('name') or ''} {t.get('preview') or ''}".lower()]
        asking = [a["params"].get("threadId") for a in self.asks.values()]
        if self.control:
            asking += [a["params"].get("threadId") for a in self.control.asks.values()]
        self.begun = {t: self.begun.get(t, time.time()) for t in self.busy_chats}
        out = {**message, "since": {**self.begun, **{t: self.app.codex.started[t] for t in message["busy"] if t in self.app.codex.started}},
               "threads": [{**t, "home": self.home_of(t["id"])} for t in sorted(ours + theirs, key=date, reverse=True)],
               "busy": message["busy"] + list(self.busy_chats), "waiting": message["waiting"] + asking}
        if message.get("next"):
            out["next"] = f"{message['next']}|{after}"
        return out

    async def show_copy(self, thread, phones, read_only, limit=None):
        chat, home = self.chats[thread], self.home_of(thread)
        copy = await asyncio.to_thread(self.copies.read, thread, None, limit)
        if copy is None:
            raise RuntimeError(f"{home['name']} has not sent this chat yet.")
        first, turns = copy
        await self.app.codex.tell({"type": "thread", "thread": {**chat["thread"], "turns": turns}, "home": home, "busy": thread in self.busy_chats,
                                   "usage": self.app.codex.usage.get(thread), "mode": chat.get("mode"), "offline": not home["online"],
                                   "readOnly": read_only, "earlier": f"copy:{first}" if first else None}, phones)
        await self.app.brain.show_lines(thread, phones)

    async def show_earlier(self, thread, phone, msg):
        first, turns = await asyncio.to_thread(self.copies.read, thread, int(msg["cursor"][5:]), page_size(msg) or 30) or (0, [])
        await self.app.codex.tell({"type": "earlier", "threadId": thread, "turns": turns, "earlier": f"copy:{first}" if first else None}, [phone])

    # Operations. True means it was handled here.

    async def handle(self, phone, msg):
        op, thread = msg.get("op"), msg.get("threadId")
        if op == "device":
            await self.register(phone, msg)
        elif op == "deviceForget":
            await self.forget(str(msg.get("id")))
        elif op == "homeReply":
            home, future = self.requests.get(str(msg.get("req")), (None, None))
            if future and home == phone.get("device") and not future.done():
                future.set_result(msg)
        elif op == "homeSay":
            await self.said(self.mine(phone), msg.get("message") or {})
        elif op == "homeSync":
            await self.sync(phone, self.mine(phone), msg)
        elif op == "list":
            self.app.in_background(self.tell_devices([phone]))
            return False
        elif op == "transfer" and thread in self.chats and msg.get("to") not in self.app.models.available():
            raise RuntimeError("That model is not on the PC.")
        elif op == "earlier" and str(msg.get("cursor")).startswith("copy:") and thread in self.chats:
            await self.show_earlier(thread, phone, msg)
        elif op in PASSED:
            home = self.target(op, msg)
            if not home:
                return False
            await self.pass_on(phone, home, op, msg)
        else:
            return False
        return True

    def mine(self, phone):
        device = phone.get("device")
        if not device or not self.devices[device]["home"] or self.phones.get(device) is not phone:
            raise RuntimeError("This device is not registered as a home.")
        return device

    def target(self, op, msg):
        """The home an operation is for; None is the PC."""
        if op == "answer":
            ask = self.asks.get(str(msg.get("key")))
            return ask and ask["home"]
        if op in ("new", "dirs"):
            home = msg.get("home")
            if home in (None, "", "pc"):
                return None
            if home not in self.devices or not self.devices[home]["home"]:
                raise RuntimeError("That computer is not known here.")
            return home
        chat = self.chats.get(msg.get("threadId"))
        return chat and chat["home"]

    async def register(self, phone, msg):
        if not phone.get("native"):
            raise RuntimeError("A web page cannot be a device.")
        device, secret = str(msg.get("id")), str(msg.get("secret"))
        if not DEVICE.fullmatch(device) or len(secret) < 16 or phone.get("device") not in (None, device):
            raise RuntimeError("The device id is not valid.")
        proof, known = hashlib.sha256(secret.encode()).hexdigest(), self.devices.get(device)
        if known and not hmac.compare_digest(known["secret"], proof):
            raise RuntimeError("That id belongs to another device.")
        if not known and len(self.devices) >= 20:
            raise RuntimeError("There are too many devices. Remove one first.")
        old = self.phones.get(device)
        self.devices[device] = {
            "id": device, "secret": proof, "name": str(msg.get("name") or "Computer").strip()[:60], "system": str(msg.get("system"))[:20],
            "home": msg.get("home") is True, "steer": msg.get("steer") is True,
            "control": msg.get("control") if msg.get("control") in ("ask", "full") else "off",
            **{k: False for k in ("act", "see") if msg.get(k) is False},  # what macOS has not allowed yet
            "abilities": [str(a)[:30] for a in msg.get("abilities", [])[:40]]}
        phone["device"] = device
        self.phones[device] = phone
        if old is not None and old is not phone:  # the app came back before the old connection was noticed to be dead
            old["device"] = None
            self.app.in_background(old.close())
        self.save()
        await phone.send_json({"type": "deviceOk", "id": device, **({"key": self.key_for(device)} if self.devices[device]["home"] else {})})
        await self.tell_devices()

    async def forget(self, device):
        if device in self.phones:
            raise RuntimeError("That computer is online. Sign out or close Onyx there first.")
        if self.devices.pop(device, None):
            for thread in [t for t, c in self.chats.items() if c["home"] == device]:
                self.forget_chat(thread)
            self.save()
            await self.tell_devices()
            await self.app.codex.tell({"type": "relist"})

    async def gone(self, phone):
        """A connection has ended."""
        device = phone.get("device")
        if not device or self.phones.get(device) is not phone:
            return
        del self.phones[device]
        for home, future in list(self.requests.values()):
            if home == device and not future.done():
                future.set_result({"error": f"{self.devices[device]['name']} went offline."})
        await self.drop_asks(device)
        self.busy_chats -= {t for t, c in self.chats.items() if c["home"] == device}
        if self.control:
            await self.control.gone(device)
        await self.tell_devices()
        await self.app.codex.tell({"type": "relist"})

    async def drop_asks(self, home):
        for key in [k for k, a in self.asks.items() if a["home"] == home]:
            del self.asks[key]
            await self.app.codex.tell({"type": "answered", "key": key})

    # Server to home

    async def pass_on(self, phone, home, op, msg):
        device, thread, itself = self.devices[home], msg.get("threadId"), phone.get("device") == home
        online, allowed = home in self.phones, device["steer"] or itself or op in READS
        if op == "open":
            phone["thread"], phone["limit"] = thread, page_size(msg)
            self.app.codex.unread.discard(thread)
            if not online or not allowed:
                await self.show_copy(thread, [phone], True, phone["limit"])
                return
        if not online:
            raise RuntimeError(f"{device['name']} is offline. Open Onyx there to use its chats.")
        if not allowed:
            raise RuntimeError(f"Control from other devices is off on {device['name']}. Switch it on in Onyx there.")
        out = {k: v for k, v in msg.items() if k != "home"}
        if op == "answer":
            out["key"] = self.asks[msg["key"]]["key"]
        if op in ("send", "edit"):
            out = await self.attach(out)
        number = await self.request(home, out, phone.get("device"))
        # the answer may come over the very connection that asked, so its reader must not wait here
        self.app.in_background(self.finish(phone, home, op, thread, number))

    async def rename(self, thread, name):
        """A title that was made here. The home keeps it; one that is offline gets to know when it is asked again."""
        chat = self.chats[thread]
        await self.request(chat["home"], {"op": "rename", "threadId": thread, "name": name})
        chat["thread"]["name"] = name
        self.save()

    async def request(self, home, msg, sender=None):
        """Sends a homeDo and returns its number, for `answer`."""
        if home not in self.phones:
            raise RuntimeError(f"{self.devices[home]['name']} went offline.")
        number = str(next(self.numbers))
        self.requests[number] = (home, asyncio.get_running_loop().create_future())
        name = self.devices.get(sender, {}).get("name", "Another device")
        await self.app.codex.tell({"type": "homeDo", "req": number, "msg": msg, "from": {"id": sender, "name": name}}, [self.phones[home]])
        return number

    async def answer(self, number):
        home, future = self.requests[number]
        try:
            reply = await asyncio.wait_for(future, ANSWER)
        except asyncio.TimeoutError:
            raise RuntimeError(f"{self.devices[home]['name']} did not answer.")
        finally:
            self.requests.pop(number, None)
        if reply.get("error"):
            raise RuntimeError(str(reply["error"])[:500])
        return reply.get("messages", [])

    async def finish(self, phone, home, op, asked, number):
        tell = self.app.codex.tell
        try:
            for message in await self.answer(number):
                kind = message.get("type")
                if kind == op and kind in READS and message.get("threadId") == asked:
                    self.note_media(asked, message)
                    await tell(message, [phone])
                if op == "fork" and kind == "forked":
                    await tell(message, [phone])
                    await tell({"type": "relist"})
                if kind == "dirs":
                    await tell({**message, "home": home}, [phone])
                if kind != "thread":
                    continue
                thread = message["thread"]["id"]
                if not self.keep(home, message["thread"], message.get("mode")):
                    raise RuntimeError("That chat does not belong to this computer.")
                self.note_media(thread, message["thread"])
                self.save()
                if op == "fork":
                    continue  # the device opens it itself
                phone["thread"] = thread
                (self.busy_chats.add if message.get("busy") else self.busy_chats.discard)(thread)
                await tell({**message, "home": self.home_of(thread), "offline": False,
                            "usage": message.get("usage") or self.app.codex.usage.get(thread)}, [phone])
                await self.app.brain.show_lines(thread, [phone])
                for ask in [a for a in self.asks.values() if a["params"].get("threadId") == thread]:
                    await tell(self.ask_message(ask), [phone])
                if op == "new":
                    await tell({"type": "relist"})
        except (RuntimeError, KeyError, TypeError, AttributeError) as e:
            await tell({"type": "error", "message": str(e) or type(e).__name__}, [phone])

    async def attach(self, msg):
        """Files are not sent along: the home fetches them from here before it starts."""
        library, found = self.app.library, []
        for kind, names in (("file", msg.pop("files", None) or []), ("image", msg.pop("images", None) or [])):
            for name in names[:4]:
                file = os.path.basename(str(name))
                path = os.path.join(self.app.UPLOADS, file)
                if not os.path.isfile(path):
                    raise RuntimeError("An attachment did not arrive. Add it again.")
                shown = library.notes.get(file, {}).get("name") or file
                found.append({"kind": kind, "name": shown, "size": os.path.getsize(path), "url": "/link/file/" + file})
                library.note(file, thread=msg.get("threadId"))
        for item in await library.chosen(msg.pop("library", None)):
            found.append({"kind": item["kind"], "name": item["name"], "size": item["size"], "url": "/library/" + item["id"]})
            library.note(item["file"], thread=msg.get("threadId"))
        if found:
            self.app.in_background(library.changed())
            msg["attachments"] = found
        return msg

    async def file(self, request):
        path = os.path.join(self.app.UPLOADS, os.path.basename(request.match_info["name"].replace("\\", "/")))
        if not os.path.isfile(path):
            raise web.HTTPNotFound()
        return web.FileResponse(path, headers={"Content-Type": "application/octet-stream", "Content-Disposition": "attachment"})

    # Home to server

    def keep(self, home, thread, mode=None):
        """Remembers a chat's title and dates. False if it is not this home's chat."""
        name = str(thread.get("id"))
        old = self.chats.get(name)
        if not CHAT.fullmatch(name) or (old and old["home"] != home) or name in self.app.codex.cwds:
            return False
        self.chats[name] = {"home": home, "thread": {k: v for k, v in thread.items() if k not in ("turns", "home")},
                            "saved": old and old["saved"], "mode": mode or (old and old.get("mode"))}
        return True

    async def sync(self, phone, home, msg):
        modes = msg.get("modes") or {}
        threads = [t for t in msg.get("threads", [])[:200] if self.keep(home, t, modes.get(t.get("id")))]
        there = {t["id"] for t in threads}
        for thread in [t for t, c in self.chats.items() if c["home"] == home and t not in there]:
            self.forget_chat(thread)
        self.busy_chats = {t for t in self.busy_chats if t in self.chats and t not in there} | (there & set(msg.get("busy", [])))
        await self.drop_asks(home)
        want = [t["id"] for t in threads if self.chats[t["id"]]["saved"] != version(t)]
        self.wanted |= set(want)
        self.save()
        await phone.send_json({"type": "homeWant", "threads": want})
        for thread in there - set(want):
            await self.refresh(thread)  # no longer offline
        for ask in msg.get("asks", []):
            await self.said(home, {**ask, "type": "ask"})
        await self.app.codex.tell({"type": "relist"})

    async def refresh(self, thread):
        """Devices that have the chat open see it anew."""
        home = self.home_of(thread)
        for p in [p for p in self.app.codex.phones if p.get("thread") == thread]:
            await self.show_copy(thread, [p], not home["online"] or not (home["steer"] or p.get("device") == home["id"]), p.get("limit"))

    def sender(self, request):
        """The device behind a request that carries its secret."""
        device = request.headers.get("X-Onyx-Device", "")
        proof = hashlib.sha256(request.headers.get("X-Onyx-Secret", "").encode()).hexdigest()
        if device not in self.devices or not hmac.compare_digest(self.devices[device]["secret"], proof):
            raise web.HTTPForbidden(text="unknown device")
        return device

    async def put_chat(self, request):
        """The chat from turn `from` on replaces that part of the copy. `more`: another piece follows."""
        home, thread = self.sender(request), request.match_info["id"]
        data = await asyncio.to_thread(json.loads, await request.read())
        # only chats that are listed: a late copy must not bring an archived one back
        if self.chats.get(thread, {}).get("home") != home:
            raise web.HTTPNotFound(text="not a listed chat of this home")
        if data.get("id") != thread or not isinstance(data.get("turns"), list):
            raise web.HTTPBadRequest(text="not a chat")
        if not await asyncio.to_thread(self.copies.write, thread, max(0, int(request.query.get("from", 0))), data["turns"]):
            raise web.HTTPConflict(text="send the whole chat")
        if thread not in self.chats:  # archived while it was written
            self.forget_chat(thread)
            return web.json_response({"ok": True})
        self.keep(home, data)
        self.note_media(thread, data["turns"])
        unfinished = request.query.get("more") or (data["turns"] and data["turns"][-1].get("status") == "inProgress")
        self.chats[thread]["saved"] = None if unfinished else version(data)
        self.save()
        if not request.query.get("more") and (thread in self.wanted or home not in self.phones):  # events were missed
            self.wanted.discard(thread)
            await self.refresh(thread)
        return web.json_response({"ok": True})

    # Pictures and files of home chats

    def note_media(self, thread, node):
        """Remembers which ids are in which chat. Only those are ever asked for, or accepted."""
        if isinstance(node, dict):
            name = node.get("media")
            if isinstance(name, str) and MEDIA.fullmatch(name) and thread not in self.media.setdefault(name, []):
                self.media[name].append(thread)
            node = node.values()
        elif not isinstance(node, list):
            return
        for child in node:
            if isinstance(child, (dict, list)):
                self.note_media(thread, child)

    async def put_media(self, request):
        home, name, thumb = self.sender(request), request.match_info["id"], bool(request.query.get("thumb"))
        if not any(self.chats.get(t, {}).get("home") == home for t in self.media.get(name, [])):
            raise web.HTTPNotFound(text="not in a chat of this home")
        data = await request.read()
        if thumb and (len(data) > MOST_THUMB or not picture_type(data)):
            raise web.HTTPBadRequest(text="not a small picture")
        if not thumb and hashlib.sha256(data).hexdigest()[:31] != name[1:]:
            raise web.HTTPBadRequest(text="the content does not match its id")
        await asyncio.to_thread(self.write_media, name + (".thumb" if thumb else ""), data)
        return web.json_response({"ok": True})

    def write_media(self, file, data):
        path = os.path.join(self.media_folder, file)
        with open(path + ".new", "wb") as f:
            f.write(data)
        os.replace(path + ".new", path)
        # the home has the originals, so the oldest full copies can go; thumbnails stay
        full = sorted((e.stat().st_mtime, e.stat().st_size, e.path) for e in os.scandir(self.media_folder) if MEDIA.fullmatch(e.name))
        size = sum(f[1] for f in full)
        for _, one, old in full:
            if size <= MOST_KEPT or old == path:
                break
            os.remove(old)
            size -= one

    def owns(self, name):
        """GET /media/<id> of phone_app.py asks this first."""
        return name in self.media

    async def serve_media(self, request):
        name, thumb = request.match_info["id"], bool(request.query.get("thumb"))
        full = os.path.join(self.media_folder, name)
        path = full + ".thumb" if thumb else full
        if not os.path.isfile(path):
            key = (name, thumb)
            if key not in self.fetching:  # several devices ask at once
                self.fetching[key] = asyncio.ensure_future(self.fetch_media(name, thumb))
                self.fetching[key].add_done_callback(lambda _: self.fetching.pop(key, None))
            await asyncio.shield(self.fetching[key])
        path = path if os.path.isfile(path) else full
        if not os.path.isfile(path):
            raise web.HTTPNotFound()
        with open(path, "rb") as f:
            kind = picture_type(f.read(16))
        headers = {"Content-Type": kind or "application/octet-stream", "X-Content-Type-Options": "nosniff"}
        return web.FileResponse(path, headers=headers if kind else {**headers, "Content-Disposition": "attachment"})

    async def fetch_media(self, name, thumb):
        for thread in self.media.get(name, []):
            home = self.chats.get(thread, {}).get("home")
            if home in self.phones:
                try:
                    await self.answer(await self.request(home, {"op": "media", "threadId": thread, "media": name, "thumb": thumb}))
                    return
                except RuntimeError:
                    pass

    # What a home says

    @staticmethod
    def ask_message(ask):
        return {"type": "ask", "key": ask["shown"], "id": ask["shown"], "method": ask["method"], "params": ask["params"]}

    async def said(self, home, message):
        kind, codex = message.get("type"), self.app.codex
        params = message.get("params") or {}
        thread = message.get("threadId") or params.get("threadId")
        if kind not in SAID or (thread in self.chats and self.chats[thread]["home"] != home) or thread in codex.cwds:
            return
        if kind == "thread":  # a new chat of the home, for example after a transfer
            if self.keep(home, message.get("thread") or {}):
                self.save()
                await codex.tell({"type": "relist"})
            return
        chat = self.chats.get(thread)
        if chat:
            self.note_media(thread, params)
        if kind == "ask":
            shown = f"{home}:{message.get('key')}"
            ask = self.asks[shown] = {"home": home, "key": message.get("key"), "shown": shown, "method": message.get("method"), "params": params}
            await codex.tell(self.ask_message(ask))
            self.notify(thread, "Needs your approval")
            return
        if kind == "answered":
            shown = f"{home}:{message.get('key')}"
            if self.asks.pop(shown, None):
                await codex.tell({"type": "answered", "key": shown})
            return
        if kind == "event":
            method = str(message.get("method"))
            if self.control:
                self.control.announce(home, method, params)
            item = params.get("item") or {}
            if chat and not chat["thread"].get("parentThreadId") and method == "item/completed" and item.get("type") == "userMessage":  # said on whatever device: "remember this" counts here too
                await self.app.brain.message_came(thread, params.get("turnId"))
                await self.app.brain.listen(thread, "\n".join(c.get("text") or "" for c in item.get("content") or [] if c.get("type") == "text"))
            if method in LIVE:
                await codex.tell({"type": "event", "method": method, "params": params}, [p for p in codex.phones if p.get("thread") == thread])
                return
            if method == "thread/tokenUsage/updated":
                codex.usage[thread] = params.get("tokenUsage")
            elif method == "turn/started" and chat:
                self.busy_chats.add(thread)
                self.begun[thread] = time.time()
                chat["thread"]["updatedAt"] = int(time.time())
                self.app.titles.begin(thread)
            elif method == "turn/completed" and chat:
                self.busy_chats.discard(thread)
                self.app.brain.settle(thread)
                self.app.browser.over(thread)
                self.app.lineup.done(thread, (params.get("turn") or {}).get("status"))
                if (params.get("turn") or {}).get("status") == "completed":
                    self.app.brain.ended(thread)
                codex.unread.add(thread)
                turn = params.get("turn") or {}
                if turn.get("status") != "interrupted":
                    self.notify(thread, "Stopped with an error" if turn.get("error") else "Reply ready")
            message = {"type": "event", "method": method, "params": params}
        elif not chat:
            return
        elif kind == "mode":
            chat["mode"] = message.get("mode")
            self.save()
        elif kind == "renamed":
            chat["thread"]["name"] = str(message.get("name"))[:80]
            self.save()
        elif kind in ("archived", "deleted"):
            self.app.keeper.forget({thread})
            self.app.keeper.save()
            self.forget_chat(thread)
            self.save()
        await codex.tell(message)

    def notify(self, thread, what):
        if not self.app.codex.visible and thread in self.chats:
            chat = self.chats[thread]["thread"]
            name = (chat.get("name") or chat.get("preview") or "Chat").translate(private.MARKS).split("\n")[0][:60]
            self.app.in_background(self.app.push({"title": what, "body": name, "chat": thread}))

    # The model for other computers

    def modelling(self):
        """The model is working for a home right now."""
        return any(not j["held"] for j in self.jobs.values())

    def busy(self, paused=frozenset()):
        """A home's chat is running. One that is held or paused does not count, or it and a picture would wait for each other."""
        held = {j["thread"] for j in self.jobs.values() if j["held"]} | paused
        return any(not j["held"] and j["thread"] not in paused for j in self.jobs.values()) or bool(self.busy_chats - held)

    def model_away(self):
        return bool(self.app.studio.away or self.app.codex.switching)

    async def wait_for_model(self):
        while self.model_away():
            if self.app.studio.away and not self.app.studio.job and not self.app.studio.queue:
                await self.app.studio.bring_back()
            await asyncio.sleep(0.5)

    def observe(self, method, params):
        """Called for each Codex event of the PC."""
        if self.control:
            self.control.announce(None, method, params)

    async def config(self, request):
        def read():
            with open(os.path.join(self.app.HOME, ".codex", "local.config.toml"), "rb") as f:
                profile = tomllib.load(f)
            with open(profile["model_catalog_json"], encoding="utf-8") as f:
                return profile, json.load(f)
        profile, catalog = await asyncio.to_thread(read)
        if request.query.get("system") == "mac":
            for model in catalog["models"]:
                model["base_instructions"] = model["base_instructions"].replace("Windows PC", "Mac").replace("PowerShell", "zsh")
        return web.json_response({"model": profile["model"], "contextWindow": profile.get("model_context_window"),
                                  "compactsAt": profile.get("model_auto_compact_token_limit"),
                                  "compactPrompt": profile.get("compact_prompt") or getattr(self.app, "COMPACT_PROMPT", None),
                                  "effort": profile.get("model_reasoning_effort"), "catalog": catalog})

    async def personal(self, body, thread=""):
        """Adds what the user wrote under Personal to a request, after the app's own rules. Done here for every request, so a change
        counts at once, compacting cannot lose it, and it is never stored on the other computer."""
        kind = await asyncio.to_thread(self.app.models.current) or "chat"
        text = self.app.personal_text(kind)

        def add():
            return json.dumps(self.app.brain.for_home(json.loads(body), thread, kind, text)).encode()
        return await asyncio.to_thread(add)

    async def model(self, request):
        """One request of a home's Codex. The relay gives it a place beside the other chats."""
        body = bytearray()
        async for part in request.content.iter_chunked(1 << 18):
            body += part
            if len(body) > MOST_MODEL:
                raise web.HTTPRequestEntityTooLarge(max_size=MOST_MODEL, actual_size=len(body))
        thread, number, shown = request.headers.get("thread-id", ""), next(self.numbers), None
        out = web.StreamResponse(headers={"Content-Type": "text/event-stream", "Cache-Control": "no-store"})
        job = self.jobs[number] = {"thread": thread, "held": True}

        async def show(why):
            nonlocal shown
            if why != shown:
                shown = why
                await self.app.codex.tell({"type": "modelWait", "threadId": thread, "why": why})

        async def alive(work, most):
            """Waits for work with signs of life, and gives up when the home does."""
            task, end = asyncio.ensure_future(work), time.monotonic() + most
            try:
                while not (await asyncio.wait({task}, timeout=BEAT))[0]:
                    if request.transport is None or request.transport.is_closing():
                        raise ConnectionResetError
                    if time.monotonic() > end:
                        raise RuntimeError("The model did not become free.")
                    if not out.prepared:
                        await out.prepare(request)
                    await out.write(b": waiting\n\n")
                return task.result()
            finally:
                task.cancel()

        async def fail(text):
            if not out.prepared:
                return web.json_response({"error": {"message": text, "type": "server_error"}}, status=503)
            event = {"type": "response.failed", "response": {"id": f"resp_{number}", "status": "failed", "output": [],
                                                              "error": {"code": "server_error", "message": text}}}
            await out.write(b"event: response.failed\ndata: " + json.dumps(event).encode() + b"\n\n")
            return out

        try:
            if self.model_away():
                await show("loading" if self.app.codex.switching else "picture")
                await alive(self.wait_for_model(), HELD)
            job["held"] = False
            headers = {"Content-Type": "application/json", **({"thread-id": thread} if thread else {})}
            up = await alive(self.app.codex.session.post(
                f"http://127.0.0.1:{self.app.RELAY}/v1/responses", data=await self.personal(bytes(body), thread), headers=headers,
                timeout=aiohttp.ClientTimeout(total=None, sock_read=1800)), 1800)
            async with up:
                if up.status != 200:
                    text = (await up.text())[:2000]
                    return await fail(text) if out.prepared else web.Response(status=up.status, text=text, content_type="application/json")
                if not out.prepared:
                    await out.prepare(request)
                async for part in up.content.iter_any():
                    await show(None)
                    await out.write(part)
            return out
        except ConnectionResetError:
            return out
        except (aiohttp.ClientError, asyncio.TimeoutError, RuntimeError, ValueError, KeyError, TypeError, AttributeError) as e:
            return await fail(str(e) or "The model stopped.")
        finally:
            del self.jobs[number]
            await show(None)

    # What phone_app.py needs

    def allowed(self, request):
        """For addresses under /model/ and /link/: signed in, and never from a web page."""
        if request.headers.get("Origin") or request.headers.get("Sec-Fetch-Mode"):
            return False
        return self.app.logged_in(request) or bool(self.control and self.control.trusted(request))

    def routes(self):
        ours = [web.get("/model/config", self.config), web.post("/model/v1/responses", self.model),
                web.put("/link/chat/{id}", self.put_chat), web.put("/link/media/{id}", self.put_media),
                web.get("/link/file/{name}", self.file)]
        return ours + (self.control.routes() if self.control else [])
