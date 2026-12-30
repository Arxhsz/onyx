"""What stands beside a chat apart from the browser: the code while the AI writes it, and the files of the chat to look at.

Live code comes from the relay, which sees every word of the model (`/writing`). It is only asked while a device has that tab open. The devices get
sections, one for each call, and of a section only the lines that are new: `keep` says how many of the lines before stay.
Files are those in the chat's folder and those that the AI itself has written. The page of a file never runs anything: pictures, films, sound and PDFs go out
under their own type, everything else is text.
"""
import asyncio, mimetypes, os

import aiohttp
from aiohttp import web

import codeview

LINES, TEXT, PAUSE = 600, 400_000, .25
SECRET = {"browser-profile", "onyx-signins.json", "id_rsa", "id_ed25519"}
MEDIA = {"image/png": "image", "image/jpeg": "image", "image/gif": "image", "image/webp": "image", "image/bmp": "image", "image/x-icon": "image", "image/vnd.microsoft.icon": "image",
         "image/heic": "image", "image/svg+xml": "image", "video/mp4": "video", "video/quicktime": "video", "video/webm": "video", "video/x-m4v": "video", "audio/mpeg": "audio", "audio/wav": "audio",
         "audio/x-wav": "audio", "audio/mp4": "audio", "audio/x-m4a": "audio", "audio/ogg": "audio", "audio/flac": "audio", "audio/x-flac": "audio", "application/pdf": "pdf"}


def kind_of(path):
    return MEDIA.get(mimetypes.guess_type(path)[0] or {".webp": "image/webp", ".m4a": "audio/mp4", ".m4v": "video/x-m4v"}.get(os.path.splitext(path)[1].lower(), ""), "text")


