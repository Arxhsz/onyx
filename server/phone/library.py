"""Everything uploaded or drawn, in one list for all devices.

The folders themselves are the truth; library.json only adds the original name, the chat and picture sizes.
Ids are made from the file name and looked up in the list, so an id can never lead to any other file.
"""
import asyncio, hashlib, json, mimetypes, os, re, threading, time
from urllib.parse import quote

from aiohttp import web

PICTURES = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp"}
MOST = 2000


class Library:
    def __init__(self, uploads, studio, extra, index, tell):
        """extra is a folder with pictures drawn by the older command line tool."""
        self.uploads, self.studio, self.extra, self.index, self.tell = uploads, studio, extra, index, tell
        self.lock = threading.Lock()
        self.finder = None  # finder.Finder, once it is hooked in: finds things by what is in them
        try:
            with open(index, encoding="utf-8") as f:
                self.notes = json.load(f)
        except (OSError, ValueError):
            self.notes = {}

    def note(self, file, **more):
        with self.lock:
            self.notes.setdefault(file, {}).update(more)
            self.save()

    def save(self):
        os.makedirs(os.path.dirname(self.index), exist_ok=True)
        with open(self.index + ".new", "w", encoding="utf-8") as f:
            json.dump(self.notes, f)
        os.replace(self.index + ".new", self.index)

    def size(self, path, note):
        if "width" not in note:
            from PIL import Image
            try:
                with Image.open(path) as im:
                    note["width"], note["height"] = im.size
            except (OSError, ValueError, Image.DecompressionBombError):
                note["width"] = note["height"] = 0
            return True
        return False

    def scan(self):
        """id -> item, newest first; 'path' and 'file' stay on the PC."""
        found = []
        drawn = {p["id"] + ".png": p for p in self.studio.pictures}
        with self.lock:
            changed = False
            for folder, source in ((self.uploads, "upload"), (self.studio.folder, "generated"), (self.extra, "generated")):
                try:
                    entries = list(os.scandir(folder))
                except OSError:
                    continue
                for entry in entries:
                    ending = os.path.splitext(entry.name)[1].lower()
                    if entry.is_symlink() or not entry.is_file() or (source == "generated" and ending not in PICTURES):
                        continue
                    picture = drawn.get(entry.name)
                    if folder == self.studio.folder and not picture:
                        continue  # a preview, or a picture that is still being made
                    info, note = entry.stat(), self.notes.setdefault(entry.name, {})
                    # only pictures this server stored itself count as pictures; anything else is just a file
                    image = source == "generated" or bool(re.fullmatch(r"[0-9a-f]{16}\.jpg", entry.name)) or ending in PICTURES
                    if image:
                        changed |= self.size(entry.path, note)
                        image = note["width"] > 0
                    if picture:
                        name = re.sub(r"[^\w ()-]", "", picture["prompt"] or "Changed picture").strip()[:60] or "Picture"
                        name += ".png"
                    else:
                        name = note.get("name") or ("Picture " + time.strftime("%Y-%m-%d %H.%M", time.localtime(info.st_mtime)) + ending
                                                    if image else re.sub(r"^[0-9a-f]{6}-", "", entry.name))
                    item = {"id": hashlib.sha256((source + "/" + entry.name).encode()).hexdigest()[:20],
                            "kind": "image" if image else "file", "source": source, "name": name, "size": info.st_size,
                            "at": int(picture["created"] if picture else info.st_mtime), "threadId": note.get("thread"),
                            "path": entry.path, "file": entry.name}
                    if image:
                        item.update(width=note["width"], height=note["height"])
                    found.append(item)
            if changed:
                self.save()
        found.sort(key=lambda i: i["at"], reverse=True)
        return {i["id"]: i for i in found[:MOST]}

    async def items(self):
        return await asyncio.to_thread(self.scan)

    async def message(self):
        items = (await self.items()).values()
        return {"type": "library", "items": [{k: v for k, v in i.items() if k not in ("path", "file")} for i in items]}

    async def changed(self):
        """Something was added, renamed or removed."""
        if self.finder:
            self.finder.poke()
        await self.tell(await self.message())

    async def search(self, query, seq):
        """By content when the finder is there, else by name."""
        query = str(query or "").strip()[:300]
        if self.finder and query:
            return await self.finder.search(query, seq)
        words = query.lower().split()
        hits = [i for i in (await self.items()).values() if words and all(w in i["name"].lower() for w in words)]
        return {"type": "libraryResults", "seq": seq, "query": query, "indexing": 0,
                "items": [{"id": i["id"], "why": "name", "snippet": ""} for i in hits]}

    async def chosen(self, ids):
        """The items behind the ids a device sent; unknown ones are an error, not silently dropped."""
        if not ids:
            return []
        items = await self.items()
        if not isinstance(ids, list) or len(ids) > 8 or any(not isinstance(i, str) or i not in items for i in ids):
            raise RuntimeError("That is no longer in the library.")
        return [items[i] for i in ids]

    async def remove(self, name):
        """Leaves the library; the file is kept in a 'removed' folder."""
        item = (await self.chosen([name]))[0]
        if item["file"] in {p["id"] + ".png" for p in self.studio.pictures}:
            await self.studio.remove(item["file"][:-4])
        else:
            folder = os.path.join(os.path.dirname(item["path"]), "removed")
            os.makedirs(folder, exist_ok=True)
            target = os.path.join(folder, item["file"])
            if os.path.exists(target):
                target = os.path.join(folder, str(int(time.time())) + "-" + item["file"])
            os.replace(item["path"], target)
        await self.changed()

    def thumb(self, item):
        folder = os.path.join(os.path.dirname(self.index), "thumbs")
        path = os.path.join(folder, item["id"] + ".jpg")
        if not os.path.exists(path):
            from PIL import Image, ImageOps
            os.makedirs(folder, exist_ok=True)
            with Image.open(item["path"]) as im:
                small = ImageOps.exif_transpose(im).convert("RGB")
                small.thumbnail((480, 480))
                small.save(path + ".new", "JPEG", quality=82)
            os.replace(path + ".new", path)
        return path

    async def serve(self, request):
        item = (await self.items()).get(request.match_info["id"])
        if not item:
            raise web.HTTPNotFound()
        if request.query.get("thumb"):
            if item["kind"] != "image":
                raise web.HTTPNotFound()
            return web.FileResponse(await asyncio.to_thread(self.thumb, item), headers={"Content-Type": "image/jpeg"})
        kind = mimetypes.guess_type(item["file"])[0] if item["kind"] == "image" else None
        # always a download, so that an uploaded web page cannot run as part of this app
        plain = re.sub(r"[^\w. ()-]", "_", item["name"], flags=re.ASCII)
        return web.FileResponse(item["path"], headers={
            "Content-Type": kind or "application/octet-stream",
            "Content-Disposition": f"attachment; filename=\"{plain}\"; filename*=UTF-8''{quote(item['name'], safe='')}"})
