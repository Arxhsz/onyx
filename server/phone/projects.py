"""Projects: a name, a folder on this PC, and the chats that belong to it.

Everything a chat of a project makes goes into its folder, because the chat works there. What is attached to such a chat is copied there too, into
"Files". Removing a project only takes away the group: its folder, the files in it and the chats stay.
"""
import asyncio, json, os, re, secrets, shutil, time

MOST, SHOWN = 100, 300  # projects; files of one that are listed
BAD = re.compile(r'[<>:"/\\|?*\x00-\x1f]')
NAMES = re.compile(r"(?:con|prn|aux|nul|com\d|lpt\d)(?:\..*)?", re.I)
ABOUT = 4000  # characters of instructions
SKIP = {"node_modules", "__pycache__", "venv", "target", "dist", "build"}


def same(a, b):
    return os.path.normcase(os.path.abspath(a)) == os.path.normcase(os.path.abspath(b))


def folder_name(name):
    name = " ".join(BAD.sub(" ", name).split()).strip(" .")[:60].strip(" .") or "Project"
    return name + " project" if NAMES.fullmatch(name) else name


def free(path):
    """This path, or the next one with a number that nothing has yet."""
    stem, end = os.path.splitext(path)
    n = 2
    while os.path.lexists(path):
        path = f"{stem} ({n}){end}"
        n += 1
    return path


