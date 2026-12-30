"""Skills: folders with a SKILL.md, the same kind Claude uses. Codex finds and loads them; this lists, adds, writes and switches them.

A skill is text the model follows and may bring scripts that run on this PC, so one from the internet arrives switched off and
the user sees what is in it before switching it on.
"""
import asyncio, io, json, os, re, shutil, zipfile
from urllib.parse import quote, urlsplit

import aiohttp

NAME = re.compile(r"[a-z0-9][a-z0-9-]{0,62}")
MOST_FILES, MOST_BYTES, MOST_ZIP = 400, 40_000_000, 60_000_000


def head(text):
    """name and description from the top of a SKILL.md."""
    import yaml
    m = re.match(r"\ufeff?---\s*\n(.*?)\n---\s*(?:\n|$)", text, re.S)
    try:
        found = yaml.safe_load(m[1]) if m else None
    except yaml.YAMLError:
        found = None
    if not isinstance(found, dict) or not found.get("name") or not found.get("description"):
        raise RuntimeError("This SKILL.md has no name and description at its top.")
    return str(found["name"]).strip(), " ".join(str(found["description"]).split())


class Skills:
    def __init__(self, app, folder, own):
        """folder: skills added in Onyx. own: the ones that come with Onyx."""
        self.app, self.folder, self.own = app, folder, own
        self.listed = []

    async def start(self):
        os.makedirs(self.folder, exist_ok=True)
        roots = [p for p in (self.folder, self.own) if os.path.isdir(p)]
        await self.app.codex.call("skills/extraRoots/set", {"extraRoots": roots})
        await self.look()

    def inside(self, path, root):
        path, root = (os.path.normcase(os.path.realpath(p)) for p in (path, root))
        return path.startswith(root + os.sep)

    async def look(self, again=False):
        got = await self.app.codex.call("skills/list", {"cwds": [self.app.WORKSPACE], "forceReload": again})
        seen, out = set(), []
        for s in (s for entry in got["data"] for s in entry.get("skills", [])):
            if s["name"] in seen:  # Claude's folder links to the same ones
                continue
            seen.add(s["name"])
            about = (s.get("interface") or {}).get("shortDescription") or s.get("shortDescription") or s["description"]
            out.append({"name": s["name"], "about": about[:300], "on": s["enabled"], "path": s["path"],
                        "from": "you" if self.inside(s["path"], self.folder) else "onyx" if self.inside(s["path"], self.own) else "codex" if s["scope"] in ("system", "admin") else "claude"})
        self.listed = sorted(out, key=lambda s: ({"you": 0, "onyx": 1, "claude": 2}.get(s["from"], 3), s["name"]))
        return self.listed

    def message(self):
        return {"type": "skills", "skills": [{k: v for k, v in s.items() if k != "path"} for s in self.listed]}

    async def tell(self):
        await self.look(True)
        await self.app.codex.tell(self.message())

    def one(self, name):
        found = next((s for s in self.listed if s["name"] == name), None)
        if not found:
            raise RuntimeError("There is no such skill.")
        return found

    async def content(self, names):
        """What a message brings along when the user picked skills for it."""
        out = []
        for name in names[:4]:
            s = self.one(str(name))
            if not s["on"]:
                raise RuntimeError(f"The skill {s['name']} is switched off.")
            out.append({"type": "skill", "name": s["name"], "path": s["path"]})
        return out

    async def handle(self, phone, msg):
        op = msg.get("op")
        if op == "skills":
            await self.look(msg.get("again") is True)
            await phone.send_json(self.message())
        elif op == "skillRead":
            s = self.one(msg.get("name"))
            def read():
                folder = os.path.dirname(s["path"])
                files = sorted(os.path.relpath(os.path.join(d, f), folder).replace("\\", "/") for d, _, fs in os.walk(folder) for f in fs)
                with open(s["path"], encoding="utf-8", errors="replace") as f:
                    return {"type": "skill", "name": s["name"], "from": s["from"], "on": s["on"], "text": f.read(100_000), "files": files[:200]}
            await phone.send_json(await asyncio.to_thread(read))
        elif op == "skillSet":
            s = self.one(msg.get("name"))
            await self.app.codex.call("skills/config/write", {"path": s["path"], "enabled": msg.get("on") is True})
            await self.tell()
        elif op == "skillWrite":
            await self.write(msg)
        elif op == "skillAdd":
            self.app.in_background(self.app.later(phone, self.add(phone, msg)))
        elif op == "skillRemove":
            s = self.one(msg.get("name"))
            if s["from"] != "you":
                raise RuntimeError("Only skills added in Onyx can be removed here. You can switch this one off.")
            await asyncio.to_thread(shutil.rmtree, os.path.dirname(s["path"]))
            await self.tell()
        else:
            return False
        return True

    async def write(self, msg):
        """A skill the user writes or changes in Onyx."""
        name = re.sub(r"[^a-z0-9]+", "-", str(msg.get("name") or "").lower()).strip("-")[:63]
        about, text = " ".join(str(msg.get("about") or "").split())[:1000], str(msg.get("text") or "").replace("\r\n", "\n").strip()[:100_000]
        if not NAME.fullmatch(name) or not about or not text:
            raise RuntimeError("A skill needs a name, when to use it, and what to do.")
        known = next((s for s in self.listed if s["name"] == name), None)
        if known and known["from"] != "you":
            raise RuntimeError("There is already a skill with this name.")
        def put():
            folder = os.path.join(self.folder, name)
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, "SKILL.md"), "w", encoding="utf-8", newline="\n") as f:
                f.write(f"---\nname: {name}\ndescription: {json.dumps(about, ensure_ascii=False)}\n---\n\n{text}\n")
        await asyncio.to_thread(put)
        await self.tell()

    async def add(self, phone, msg):
        """From a GitHub address, or a .zip or .skill file that was uploaded."""
        if msg.get("file"):
            path = os.path.join(self.app.UPLOADS, os.path.basename(str(msg["file"])))
            if not os.path.isfile(path) or os.path.getsize(path) > MOST_ZIP:
                raise RuntimeError("That file is not there, or it is too big.")
            with open(path, "rb") as f:
                raw, within = f.read(), ""
        else:
            raw, within = await self.github(str(msg.get("url") or "").strip())
        found = await asyncio.to_thread(self.unpack, raw, within)
        await self.look(True)
        for name in found:
            await self.app.codex.call("skills/config/write", {"path": next(s["path"] for s in self.listed if s["name"] == name), "enabled": False})
        await self.tell()
        await phone.send_json({"type": "skillAdded", "names": found})

    async def github(self, url):
        p = urlsplit(url if "://" in url else "https://" + url)
        parts = [x for x in p.path.split("/") if x]
        if p.hostname not in ("github.com", "www.github.com") or len(parts) < 2:
            raise RuntimeError("Paste the GitHub address of a skill, or upload it as a .zip file.")
        owner, repo, branch, within = parts[0], parts[1].removesuffix(".git"), "HEAD", ""
        if len(parts) > 3 and parts[2] in ("tree", "blob"):
            branch, within = parts[3], "/".join(parts[4:]).removesuffix("SKILL.md").strip("/")
        raw = b""
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=180)) as s:
            async with s.get(f"https://codeload.github.com/{quote(owner)}/{quote(repo)}/zip/{quote(branch)}") as r:
                if r.status != 200:
                    raise RuntimeError("GitHub does not have that address, or it is private.")
                async for part in r.content.iter_chunked(1 << 18):
                    raw += part
                    if len(raw) > MOST_ZIP:
                        raise RuntimeError("That project is too big. Upload just the skill's folder as a .zip file.")
        return raw, within

    def unpack(self, raw, within):
        """Copies the skills of an archive, each into a folder of its own. Nothing is run."""
        try:
            pack = zipfile.ZipFile(io.BytesIO(raw))
        except zipfile.BadZipFile:
            raise RuntimeError("That is not a .zip file.")
        names = [i for i in pack.infolist() if not i.is_dir() and i.external_attr >> 16 & 0o170000 != 0o120000]  # no links
        tops = [i.filename[:-len("SKILL.md")] for i in names if i.filename == "SKILL.md" or i.filename.endswith("/SKILL.md")]
        if within:
            tops = [t for t in tops if ("/" + t.split("/", 1)[-1]).startswith(f"/{within}/")]
        if not tops:
            raise RuntimeError("There is no SKILL.md in it.")
        if len(tops) > 1 and not within:
            raise RuntimeError(f"There are {len(tops)} skills in it. Open the folder of the one you want on GitHub and paste that address.")
        if len(tops) > 1:
            tops = [min(tops, key=len)]
        top = tops[0]
        files = [i for i in names if i.filename.startswith(top)]
        if len(files) > MOST_FILES or sum(i.file_size for i in files) > MOST_BYTES:
            raise RuntimeError("That skill is too big.")
        name, _ = head(pack.read(top + "SKILL.md").decode("utf-8", "replace"))
        if not NAME.fullmatch(name):
            raise RuntimeError("The skill has a name that is not allowed.")
        if any(s["name"] == name for s in self.listed):
            raise RuntimeError(f"You already have a skill called {name}.")
        target = os.path.join(self.folder, name)
        if os.path.exists(target):
            raise RuntimeError(f"There is already a folder for {name}.")
        try:
            for i in files:
                rest = i.filename[len(top):]
                path = os.path.normpath(os.path.join(target, rest))
                if not path.startswith(target + os.sep) or re.search(r'[:*?"<>|\\]', rest):
                    raise RuntimeError("The archive has a file name that is not allowed.")
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "wb") as f:
                    f.write(pack.read(i))
        except BaseException:
            shutil.rmtree(target, ignore_errors=True)
            raise
        return [name]
