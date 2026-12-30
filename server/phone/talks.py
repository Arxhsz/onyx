"""Finds chats by what was said in them, and gives new chats a short title.

Search: the words of all chats lie in a small index (SQLite, on this PC only) that is brought up to date before each search; only what
was added to a chat since then is read. Titles: the relay asks the model as soon as it is free for a moment, so no reply waits long."""
import asyncio, contextlib, glob, json, os, re, sqlite3, threading, time
import aiohttp
import finder, memory, private

FOUND = 60          # chats that one search brings
LONG = 20_000       # letters of one message that count
SAID = re.compile(rb'"type":\s*"message"')
SKIP = finder.STOP | set("i we you he she it they about talk talked talking chat chats where what when who how was were did do had have im ive discussed asked said".split())


def words(query):
    """The words that matter. When there are only small ones, all count."""
    every = re.findall(r"[^\W_]+", query.casefold())[:12]
    return [w for w in every if w not in SKIP] or every


class Index:
    def __init__(self, path, sessions, copies):
        self.path, self.sessions, self.copies, self.lock, self.db = path, sessions, copies, threading.Lock(), None

    def open(self):
        if self.db is None:
            self.db = sqlite3.connect(self.path, check_same_thread=False)
            self.db.executescript("""pragma journal_mode=wal; pragma synchronous=normal;
                create table if not exists files(path text primary key, thread text, size integer, at real);
                create virtual table if not exists said using fts5(text, thread unindexed, tokenize='unicode61 remove_diacritics 2');
                create virtual table if not exists vocab using fts5vocab(said, row);""")
        return self.db

    @staticmethod
    def told(line, copy):
        """What people and the AI said in one line of a chat's file."""
        if not copy and not SAID.search(line[:400]):
            return []
        try:
            data = json.loads(line)
        except ValueError:
            return []
        if copy:  # one turn of a chat on another computer
            items = [i for i in data.get("items") or [] if isinstance(i, dict)]
            texts = [i.get("text") for i in items if i.get("type") == "agentMessage"]
            texts += [c.get("text") for i in items if i.get("type") == "userMessage" for c in i.get("content") or []]
        else:
            said = data.get("payload") or {}
            texts = [c.get("text") for c in said.get("content") or []] if said.get("type") == "message" and said.get("role") in ("user", "assistant") else []
        # what begins with < was added by Codex, not said by anybody
        return [t.translate(private.MARKS)[:LONG] for t in texts if isinstance(t, str) and t.strip() and not t.lstrip().startswith("<")]

    def read(self, path, thread, start, copy):
        """Reads from `start` on and returns how far; a last line that is not finished waits for the next time."""
        done = start
        with open(path, "rb") as f:
            if not copy and b'"subagent"' in f.readline()[:3000]:
                return os.path.getsize(path)  # what helpers say is not a chat of the user
            f.seek(start)
            for line in f:
                if not line.endswith(b"\n"):
                    break
                done += len(line)
                self.db.executemany("insert into said(text, thread) values(?,?)", [(t, thread) for t in self.told(line, copy)])
        return done

    def refresh(self):
        with self.lock:
            db = self.open()
            known = {p: (t, s, a) for p, t, s, a in db.execute("select path, thread, size, at from files")}
            here = [(p, os.path.basename(p)[-42:-6], False) for p in glob.glob(os.path.join(self.sessions, "**", "*.jsonl"), recursive=True)]
            here += [(p, os.path.basename(p)[:-6], True) for p in glob.glob(os.path.join(self.copies, "*.turns"))]
            for path in known.keys() - {p for p, _, _ in here}:
                self.drop(path, known[path][0])
            for path, thread, copy in here:
                try:
                    now = os.stat(path)
                    old = known.get(path)
                    if old and old[1] <= now.st_size and old[2] == now.st_mtime:
                        continue
                    again = old and (copy or now.st_size < old[1])  # it was written anew
                    if again:
                        self.drop(path, thread)
                    done = self.read(path, thread, old[1] if old and not again else 0, copy)
                    db.execute("replace into files values(?,?,?,?)", (path, thread, done, now.st_mtime))
                    db.commit()
                except OSError:
                    db.rollback()
            db.commit()

    def named(self, query):
        """Chats by their name. Codex tells large and small letters apart in it."""
        names, wanted = {}, words(query)
        with contextlib.suppress(OSError), open(os.path.join(os.path.dirname(self.sessions), "session_index.jsonl"), encoding="utf-8") as f:
            for line in f:
                with contextlib.suppress(ValueError, KeyError, AttributeError):
                    one = json.loads(line)
                    names[one["id"]] = one["thread_name"].casefold()  # the last one counts
        return [t for t, name in names.items() if wanted and all(w in name for w in wanted)][-FOUND:]

    def drop(self, path, thread):
        self.db.execute("delete from said where thread=?", (thread,))
        self.db.execute("delete from files where path=?", (path,))

    def find(self, query):
        """Chat -> the place where it was said, best first."""
        wanted = words(query)
        if not wanted:
            return {}
        with self.lock:
            db = self.open()
            each = [f'("{w}"* OR "{finder.stem(w)}"*)' if len(w) > 3 or n == len(wanted) - 1 else f'"{w}"' for n, w in enumerate(wanted)]
            found = self.ask(" AND ".join(each))
            if not found:  # perhaps mistyped
                have = [v for v, in db.execute("select term from vocab")]
                like = [[v for v in have if finder.close(w, v)][:20] for w in wanted]
                found = self.ask(" AND ".join("(" + " OR ".join(f'"{v}"' for v in l) + ")" for l in like)) if all(like) else {}
            if not found and len(wanted) > 1:  # not all in one message, but in one chat
                first, *others = map(self.ask, each)
                found = {t: s for t, s in first.items() if all(t in o for o in others)}
            return dict(list(found.items())[:FOUND])

    def ask(self, match):
        out = {}
        for thread, piece in self.db.execute("select thread, snippet(said, 0, '', '', '…', 12) from said where said match ? order by rank, rowid desc limit 4000", (match,)):
            out.setdefault(thread, " ".join(piece.split()))
        return out


