"""A chat as devices see it: one page at a time, pictures and files by id, long output shortened.

An id is made here for a file that really is in a chat. A device can only ask for ids, never for a path.
"""
import codeview
import asyncio, base64, hashlib, hmac, json, os, re, secrets, threading
from urllib.parse import quote, unquote, urlsplit

from aiohttp import web

LONG = 20000                      # characters of output that are sent without asking
HEAD, TAIL = 12000, 6000          # what is left of a longer one
PAGE_MOST = 100
KINDS = {"PNG": "image/png", "JPEG": "image/jpeg", "WEBP": "image/webp", "GIF": "image/gif", "BMP": "image/bmp"}
ATTACHED = re.compile(r"(?:\A|\n\n)((?:Attached file: [^\n]+(?:\n|\Z))+)\Z")
LOCAL = re.compile(r"[A-Za-z]:[\\/][^\x00]+")  # a drive of this PC; a network path could be made to sign in somewhere


def shorten(text):
    return text[:HEAD] + f"\n\n… {len(text) - HEAD - TAIL:,} characters left out …\n\n" + text[-TAIL:]


DOES = {"read_file": "Read ", "write_file": "Wrote ", "list_files": "Looked in "}  # tools with a path, in words


class History:
    def __init__(self, folder, roots, note):
        """roots: folders whose files may be offered as attachments. note(file) gives what the library knows about one."""
        self.folder, self.roots, self.note = folder, roots, note
        self.index, self.lock, self.dirty = os.path.join(folder, "media.json"), threading.RLock(), False
        self.found = lambda item: None  # brain.py knows the pictures a tool found
        self.versions = lambda thread, turn: None  # keeper.py knows the versions of edited messages
        self.answers = lambda turns, thread: turns  # asking.py knows what was answered on cards
        self.known, self.where = {}, {}  # (kind, path, time) -> what is told about it; item -> its turn, for shortened output
        try:
            with open(self.index, encoding="utf-8") as f:
                saved = json.load(f)
            self.secret, self.items = saved["secret"], saved["items"]
        except (OSError, ValueError, KeyError):
            self.secret, self.items = secrets.token_hex(32), {}

    def save(self):
        with self.lock:
            if not self.dirty:
                return
            os.makedirs(self.folder, exist_ok=True)
            with open(self.index + ".new", "w", encoding="utf-8") as f:
                json.dump({"secret": self.secret, "items": self.items}, f)
            os.replace(self.index + ".new", self.index)
            self.dirty = False

    # Files behind ids

    def remember(self, path, kind, about):
        """about(info) returns what devices are told besides the id, or None if it cannot be shown."""
        if not LOCAL.fullmatch(path):
            return None
        try:
            info = os.stat(path)
        except OSError:
            info = None
        key = (kind, os.path.normcase(path), info.st_mtime_ns if info else 0)
        with self.lock:
            if key in self.known:
                return self.known[key]
            name = hmac.new(bytes.fromhex(self.secret), "|".join(map(str, key)).encode("utf-8", "surrogatepass"), hashlib.sha256).hexdigest()[:24]
            if info:
                more = self.items[name]["about"] if name in self.items else about(info)
                if more is None:
                    return None
                if name not in self.items:
                    self.items[name], self.dirty = {"path": path, "kind": kind, "about": more}, True
            else:
                more = {}  # it is gone: the id leads nowhere and devices show that
            self.known[key] = {"media": name, **more}
            return self.known[key]

    def picture(self, path):
        def about(info):
            from PIL import Image
            try:
                with Image.open(path) as im:
                    if im.format not in KINDS:
                        return None
                    w, h = im.size
                    return {"width": h, "height": w} if im.getexif().get(274, 1) >= 5 else {"width": w, "height": h}
            except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
                return None
        return self.remember(path, "image", about)

    def file(self, path):
        """Only from the folders attachments come from: the words 'Attached file' can be typed by anyone."""
        if not LOCAL.fullmatch(path):
            return None
        real = os.path.normcase(os.path.realpath(path))
        if not any(real.startswith(os.path.normcase(os.path.realpath(r)) + os.sep) for r in self.roots()):
            return None
        found = self.remember(path, "file", lambda info: {"size": info.st_size})
        return found and {**found, "name": self.title(path)}

    def title(self, path):
        base = os.path.basename(path)
        return self.note(base).get("name") or re.sub(r"^[0-9a-f]{6}-", "", base)

    def made(self, data):
        """A picture a tool returned inside the chat, kept as a file so that it is not sent again and again."""
        try:
            raw = base64.b64decode(data, validate=False)
        except ValueError:
            return None
        path = os.path.join(self.folder, "made", hashlib.sha256(raw).hexdigest()[:32])
        if not os.path.exists(path):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path + ".new", "wb") as f:
                f.write(raw)
            os.replace(path + ".new", path)
        return self.picture(path)

    async def serve(self, request):
        name = request.match_info["id"]
        item = self.items.get(name) if re.fullmatch(r"[0-9a-f]{24}", name) else None
        if not item or not os.path.isfile(item["path"]):
            raise web.HTTPNotFound()
        headers = {"Cache-Control": "private, max-age=31536000, immutable"}  # a changed file gets another id
        if request.query.get("thumb"):
            if item["kind"] != "image":
                raise web.HTTPNotFound()
            try:
                path = await asyncio.to_thread(self.thumb, name, item["path"])
            except (OSError, ValueError):
                raise web.HTTPNotFound()
            return web.FileResponse(path, headers={**headers, "Content-Type": "image/jpeg"})
        if item["kind"] == "image":
            return web.FileResponse(item["path"], headers={**headers, "Content-Type": await asyncio.to_thread(self.kind_of, item["path"])})
        shown = self.title(item["path"])
        plain = re.sub(r"[^\w. ()-]", "_", shown, flags=re.ASCII)
        return web.FileResponse(item["path"], headers={
            **headers, "Content-Type": "application/octet-stream",
            "Content-Disposition": f"attachment; filename=\"{plain}\"; filename*=UTF-8''{quote(shown, safe='')}"})

    @staticmethod
    def kind_of(path):
        from PIL import Image
        try:
            with Image.open(path) as im:
                return KINDS.get(im.format, "application/octet-stream")
        except (OSError, ValueError):
            return "application/octet-stream"

    def thumb(self, name, path):
        small = os.path.join(self.folder, "thumbs", name + ".jpg")
        if not os.path.exists(small):
            from PIL import Image, ImageOps
            os.makedirs(os.path.dirname(small), exist_ok=True)
            with Image.open(path) as im:
                im = ImageOps.exif_transpose(im).convert("RGB")
                im.thumbnail((640, 640))
                new = f"{small}.{secrets.token_hex(3)}"
                im.save(new, "JPEG", quality=82)
            os.replace(new, small)
        return small

    # What is sent of a chat

    def show(self, item, turn=None, thread=None):
        """The item with ids for its pictures and files, and without endless output. The original is not touched."""
        kind = item.get("type")
        if kind == "userMessage":
            edited = None if str(item.get("id")).startswith("answer-") else self.versions(thread, turn)
            return {**item, "content": [self.part(c) for c in item.get("content", [])], **({"versions": edited} if edited else {})}
        if kind == "imageView":
            path = str(item.get("path", ""))
            if path.startswith("file:"):
                path = unquote(urlsplit(path).path).lstrip("/").replace("/", "\\")
            return {**item, **(self.picture(path) or {})}
        if kind == "commandExecution" and (said := codeview.title(str(item.get("command") or ""))):
            item = {**item, "title": said}
        if kind == "mcpToolCall" and item.get("tool") == "edit_file":
            item = {**item, "title": "Edited " + codeview.last(str((item.get("arguments") or {}).get("path") or "a file"))}
        if kind == "mcpToolCall" and item.get("tool") in DOES and isinstance(item.get("arguments"), dict) and item["arguments"].get("path"):
            item = {**item, "title": DOES[item["tool"]] + codeview.last(str(item["arguments"]["path"]))}
        if kind == "commandExecution" and len(item.get("aggregatedOutput") or "") > LONG:
            self.cut(item, turn)
            return {**item, "aggregatedOutput": shorten(item["aggregatedOutput"]), "outputCut": True}
        if kind == "mcpToolCall" and item.get("result"):
            pictures = self.found(item)
            item = {**item, "found": pictures} if pictures else item
            parts, cut = [], False
            for c in item["result"].get("content") or []:
                if isinstance(c, dict) and c.get("type") == "image" and c.get("data"):
                    seen = self.made(c["data"])
                    c = {**{k: v for k, v in c.items() if k != "data"}, **seen} if seen else c
                elif isinstance(c, dict) and len(c.get("text") or "") > LONG:
                    c, cut = {**c, "text": shorten(c["text"])}, True
                parts.append(c)
            if cut:
                self.cut(item, turn)
            return {**item, "result": {**item["result"], "content": parts}, **({"outputCut": True} if cut else {})}
        return item

    def forget(self, path):
        """A file that is gone for good, and its small picture."""
        with self.lock:
            for name in [n for n, i in self.items.items() if os.path.normcase(i["path"]) == os.path.normcase(path)]:
                del self.items[name]
                self.dirty = True
                small = os.path.join(self.folder, "thumbs", name + ".jpg")
                if os.path.exists(small):
                    os.remove(small)
            self.known.clear()
        self.save()

    def cut(self, item, turn):
        if turn:
            with self.lock:
                self.where.pop(item["id"], None)
                self.where[item["id"]] = turn
                while len(self.where) > 5000:
                    self.where.pop(next(iter(self.where)))

    def part(self, c):
        if c.get("type") == "localImage":
            return {**c, **(self.picture(str(c.get("path", ""))) or {})}
        found = ATTACHED.search(c.get("text") or "") if c.get("type") == "text" else None
        if found:
            files = [self.file(line[len("Attached file: "):].strip()) for line in found[1].splitlines() if line.strip()]
            if all(files):  # older apps go on showing 'text'
                return {**c, "plain": c["text"][:found.start()], "files": files}
        return c

    def turns(self, turns, thread=None):
        turns = self.answers(self.hide(turns), thread)
        out = [{**t, "items": [self.show(i, t["id"], thread) for i in t.get("items", [])]} for t in turns]
        self.save()
        return out

    @staticmethod
    def hide(turns):
        """Takes out what is not meant to be read in the chat; see research.py."""
        return turns

    async def event(self, params):
        """An item or a turn that is being told to devices while it happens."""
        item, turn = params.get("item"), params.get("turn")
        if isinstance(item, dict) and item.get("type") in ("userMessage", "imageView", "commandExecution", "mcpToolCall"):
            shown = await asyncio.to_thread(self.show, item, params.get("turnId"), params.get("threadId"))
            await asyncio.to_thread(self.save)
            return {**params, "item": shown}
        if isinstance(turn, dict) and turn.get("items"):
            return {**params, "turn": (await asyncio.to_thread(self.turns, [turn], params.get("threadId")))[0]}
        return params

    async def page(self, call, thread, cursor=None, limit=30):
        """The newest turns before the cursor, oldest first, and the cursor for the ones before those."""
        found = await call("thread/turns/list", {"threadId": thread, "cursor": cursor, "limit": max(1, min(PAGE_MOST, int(limit))),
                                                 "sortDirection": "desc", "itemsView": "full"})
        return await asyncio.to_thread(self.turns, found["data"][::-1], thread), found["nextCursor"]

    async def output(self, call, thread, item):
        """All of a shortened output."""
        def look(entries):
            found = next((e for e in entries if e["id"] == item), None)
            if not found:
                return None
            if found["type"] == "commandExecution":
                return found.get("aggregatedOutput") or ""
            return "\n".join(c.get("text") or "" for c in (found.get("result") or {}).get("content") or [] if isinstance(c, dict))
        turn, cursor = self.where.get(item), None
        while True:
            if turn:
                got = await call("thread/items/list", {"threadId": thread, "turnId": turn, "cursor": cursor, "limit": 100})
                text = look([e["item"] for e in got["data"]])
            else:
                got = await call("thread/turns/list", {"threadId": thread, "cursor": cursor, "limit": 50, "sortDirection": "desc", "itemsView": "full"})
                text = look([i for t in got["data"] for i in t["items"]])
            if text is not None:
                return text
            cursor = got["nextCursor"]
            if not cursor:
                raise RuntimeError("That output is no longer there.")