class Bench:
    def __init__(self, app):
        self.app, self.watching, self.tasks, self.shown, self.touched = app, {}, {}, {}, {}

    # Files

    def root(self, thread):
        return os.path.realpath(self.app.codex.cwds.get(thread) or self.app.WORKSPACE)

    def place(self, thread, wanted):
        """The real path, if this chat may show it."""
        if thread in self.app.link.chats:
            raise RuntimeError("This chat works on another computer. Its files can only be opened there.")
        root = self.root(thread)
        path = os.path.realpath(os.path.join(root, str(wanted or "").removeprefix("file:///")))
        inside = os.path.normcase(path + os.sep).startswith(os.path.normcase(root).rstrip(os.sep) + os.sep)
        parts = os.path.normcase(path).split(os.sep)
        if any(p.startswith(".") or p in SECRET for p in parts) or path.startswith("\\\\"):
            raise RuntimeError("Hidden and private files are not shown here.")
        if not inside and os.path.normcase(path) not in self.touched.get(thread, ()):
            raise RuntimeError("That file is not in this chat's folder.")
        return path

    def touch(self, thread, paths):
        kept = self.touched.setdefault(thread, {})
        for p in paths:
            kept.pop(os.path.normcase(os.path.realpath(p)), None)
            kept[os.path.normcase(os.path.realpath(p))] = p
        while len(kept) > 100:
            kept.pop(next(iter(kept)))

    def folder(self, thread, path):
        with os.scandir(path) as entries:
            found = [e for e in entries if not e.name.startswith((".", "$")) and e.name.lower() not in SECRET]
        items = []
        for e in sorted(found, key=lambda e: (not e.is_dir(), e.name.lower()))[:500]:
            try:
                items.append({"name": e.name, "folder": e.is_dir(), "size": 0 if e.is_dir() else e.stat().st_size, "kind": "folder" if e.is_dir() else kind_of(e.name)})
            except OSError:
                pass
        root = self.root(thread)
        up = None if os.path.normcase(path) == os.path.normcase(root) else os.path.dirname(path)
        recent = [p for p in reversed(self.touched.get(thread, {}).values()) if os.path.isfile(p)][:12] if up is None else []
        return {"type": "look", "threadId": thread, "path": path, "name": codeview.last(path), "folder": True, "up": up, "items": items, "recent": recent}

    def file(self, thread, path):
        size, kind = os.path.getsize(path), kind_of(path)
        out = {"type": "look", "threadId": thread, "path": path, "name": os.path.basename(path), "folder": False, "size": size, "kind": kind}
        if kind == "text" or path.lower().endswith(".svg"):
            with open(path, "rb") as f:
                raw = f.read(TEXT)
            if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
                text = raw.decode("utf-16", "replace")
            elif b"\0" in raw[:8000]:
                return {**out, "kind": "other"}
            else:
                try:
                    text = raw.decode("utf-8-sig")
                except UnicodeDecodeError as e:  # cut in the middle of a letter, or an old file
                    text = raw[:e.start].decode("utf-8-sig") if size > TEXT and e.start > len(raw) - 4 else raw.decode("cp1252", "replace")
            out.update(text=text.replace("\r\n", "\n"), cut=size > TEXT)
        return out

    async def serve(self, request):
        if not self.app.logged_in(request):
            raise web.HTTPUnauthorized()
        try:
            path = self.place(request.query.get("threadId", ""), request.query.get("path", ""))
        except RuntimeError:
            raise web.HTTPNotFound()
        if kind_of(path) == "text" or not os.path.isfile(path):
            raise web.HTTPNotFound()
        kind = mimetypes.guess_type(path)[0] or "application/octet-stream"
        head = {"Content-Type": kind, "X-Content-Type-Options": "nosniff", "Cache-Control": "no-store", "Cross-Origin-Resource-Policy": "same-origin"}
        if kind != "application/pdf":
            head["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; sandbox"
        return web.FileResponse(path, headers=head)

    def routes(self):
        return [web.get("/look/file", self.serve)]

    # Live code

    async def handle(self, phone, msg):
        op, thread = msg.get("op"), msg.get("threadId")
        if op == "look":
            try:
                path = self.place(thread, msg.get("path"))
                if not os.path.exists(path):
                    raise RuntimeError("That file is not there any more.")
                out = await asyncio.to_thread(self.folder if os.path.isdir(path) else self.file, thread, path)
            except (RuntimeError, OSError, ValueError) as e:
                wanted = str(msg.get("path") or "")
                out = {"type": "look", "threadId": thread, "path": wanted, "name": codeview.last(wanted), "folder": not wanted, "size": 0, "kind": "gone", "up": None, "items": [], "recent": [],
                       "why": str(e) if isinstance(e, RuntimeError) else "Windows did not let Onyx read that."}
            await phone.send_json(out)
        elif op == "watchCode":
            self.leave(phone)
            if msg.get("on") and thread and phone.get("thread") == thread:
                self.watching.setdefault(thread, set()).add(phone)
                await self.send_all(thread, phone)
                if thread not in self.tasks or self.tasks[thread].done():
                    self.tasks[thread] = asyncio.create_task(self.follow(thread))
        else:
            if op in ("open", "new"):
                self.leave(phone)
            return False
        return True

    def leave(self, phone):
        for thread in list(self.watching):
            self.watching[thread].discard(phone)
            if not self.watching[thread]:
                del self.watching[thread]

    @staticmethod
    def message(thread, section, keep, first=False):
        rows = section["rows"][keep:]
        return {"type": "coding", "threadId": thread, "id": section["n"], "title": section["title"], "path": section["path"], "what": section["what"], "done": section["done"],
                "keep": keep, "lines": [line[:400] for _, line in rows], "marks": "".join(mark for mark, _ in rows), "first": first}

    async def send_all(self, thread, phone):
        kept = self.shown.get(thread) or {}
        sections = [s for s in kept.values() if s["title"]]
        if not sections:
            return await phone.send_json({"type": "coding", "threadId": thread, "id": 0, "title": "", "lines": [], "marks": "", "keep": 0, "done": True, "first": True, "path": "", "what": ""})
        for n, s in enumerate(sections):
            await phone.send_json(self.message(thread, s, 0, n == 0))

    async def follow(self, thread):
        """Asks the relay while somebody looks."""
        kept = self.shown.setdefault(thread, {})
        while len(self.shown) > 6 and next(iter(self.shown)) != thread:
            self.shown.pop(next(iter(self.shown)))
        while self.watching.get(thread):
            newest = max(kept, default=0)
            now = kept.get(newest)
            try:
                async with self.app.codex.session.get(f"http://127.0.0.1:{self.app.RELAY}/writing", params={"thread": thread, "n": newest, "have": len(now["text"]) if now else 0},
                                                      timeout=aiohttp.ClientTimeout(total=5)) as reply:
                    calls = await reply.json(content_type=None) if reply.status == 200 else []
            except (aiohttp.ClientError, asyncio.TimeoutError, ValueError):
                calls = []
            for call in calls:
                await self.take(thread, kept, call)
            while len(kept) > 30:
                kept.pop(min(kept))
            await asyncio.sleep(PAUSE if self.app.codex.turns or self.app.link.busy() else 1)

    async def take(self, thread, kept, call):
        s = kept.setdefault(call["n"], {"n": call["n"], "text": "", "title": "", "path": "", "what": "", "rows": [], "done": False})
        text = s["text"][:call["from"]] + call["text"]
        if text == s["text"] and call["done"] == s["done"]:
            return
        view = codeview.view(call["name"], text, call["done"])
        s["text"] = text
        if not view:
            s["done"] = call["done"]
            return
        before, changed = s["rows"], any(s[k] != view[k] for k in ("title", "path", "what")) or s["done"] != call["done"]
        view["rows"] = view["rows"][-LINES:]
        s.update(view, done=call["done"])
        if view["path"] and os.path.isabs(view["path"]) and call["done"]:
            self.touch(thread, [view["path"]])
        keep = 0
        while keep < min(len(before), len(s["rows"])) and before[keep] == s["rows"][keep]:
            keep += 1
        if changed or keep < len(s["rows"]) or keep < len(before):
            await self.app.codex.tell(self.message(thread, s, keep), list(self.watching.get(thread, ())))