class Talks:
    def __init__(self, app, index, sessions, copies):
        """app is the phone_app module."""
        self.app, self.index = app, Index(index, sessions, copies)
        self.first, self.tried, self.making = {}, {}, set()  # chat -> its newest message; how often a title was asked for; chats that wait for one

    async def warm(self):
        """Reads all chats soon after the start, so that the first search is quick too."""
        await asyncio.sleep(25)
        with contextlib.suppress(OSError, sqlite3.Error):
            await asyncio.to_thread(self.index.refresh)

    async def search(self, message, query):
        """Adds the chats in which it was said, and to each the place."""
        def look():
            self.index.refresh()
            return self.index.find(query), self.index.named(query)
        try:
            found, named = await asyncio.to_thread(look)
        except (OSError, sqlite3.Error) as e:
            print("chat search:", type(e).__name__, e, flush=True)
            return message
        link, there = self.app.link, {t["id"] for t in message["threads"]}

        async def about(thread):
            if thread in there or thread in self.app.keeper.older or thread in self.app.temp:
                return None
            if thread in link.chats:
                chat = link.chats[thread]["thread"]
                return None if chat.get("hidden") else {**chat, "home": link.home_of(thread)}
            try:
                chat = await self.about(thread)
                return {**chat, "home": link.home_of(thread)} if self.listed(chat) else None
            except RuntimeError:
                return None
        more = [t for t in await asyncio.gather(*map(about, dict.fromkeys([*named, *found]))) if t]
        wanted = words(query)
        in_name = lambda t: all(w in (t.get("name") or t.get("preview") or "").split("\n")[0][:80].casefold() for w in wanted)  # the row shows it anyway
        rows = [{**t, "found": found[t["id"]]} if t["id"] in found and not in_name(t) else t for t in message["threads"] + more]
        return {**message, "threads": sorted(rows, key=lambda t: t.get("updatedAt") or 0, reverse=True)}

    # Titles

    def sending(self, thread, content):
        said = "\n".join(c.get("text") or "" for c in content if c.get("type") == "text").translate(private.MARKS).strip()
        if said:
            self.first[thread] = said[:3000]
            self.first = dict(list(self.first.items())[-100:])

    def observe(self, method, params):
        if method == "turn/started" and params.get("threadId"):
            self.begin(params["threadId"])

    def begin(self, thread):
        app = self.app
        if thread in self.making or self.tried.get(thread, 0) >= 3 or thread in app.temp or thread in app.work.helpers or thread in app.keeper.older:
            return
        self.making.add(thread)
        app.in_background(self.make(thread))

    async def about(self, thread):
        link = self.app.link
        return link.chats[thread]["thread"] if thread in link.chats else (await self.app.codex.call("thread/read", {"threadId": thread}))["thread"]

    @staticmethod
    def listed(chat):
        """Whether it is one of the user's chats here, and not one of a helper or of another Codex program."""
        return chat.get("modelProvider") == "llamacpp-local" and chat.get("source") in ("cli", "vscode", "appServer") and not chat.get("ephemeral")

    async def make(self, thread):
        """Only for a chat without a name. One that says too little yet, such as 'hi', gets its title with a later message."""
        try:
            await asyncio.sleep(1)  # the request for the reply itself goes first
            chat = await self.about(thread)
            if (chat.get("name") or "").strip() or thread not in self.app.link.chats and not self.listed(chat):
                self.tried[thread] = 9
                return
            said = self.first.get(thread) or (chat.get("preview") or "").translate(private.MARKS).strip()
            if not said:
                return
            self.tried[thread] = self.tried.get(thread, 0) + 1
            async with self.app.codex.session.post(f"http://127.0.0.1:{self.app.RELAY}/title", json={"said": said},
                                                   timeout=aiohttp.ClientTimeout(total=1800)) as reply:
                title = tidy(await reply.json(content_type=None))
            if title and not ((await self.about(thread)).get("name") or "").strip():  # nobody has named it meanwhile
                self.tried[thread] = 9
                await self.name(thread, title)
        except (RuntimeError, KeyError, ValueError, aiohttp.ClientError, asyncio.TimeoutError) as e:
            print("title:", type(e).__name__, e, flush=True)
        finally:
            self.making.discard(thread)

    async def name(self, thread, title):
        await self.app.many.rename([(thread, title)], made=True)


def tidy(said):
    """One short line, or nothing."""
    lines = str(said or "").strip().splitlines()
    title = re.sub(r"^\s*(?:title|titel)\s*:\s*", "", lines[0], flags=re.I).strip(" \t\"'“”„‘’*#.`") if lines else ""
    return title if 1 < len(title) <= 70 and title.isprintable() and not memory.secret(title) else ""