class Projects:
    def __init__(self, app, path):
        self.app, self.path = app, path
        self.usual = os.path.join(app.WORKSPACE, "projects")
        try:
            with open(path, encoding="utf-8") as f:
                self.all = json.load(f)
        except (OSError, ValueError):
            self.all = []

    def save(self):
        with open(self.path + ".new", "w", encoding="utf-8") as f:
            json.dump(self.all, f)
        os.replace(self.path + ".new", self.path)

    def get(self, project):
        found = next((p for p in self.all if p["id"] == project), None)
        if not found:
            raise RuntimeError("That project is not there any more.")
        return found

    def of(self, thread):
        return next((p for p in self.all if thread in p["chats"]), None)

    def message(self):
        return {"type": "projects", "usual": self.usual, "projects": [{"id": p["id"], "name": p["name"], "folder": p["folder"], "about": p["about"], "chats": p["chats"],
                                                                      "there": os.path.isdir(p["folder"])} for p in self.all]}

    async def changed(self):
        await asyncio.to_thread(self.save)
        await self.app.codex.tell(self.message())

    def words(self, thread):
        """What the AI has to know about the project of this chat."""
        p = self.of(thread)
        if not p:
            return ""
        return (f"This chat belongs to the user's project \u201c{p['name']}\u201d. Its folder is {p['folder']}: look there for its files, and put everything you make there."
                + (f"\nWhat the user says about the project:\n{p['about']}" if p["about"] else ""))

    def folder(self, thread):
        p = self.of(thread)
        return p["folder"] if p and os.path.isdir(p["folder"]) else None

    def join(self, thread, project):
        """Into this project, or into none."""
        target = self.get(project) if project else None
        for p in self.all:
            p["chats"] = [c for c in p["chats"] if c != thread]
        if target:
            target["chats"].append(thread)
            if os.path.isdir(target["folder"]):
                self.app.codex.cwds[thread] = target["folder"]

    def forget(self, threads):
        if any(t in p["chats"] for p in self.all for t in threads):
            for p in self.all:
                p["chats"] = [c for c in p["chats"] if c not in threads]
            self.save()

    # Files

    def take(self, folder, paths, names=None):
        """Copies files into the project. A file that is there already, just the same, is not copied again. Says where each one is now."""
        place, out = os.path.join(folder, "Files"), {}
        for path in paths:
            if not os.path.isfile(path):
                continue
            try:
                if os.path.commonpath([os.path.normcase(os.path.abspath(path)), os.path.normcase(os.path.abspath(folder))]) == os.path.normcase(os.path.abspath(folder)):
                    continue  # it lies in the project
            except ValueError:
                pass  # another drive
            os.makedirs(place, exist_ok=True)
            to = os.path.join(place, BAD.sub("_", (names or {}).get(path) or re.sub(r"^[0-9a-f]{6,16}-", "", os.path.basename(path))))
            if os.path.isfile(to) and os.path.getsize(to) == os.path.getsize(path):
                with open(to, "rb") as a, open(path, "rb") as b:
                    if all(x == y for x, y in zip(iter(lambda: a.read(1 << 20), b""), iter(lambda: b.read(1 << 20), b""))):
                        out[path] = to
                        continue
            to = free(to)
            shutil.copy2(path, to)
            out[path] = to
        return out

    async def keep(self, thread, paths):
        """What was attached to a chat, or made in it, also goes into its project."""
        folder = self.folder(thread)
        if not folder or not paths:
            return {}
        try:
            return await asyncio.to_thread(self.take, folder, paths, {i["path"]: i["name"] for i in (await self.app.library.items()).values() if i.get("name") and i.get("path") in paths})
        except OSError as e:
            print("project files:", type(e).__name__, e)
            return {}

    @staticmethod
    def files(folder):
        """The newest files of the project."""
        out, looked = [], 0
        for place, folders, names in os.walk(folder):
            folders[:] = [f for f in folders if f.lower() not in SKIP and not f.startswith(".")]
            for n in names:
                looked += 1
                try:
                    s = os.stat(os.path.join(place, n))
                except OSError:
                    continue
                out.append({"name": os.path.relpath(os.path.join(place, n), folder).replace("\\", "/"), "size": s.st_size, "at": int(s.st_mtime)})
            if looked > 20_000:
                break
        return sorted(out, key=lambda f: -f["at"])[:SHOWN]

    async def show(self, phone, p):
        chats = []
        for t in reversed(p["chats"]):
            if t in self.app.link.chats:
                chats.append({**self.app.link.chats[t]["thread"], "home": self.app.link.home_of(t)})
                continue
            try:
                chats.append({**(await self.app.codex.call("thread/read", {"threadId": t}))["thread"], "home": self.app.link.home_of(t)})
            except RuntimeError:
                pass
        files = await asyncio.to_thread(self.files, p["folder"]) if os.path.isdir(p["folder"]) else []
        chats.sort(key=lambda c: -(c.get("updatedAt") or c.get("createdAt") or 0))
        await phone.send_json({"type": "project", "id": p["id"], "files": files, "threads": [{**c, "turns": []} for c in chats]})

    # What the devices ask for

    async def new(self, msg):
        if len(self.all) >= MOST:
            raise RuntimeError("There are a hundred projects already.")
        given, inside = str(msg.get("folder") or "").strip(), str(msg.get("inside") or "").strip()
        name = " ".join(str(msg.get("name") or "").split())[:80] or (os.path.basename(given.rstrip("\\/")) if given else "")
        if not name:
            raise RuntimeError("Give the project a name.")
        name = self.app.many.project_name(name)
        if given:
            if not (os.path.isabs(given) and os.path.isdir(given)):
                raise RuntimeError("That folder is not on the PC.")
            folder = os.path.abspath(given)
            if any(same(p["folder"], folder) for p in self.all):
                raise RuntimeError("That folder is a project already.")
            if self.app.broad(folder):
                raise RuntimeError("That folder is too much for one project, such as a whole drive. Choose one inside it.")
        else:
            if inside and not (os.path.isabs(inside) and os.path.isdir(inside)):
                raise RuntimeError("That place is not on the PC.")
            folder = free(os.path.join(os.path.abspath(inside or self.usual), folder_name(name)))
            os.makedirs(folder)
        p = {"id": secrets.token_hex(6), "name": name, "folder": folder, "about": str(msg.get("about") or "").strip()[:ABOUT], "chats": [], "since": int(time.time())}
        self.all.append(p)
        if given:  # chats that worked in this folder all along
            got = await self.app.codex.call("thread/list", {"modelProviders": ["llamacpp-local"], "limit": 100, "sortKey": "updated_at", "sourceKinds": ["cli", "vscode", "appServer"]})
            for t in reversed(got["data"]):
                if t.get("cwd") and same(t["cwd"], folder) and not self.of(t["id"]) and t["id"] not in self.app.keeper.older:
                    p["chats"].append(t["id"])
        return p

    async def handle(self, phone, msg):
        op = msg.get("op")
        if op == "projects":
            await phone.send_json(self.message())
        elif op == "projectNew":
            p = await self.new(msg)
            thread = msg.get("threadId")
            if thread:
                await self.move(thread, p["id"])
            await self.changed()
            await phone.send_json({"type": "projectMade", "id": p["id"]})
        elif op == "projectEdit":
            p = self.get(msg.get("id"))
            if isinstance(msg.get("name"), str) and msg["name"].strip():
                p["name"] = self.app.many.project_name(msg["name"], p)
            if isinstance(msg.get("about"), str):
                p["about"] = msg["about"].strip()[:ABOUT]
            await self.changed()
        elif op == "projectRemove":
            self.all.remove(self.get(msg.get("id")))
            await self.changed()
        elif op == "projectChat":
            await self.move(str(msg.get("threadId") or ""), msg.get("id"))
            await self.changed()
        elif op == "projectOpen":
            await self.show(phone, self.get(msg.get("id")))
        elif op == "projectAdd":
            p = self.get(msg.get("id"))
            if not os.path.isdir(p["folder"]):
                raise RuntimeError("The folder of this project is not there any more.")
            await asyncio.to_thread(self.take, p["folder"], [os.path.join(self.app.UPLOADS, os.path.basename(str(n))) for n in (msg.get("files") or [])[:40]])
            await self.show(phone, p)
        else:
            return False
        return True

    async def move(self, thread, project):
        if not thread or thread in self.app.temp:
            raise RuntimeError("A temporary chat cannot be in a project.")
        if thread in self.app.link.chats:
            raise RuntimeError("This chat runs on another computer. Only chats of the PC can be in a project.")
        self.join(thread, project)
