"""Undo points for the coder: what the files of a chat's folder were before and after each message.

A git store of its own, outside the project, keeps them, so nothing is added to the project and its own git is not touched. Undoing puts back only the
files that changed during those messages, leaves alone what somebody changed afterwards, and can itself be undone.
"""
import asyncio, base64, hashlib, json, os, re, subprocess, time

import aiohttp

import codeview

IGNORED = ["node_modules/", ".venv/", "venv/", "__pycache__/", "target/", "build/", "dist/", ".gradle/", ".next/", ".cache/", "DerivedData/", "*.gguf", "*.safetensors",
           "*.iso", "*.mp4", "*.mov", "*.zip", "*.7z"]
MOST_FILES, MOST_SIZE = 20_000, 1_500_000_000
KEEP = 200  # messages for each chat
TREE = re.compile(r"[0-9a-f]{40}")


class Undo:
    def __init__(self, app, folder):
        self.app, self.folder, self.path = app, folder, os.path.join(folder, "points.json")
        try:
            with open(self.path, encoding="utf-8") as f:
                self.points = json.load(f)  # chat -> [{turn, cwd, before, after}]
        except (OSError, ValueError):
            self.points = {}
        self.waiting, self.locks, self.too_big, self.back = {}, {}, {}, {}
        self.single = {}  # chat -> path -> what was in it before this reply; for chats whose folder is too big to be kept as a whole

    def save(self):
        os.makedirs(self.folder, exist_ok=True)
        new = self.path + ".new"
        with open(new, "w", encoding="utf-8") as f:
            json.dump(self.points, f)
        os.replace(new, self.path)

    def git(self, cwd, *args, feed=None, limit=60):
        store = os.path.join(self.folder, hashlib.sha256(os.path.normcase(cwd).encode()).hexdigest()[:20])
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
        def run(*a):
            return subprocess.run(["git", "--git-dir=" + store, "--work-tree=" + cwd, "-c", "core.hooksPath=" + os.devnull, "-c", "core.autocrlf=false",
                                   "-c", "core.longpaths=true", "-c", "core.fsmonitor=false", "-c", "core.quotePath=false", "-c", "core.safecrlf=false", *a],
                                  input=feed, capture_output=True, cwd=cwd, env=env, timeout=limit, creationflags=subprocess.CREATE_NO_WINDOW)
        if not os.path.isdir(store):
            os.makedirs(self.folder, exist_ok=True)
            subprocess.run(["git", "init", "-q", "--bare", store], capture_output=True, env=env, timeout=30, creationflags=subprocess.CREATE_NO_WINDOW)
            os.makedirs(os.path.join(store, "info"), exist_ok=True)
            with open(os.path.join(store, "info", "exclude"), "w", encoding="utf-8") as f:
                f.write("\n".join(IGNORED) + "\n")
        done = run(*args)
        if done.returncode:
            raise RuntimeError(done.stderr.decode("utf-8", "replace").strip()[:300] or "git failed")
        return done.stdout

    def fits(self, cwd):
        """Folders that are too big are left alone, and so are ones like the whole user folder."""
        if not os.path.isdir(cwd) or self.app.broad(cwd):
            return False
        known = self.too_big.get(cwd)
        if known and time.time() - known[1] < 3600:
            return known[0]
        skip, files, size, ok = {n.rstrip("/") for n in IGNORED if n.endswith("/")} | {".git"}, 0, 0, True
        for place, folders, names in os.walk(cwd):
            folders[:] = [f for f in folders if f not in skip]
            files += len(names)
            for n in names:
                try:
                    size += os.stat(os.path.join(place, n)).st_size
                except OSError:
                    pass
            if files > MOST_FILES or size > MOST_SIZE:
                ok = False
                break
        self.too_big[cwd] = ok, time.time()
        return ok

    def picture(self, cwd):
        """The folder as it is now."""
        self.git(cwd, "add", "-A", "--ignore-errors", ".", limit=120)
        return self.git(cwd, "write-tree").decode().strip()

    def touched(self, thread, path, before):
        """A file that is being changed by the coder's own tool."""
        self.single.setdefault(self.app.work.root(thread), {}).setdefault(os.path.realpath(path), (time.time(), before))

    async def singles(self, thread):
        """The files that this reply has written, as they were before: what the tool noted, and what the relay kept before each command."""
        found = self.single.pop(thread, {})
        for one in [thread] + [t for t, h in self.app.work.helpers.items() if self.app.work.root(t) == thread]:
            try:
                async with self.app.codex.session.get(f"http://127.0.0.1:{self.app.RELAY}/before", params={"thread": one}, timeout=aiohttp.ClientTimeout(total=20)) as reply:
                    kept = await reply.json(content_type=None) if reply.status == 200 else {}
            except (aiohttp.ClientError, asyncio.TimeoutError, ValueError):
                kept = {}
            for path, (at, raw) in kept.items():
                path = os.path.realpath(path)
                if path not in found or at < found[path][0]:  # what was there first counts
                    found[path] = (at, None if raw is None else base64.b64decode(raw))
        return {path: raw for path, (_, raw) in found.items()}

    @staticmethod
    def home(cwd, paths):
        """The folder that these files are shown in: their project, which is the first folder below that of the chat."""
        parts = [os.path.relpath(p, cwd).split(os.sep) if os.path.splitdrive(p)[0].lower() == os.path.splitdrive(cwd)[0].lower() else [".."] for p in paths]
        if any(p[0] == ".." for p in parts):
            try:
                return os.path.commonpath([os.path.dirname(p) for p in paths])
            except ValueError:  # on different drives
                return None
        return os.path.join(cwd, parts[0][0]) if len({p[0].lower() for p in parts}) == 1 and len(parts[0]) > 1 else cwd

    def tree(self, cwd, files):
        """A picture of only these files. files: name -> what is in it, or None."""
        self.git(cwd, "read-tree", "--empty")
        rows = []
        for name, raw in files.items():
            if raw is not None:
                rows.append(f"100644 {self.git(cwd, 'hash-object', '-w', '--stdin', feed=raw).decode().strip()}\t{name}")
        if rows:
            self.git(cwd, "update-index", "--add", "-z", "--index-info", feed=("\0".join(rows) + "\0").encode())
        return self.git(cwd, "write-tree").decode().strip()

    @staticmethod
    def present(cwd, names):
        out = {}
        for n in names:
            path = os.path.join(cwd, *n.split("/"))
            out[n] = None
            if os.path.isfile(path) and os.path.getsize(path) < 20_000_000:
                with open(path, "rb") as f:
                    out[n] = f.read()
        return out

    def apart(self, cwd, turn, found):
        """An undo point made of single files."""
        cwd = self.home(os.path.realpath(cwd), list(found))
        if not cwd or not os.path.isdir(cwd):
            return None
        before = {os.path.relpath(p, cwd).replace(os.sep, "/"): raw for p, raw in found.items()}
        a, b = self.tree(cwd, before), self.tree(cwd, self.present(cwd, before))
        return None if a == b else {"turn": turn, "cwd": cwd, "before": a, "after": b, "only": sorted(before)}

    def lock(self, cwd):
        return self.locks.setdefault(os.path.normcase(cwd), asyncio.Lock())

    async def before(self, thread):
        """Called before a message goes to the coder. It never holds a chat up for long and never stops one."""
        cwd = self.app.codex.cwds.get(thread)
        self.waiting.pop(thread, None)
        if not cwd or os.path.normcase(cwd) == os.path.normcase(self.app.CHATS) or thread in self.app.codex.turns:
            return
        async def work():
            async with self.lock(cwd):
                if await asyncio.to_thread(self.fits, cwd):
                    return await asyncio.to_thread(self.picture, cwd)
        try:
            tree = await asyncio.wait_for(work(), 20)
            if tree:
                self.waiting[thread] = {"cwd": cwd, "before": tree}
        except (RuntimeError, OSError, subprocess.SubprocessError, asyncio.TimeoutError) as e:
            print("undo point:", type(e).__name__, str(e)[:200])

    def started(self, thread, turn):
        point = self.waiting.pop(thread, None)
        if point:
            self.points.setdefault(thread, []).append({"turn": turn, **point, "after": None})
            self.points[thread] = self.points[thread][-KEEP:]

    async def ended(self, thread, turn):
        point = next((p for p in self.points.get(thread, []) if p["turn"] == turn), None)
        found = await self.singles(thread)
        self.app.bench.touch(thread, found)
        if not point and not found:
            return
        try:
            if point:
                async with self.lock(point["cwd"]):
                    point["after"] = await asyncio.to_thread(self.picture, point["cwd"])
                if point["after"] == point["before"]:
                    self.points[thread].remove(point)
                    point = None
            if not point and found:
                cwd = self.app.codex.cwds.get(thread) or self.app.WORKSPACE
                async with self.lock(cwd):
                    point = await asyncio.to_thread(self.apart, cwd, turn, found)
                if point:
                    self.points[thread] = (self.points.get(thread, []) + [point])[-KEEP:]
            if not self.points.get(thread):
                self.points.pop(thread, None)
            if point:
                files = await asyncio.to_thread(self.changed, point["cwd"], point["before"], point["after"])
                point["files"], point["show"] = len(files), await asyncio.to_thread(self.showable, point["cwd"], files)
                point["list"] = await asyncio.to_thread(self.lines, point["cwd"], point["before"], point["after"], files)
                await self.app.codex.tell({"type": "changed", "threadId": thread, "turnId": turn, **self.told(point)}, self.app.codex.watchers(thread))
            await asyncio.to_thread(self.save)
        except (RuntimeError, OSError, subprocess.SubprocessError) as e:
            print("undo point:", type(e).__name__, str(e)[:200])

    def message(self, thread):
        return {"type": "undoPoints", "threadId": thread, "turns": {p["turn"]: self.told(p) for p in self.points.get(thread, []) if p["after"]}}

    @staticmethod
    def told(point):
        return {"files": point.get("files", 0), "show": point.get("show") or [], "list": point.get("list") or []}

    def lines(self, cwd, a, b, files):
        """For each file what happened to it and how many lines came and went; no numbers for pictures and the like."""
        counts = {}
        for row in self.git(cwd, "diff-tree", "-r", "-z", "--no-renames", "--numstat", a, b).decode("utf-8", "replace").split("\0"):
            if row.count("\t") >= 2:
                plus, minus, name = row.split("\t", 2)
                counts[name] = [int(n) if n.isdigit() else None for n in (plus, minus)]
        how = {"A": "new", "D": "deleted"}
        return [{"name": f, "how": how.get(h, "edited"), "plus": counts.get(f, [None])[0], "minus": counts.get(f, [None, None])[1]} for f, h in sorted(files.items())][:200]

    @staticmethod
    def showable(cwd, files):
        """The page or document worth a preview."""
        kinds = (".html", ".htm", ".svg", ".md", ".pdf")
        there = [f for f, how in files.items() if how != "D" and f.lower().endswith(kinds) and os.path.isfile(os.path.join(cwd, f))]
        return sorted(there, key=lambda f: (kinds.index(os.path.splitext(f)[1].lower()), os.path.basename(f).lower() != "index.html", f.count("/"), len(f)))[:5]

    def changed(self, cwd, a, b):
        out = self.git(cwd, "diff-tree", "-r", "-z", "--no-renames", "--name-status", a, b).decode("utf-8", "replace").split("\0")
        return dict(zip(out[1::2], out[::2]))

    def blobs(self, cwd, tree, names):
        found = {}
        for line in self.git(cwd, "ls-tree", "-r", "-z", tree).decode("utf-8", "replace").split("\0"):
            if line:
                about, name = line.split("\t", 1)
                if name in names:
                    found[name] = about.split()
        return found

    def plan(self, thread, turn):
        """What going back to before this message means: file -> what happens."""
        points = self.points.get(thread, [])
        at = next((k for k, p in enumerate(points) if p["turn"] == turn), None)
        if at is None:
            raise RuntimeError("Nothing was changed by this message or later, or its undo point is no longer there.")
        later, cwd = points[at:], points[at]["cwd"]
        later = [p for p in later if p["cwd"] == cwd]
        if any(not p["after"] for p in later):
            raise RuntimeError("Wait for the reply to finish first.")
        old, last = {}, {}
        for p in later:
            files = self.changed(cwd, p["before"], p["after"])
            first, end = self.blobs(cwd, p["before"], files), self.blobs(cwd, p["after"], files)
            for f in files:
                old.setdefault(f, first.get(f))
                last[f] = end.get(f)
        now = self.tree(cwd, self.present(cwd, old)) if all(p.get("only") for p in later) else self.picture(cwd)
        here = self.blobs(cwd, now, old)
        plan = {}
        for f in old:
            if here.get(f) == old[f]:
                continue
            plan[f] = "kept" if here.get(f) != last[f] else "deleted" if old[f] is None else "restored"
        return cwd, now, old, plan

    def put(self, cwd, f, about):
        path = os.path.normpath(os.path.join(cwd, f))
        real, root = os.path.normcase(os.path.realpath(os.path.dirname(path))), os.path.normcase(os.path.realpath(cwd))
        if real != root and not real.startswith(root.rstrip(os.sep) + os.sep) or os.path.islink(path):
            raise RuntimeError(f"{f} is outside the folder.")
        if about is None:
            os.remove(path)
        elif about[0] in ("100644", "100755"):
            raw = self.git(cwd, "cat-file", "blob", about[2])
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path + ".onyx-new", "wb") as out:
                out.write(raw)
            os.replace(path + ".onyx-new", path)

    def go_back(self, cwd, old, plan):
        done, failed = [], []
        for f, how in plan.items():
            if how == "kept":
                continue
            try:
                self.put(cwd, f, old[f])
                done.append(f)
            except (OSError, RuntimeError):
                failed.append(f)
        return done, failed

    async def handle(self, phone, msg):
        op, thread, turn = msg.get("op"), msg.get("threadId"), msg.get("turnId")
        if op not in ("undoLook", "undo", "undoBack", "changes", "undoPoints"):
            return False
        if op == "undoPoints":
            await phone.send_json(self.message(thread))
            return True
        if op == "changes":
            point = next((p for p in self.points.get(thread, []) if p["turn"] == turn and p["after"]), None)
            if not point:
                raise RuntimeError("This message changed no files.")
            text = (await asyncio.to_thread(self.git, point["cwd"], "diff", "--no-color", "--no-ext-diff", "--no-textconv", point["before"], point["after"])).decode("utf-8", "replace")
            await phone.send_json({"type": "changes", "threadId": thread, "turnId": turn, "diff": text[:400_000], "cut": len(text) > 400_000})
            return True
        if op == "undoBack":
            last = self.back.get(thread)
            if not last:
                raise RuntimeError("There is nothing to put back.")
            cwd = last["cwd"]
            only = last.get("only")
        else:
            cwd = next((p["cwd"] for p in self.points.get(thread, []) if p["turn"] == turn), None)
            if not cwd:
                raise RuntimeError("This message changed no files.")
        if op != "undoLook" and any(t == thread or os.path.normcase(self.app.codex.cwds.get(t) or "") == os.path.normcase(cwd) for t in self.app.codex.turns):
            raise RuntimeError("A chat is working in this folder. Stop it or wait, then try again.")
        async with self.lock(cwd):
            if op == "undoBack":
                now = await asyncio.to_thread(self.tree, cwd, self.present(cwd, last["files"])) if only else await asyncio.to_thread(self.picture, cwd)
                here = await asyncio.to_thread(self.blobs, cwd, now, last["files"])
                plan = {f: "kept" if here.get(f) != last["set"].get(f) else "restored" for f in last["files"]}
                done, failed = await asyncio.to_thread(self.go_back, cwd, last["files"], plan)
                del self.back[thread]
                await self.app.codex.tell({"type": "undone", "threadId": thread, "turnId": last["turn"], "files": done, "failed": failed, "back": True}, self.app.codex.watchers(thread))
                return True
            cwd, now, old, plan = await asyncio.to_thread(self.plan, thread, turn)
            if op == "undoLook":
                await phone.send_json({"type": "undoPlan", "threadId": thread, "turnId": turn, "files": [{"name": f, "how": h} for f, h in sorted(plan.items())]})
                return True
            here = await asyncio.to_thread(self.blobs, cwd, now, plan)
            done, failed = await asyncio.to_thread(self.go_back, cwd, old, plan)
            self.back[thread] = {"cwd": cwd, "only": any(p.get("only") for p in self.points.get(thread, []) if p["turn"] == turn), "turn": turn, "files": {f: here.get(f) for f in done}, "set": {f: old[f] for f in done}}
        await self.app.codex.tell({"type": "undone", "threadId": thread, "turnId": turn, "files": done, "failed": failed, "back": False}, self.app.codex.watchers(thread))
        return True

    def forget(self, threads):
        if any(self.points.pop(t, None) for t in threads):
            self.save()
