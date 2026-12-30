"""Finds library items by what is in them: how pictures look, words that can be read in them, and the text of files.

Everything stays on this PC and runs on the processor, because the graphics card holds the chat model. The heavy part
runs in helper processes (this same file with --worker) that end when idle, so no memory is used between searches.
File contents are only ever read as data. Names and prompts are taken live from the library; the index holds the rest.
"""
import asyncio, base64, contextlib, json, os, re, sqlite3, subprocess, sys, threading, time, unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
MODEL = os.path.join(os.path.expanduser("~"), "models", "library-search")
VERSION = "siglip2-b16-224-q4f16/1"  # a new value makes everything be indexed again
MOST_TEXT, MOST_FILE = 300_000, 40 << 20
IDLE, ITEM_LIMIT = 150, 45  # seconds until a helper ends; seconds one item may take
# measured with 329 photos: below LEAST a picture is more likely wrong than right; NEAR is how far behind the best one it may be
LOOKS_LEAST, LOOKS_NEAR = 0.100, 0.03

STOP = set("a an the of in on at with and or for to from my me is are was that this which some any picture pictures "
           "photo photos image images pic pics file files showing show shows find".split())


# ---- words

def stem(w):
    if len(w) > 4 and w.endswith("ies"):
        return w[:-3] + "y"
    if len(w) > 4 and re.search(r"(ss|sh|ch|x|z)es$", w):
        return w[:-2]
    return w[:-1] if len(w) > 3 and w.endswith("s") and not w.endswith(("ss", "us", "is")) else w


def tokens(text):
    """Lower case, without accents, plurals cut, camelCase and snake_case also in parts."""
    text = "".join(c for c in unicodedata.normalize("NFKD", text) if not unicodedata.combining(c))
    out = []
    for whole in re.findall(r"[^\W_]+", text):
        parts = re.findall(r"[A-Z]+(?![a-z])|[A-Z]?[a-z]+|\d+", whole) if re.search(r"[a-z][A-Z]", whole) else []
        out += [stem(w.casefold()) for w in [whole, *parts]]
    return out


def close(a, b):
    """At most one typing mistake (two in long words), and the first letter must be right."""
    most = 0 if len(a) < 4 else 1 if len(a) < 8 else 2
    if a == b or not most:
        return a == b
    if a[:1] != b[:1] or abs(len(a) - len(b)) > most:
        return False
    before, row = None, list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        new = [i]
        for j, y in enumerate(b, 1):
            cost = min(row[j] + 1, new[-1] + 1, row[j - 1] + (x != y))
            if before and j > 1 and x == b[j - 2] and a[i - 2] == y:
                cost = min(cost, before[j - 2] + 1)
            new.append(cost)
        if min(new) > most:
            return False
        before, row = row, new
    return row[-1] <= most


def match(wanted, have, half_typed):
    """0 no, 1 with typing mistakes, 2 the last word is only begun, 3 exact."""
    level, have = 3, set(have)
    for n, w in enumerate(wanted):
        if w in have:
            continue
        if half_typed and n == len(wanted) - 1 and len(w) > 2 and any(h.startswith(w) for h in have):
            level = min(level, 2)
        elif any(close(w, h) for h in have):
            level = 1
        else:
            return 0
    return level


def snippet(text, wanted, around=60):
    for m in re.finditer(r"[^\W_]+(?:_[^\W_]+)*", text):
        if any(t in wanted or any(t.startswith(w) and len(w) > 2 or close(w, t) for w in wanted) for t in tokens(m[0])):
            a, b = max(0, m.start() - around), min(len(text), m.end() + around)
            return ("…" if a else "") + " ".join(text[a:b].split()) + ("…" if b < len(text) else "")
    return None


# ---- the index file

class Index:
    def __init__(self, path):
        self.path, self.lock = path, threading.Lock()
        os.makedirs(os.path.dirname(path), exist_ok=True)
        try:
            self.open()
            if self.db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                raise sqlite3.DatabaseError("damaged")
            self.load()
        except (sqlite3.DatabaseError, ValueError):  # only a copy of what the files say, so it is simply made again
            with contextlib.suppress(Exception):
                self.db.close()
            for ending in ("", "-wal", "-shm"):
                with contextlib.suppress(FileNotFoundError):
                    os.remove(path + ending)
            self.open()
            self.load()

    def open(self):
        self.db = sqlite3.connect(self.path, check_same_thread=False)
        self.db.executescript("""PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS about(version TEXT);
            CREATE TABLE IF NOT EXISTS item(id TEXT PRIMARY KEY, stamp TEXT, look BLOB, words TEXT, body TEXT);
            CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(id UNINDEXED, words, body, tokenize='unicode61');
            CREATE VIRTUAL TABLE IF NOT EXISTS vocabulary USING fts5vocab(terms, row);""")
        if self.db.execute("SELECT version FROM about").fetchone() != (VERSION,):
            self.db.executescript("DELETE FROM about; DELETE FROM item; DELETE FROM terms;")
            self.db.execute("INSERT INTO about VALUES(?)", (VERSION,))
        self.db.commit()

    def load(self):
        import numpy as np
        rows = self.db.execute("SELECT id, stamp, look FROM item").fetchall()
        self.stamps = {r[0]: r[1] for r in rows}
        self.looks = {r[0]: np.frombuffer(r[2], np.float32) for r in rows if r[2]}
        self.matrix = None

    def put(self, name, stamp, look, words, body):
        import numpy as np
        with self.lock, self.db:
            self.db.execute("INSERT OR REPLACE INTO item VALUES(?,?,?,?,?)", (name, stamp, look, words, body))
            self.db.execute("DELETE FROM terms WHERE id=?", (name,))
            if words or body:
                self.db.execute("INSERT INTO terms VALUES(?,?,?)", (name, " ".join(tokens(words)), " ".join(tokens(body))))
            self.stamps[name], self.matrix = stamp, None
            self.looks.pop(name, None)
            if look:
                self.looks[name] = np.frombuffer(look, np.float32)

    def drop(self, names):
        with self.lock, self.db:
            for name in names:
                self.db.execute("DELETE FROM item WHERE id=?", (name,))
                self.db.execute("DELETE FROM terms WHERE id=?", (name,))
                self.stamps.pop(name, None)
                self.looks.pop(name, None)
            self.matrix = None

    def similar(self, look):
        """(id, likeness) for every picture, best first."""
        import numpy as np
        with self.lock:
            if self.matrix is None:
                self.matrix = (list(self.looks), np.stack(list(self.looks.values())) if self.looks else None)
            names, matrix = self.matrix
        if matrix is None:
            return []
        scores = matrix @ look
        return [(names[i], float(scores[i])) for i in np.argsort(-scores)]

    def written(self, wanted, half_typed):
        """id -> (level, 'words' or 'body', snippet): items in which all the words can be read."""
        with self.lock:
            groups = []
            for n, w in enumerate(wanted):
                options = {w}
                if half_typed and n == len(wanted) - 1 and len(w) > 2:
                    options |= {t for t, in self.db.execute("SELECT term FROM vocabulary WHERE term >= ? AND term < ? LIMIT 40", (w, w + "\uffff"))}
                if options == {w} and len(w) > 3 and not self.db.execute("SELECT 1 FROM vocabulary WHERE term=?", (w,)).fetchone():
                    near = self.db.execute("SELECT term FROM vocabulary WHERE term >= ? AND term < ? AND length(term) BETWEEN ? AND ?",
                                           (w[0], w[0] + "\uffff", len(w) - 2, len(w) + 2))
                    options |= {t for t, in near if close(w, t)}
                groups.append("(" + " OR ".join('"%s"' % t for t in sorted(options)) + ")")
            found = {}
            for column in ("words", "body"):
                rows = self.db.execute(f"SELECT terms.id, item.{column} FROM terms JOIN item USING(id) WHERE terms MATCH ? ORDER BY bm25(terms) LIMIT 200",
                                       (f"{column} : (" + " AND ".join(groups) + ")",)).fetchall()
                for name, text in rows:
                    level = match(wanted, tokens(text), half_typed)
                    if level and name not in found:
                        found[name] = (level, column, snippet(text, wanted))
            return found


# ---- the part the server uses

class Helper:
    """One helper process; it is started when needed and ends when it has been idle."""

    def __init__(self, threads, low):
        self.threads, self.low = threads, low
        self.proc, self.used, self.turn = None, 0, asyncio.Lock()

    async def ask(self, message, limit):
        async with self.turn:
            self.used = time.monotonic()
            if not self.proc or self.proc.returncode is not None:
                flags = subprocess.CREATE_NO_WINDOW | (subprocess.IDLE_PRIORITY_CLASS if self.low else subprocess.BELOW_NORMAL_PRIORITY_CLASS)
                self.proc = await asyncio.create_subprocess_exec(
                    sys.executable, os.path.abspath(__file__), "--worker", str(self.threads), stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, creationflags=flags, limit=16 << 20,
                    env={**os.environ, "PYTHONIOENCODING": "utf-8", "OMP_NUM_THREADS": str(self.threads)})
            try:
                self.proc.stdin.write(json.dumps(message).encode() + b"\n")
                await self.proc.stdin.drain()
                line = await asyncio.wait_for(self.proc.stdout.readline(), limit)
                if not line:
                    raise RuntimeError("the search helper ended")
                return json.loads(line)
            except BaseException:  # a half-read answer must never be taken for the next one
                self.stop()
                raise
            finally:
                self.used = time.monotonic()

    def stop(self):
        if self.proc and self.proc.returncode is None:
            with contextlib.suppress(ProcessLookupError):
                self.proc.kill()
        self.proc = None

    def rest(self):
        if self.proc and not self.turn.locked() and time.monotonic() - self.used > IDLE:
            self.stop()


class Finder:
    def __init__(self, library, studio, folder, busy):
        """busy() says whether a chat or picture is running; indexing waits for it."""
        self.library, self.studio, self.busy = library, studio, busy
        self.index = Index(os.path.join(folder, "search.db"))
        self.reader, self.asker = Helper(2, True), Helper(4, False)
        self.news, self.left, self.tries, self.known = asyncio.Event(), 0, {}, {}

    def start(self):
        self.task = asyncio.create_task(self.run())
        return self.task

    def poke(self):
        """Something was added or removed."""
        self.news.set()

    def wake(self):
        """The library was opened: have the search model ready before the first letter."""
        if ready():
            self.waking = asyncio.create_task(self.warm())

    async def warm(self):
        with contextlib.suppress(Exception):  # a search tells soon enough
            await self.asker.ask({"do": "ask", "text": "warm up"}, 30)

    def close(self):
        self.reader.stop()
        self.asker.stop()

    async def run(self):
        while True:
            try:
                await self.catch_up()
            except asyncio.CancelledError:
                self.close()
                raise
            except Exception as e:
                print("library search:", repr(e), file=sys.stderr)
            self.reader.rest()
            self.asker.rest()
            with contextlib.suppress(asyncio.TimeoutError):
                await asyncio.wait_for(self.news.wait(), 30)
            self.news.clear()

    async def catch_up(self):
        items = await self.library.items()
        gone = [i for i in self.index.stamps if i not in items]
        if gone:
            await asyncio.to_thread(self.index.drop, gone)
        todo = []
        for name, item in items.items():
            stamp = f"{item['size']}-{item['at']}"
            if self.index.stamps.get(name) != stamp:
                todo.append((name, stamp, item))
        self.left = len(todo)
        for name, stamp, item in todo:
            if item["kind"] == "image" and not ready():
                continue
            while self.busy():
                await asyncio.sleep(2)
                self.asker.rest()
            try:
                got = await self.reader.ask({"do": item["kind"], "path": item["path"]}, ITEM_LIMIT)
            except (asyncio.TimeoutError, RuntimeError, ValueError, OSError):
                got = {"error": "stopped"}
            if got.get("error"):
                self.tries[name] = self.tries.get(name, 0) + 1
                if self.tries[name] < 2 and os.path.exists(item["path"]):
                    continue  # tried once more at the next round, then left alone
            look = base64.b64decode(got["look"]) if got.get("look") else None
            await asyncio.to_thread(self.index.put, name, stamp, look, got.get("words") or "", got.get("body") or "")
            self.left -= 1
        if not self.left:
            self.reader.stop()

    async def look(self, text):
        import numpy as np
        if text not in self.known:
            got = await self.asker.ask({"do": "ask", "text": text}, 30)
            if got.get("error"):
                raise RuntimeError(got["error"])
            if len(self.known) > 300:
                self.known.clear()
            self.known[text] = np.frombuffer(base64.b64decode(got["look"]), np.float32)
        return self.known[text]

    async def search(self, query, seq=None):
        query = " ".join(str(query).split())[:200]
        items = await self.library.items()
        found = await self.find(query, items) if query else []
        waiting = sum(self.index.stamps.get(n) != f"{i['size']}-{i['at']}" for n, i in items.items())
        return {"type": "libraryResults", "seq": seq, "query": query, "items": found, "indexing": waiting}

    async def find(self, query, items):
        half = not query.endswith((" ", "."))
        wanted = [t for w in re.findall(r"[^\W_]+", query) for t in tokens(w)[:1]]
        wanted = [w for w in wanted if w not in STOP] or wanted
        if not wanted:
            return []
        best = {}  # id -> (rank, fine order, why, snippet); a lower rank comes first

        def add(name, rank, order, why, words=None):
            if name in items and (name not in best or (rank, order) < best[name][:2]):
                best[name] = (rank, order, why, words)

        prompts = {p["id"] + ".png": " ".join(filter(None, [p.get("prompt"), *(m["text"] for m in p.get("marks") or [])]))
                   for p in self.studio.pictures}
        # exact, begun, with a typing mistake: in short words that is often a different word, so looks (3) go before it
        ranks = {3: 0, 2: 1, 1: 2 if max(map(len, wanted)) > 6 else 4}
        for name, item in items.items():
            level = match(wanted, tokens(item["name"]), half)
            if level:
                add(name, ranks[level], -item["at"], "name")
            prompt = prompts.get(item["file"])
            level = prompt and match(wanted, tokens(prompt), half)
            if level:
                add(name, ranks[level] + .2, -item["at"], "prompt", snippet(prompt, wanted))
        written = await asyncio.to_thread(self.index.written, wanted, half)
        for name, (level, column, words) in written.items():
            if name in items:
                add(name, ranks[level] + (.4 if column == "words" else .6), -items[name]["at"], "words" if column == "words" else "text", words)
        if self.index.looks and ready() and not (len(wanted) == 1 and (len(wanted[0]) < 3 or wanted[0].isdigit())):
            try:
                likes = await asyncio.to_thread(self.index.similar, await self.look(plain(query)))
            except (RuntimeError, OSError, asyncio.TimeoutError):
                likes = []  # names and words still work
            if likes:
                least = max(LOOKS_LEAST, likes[0][1] - LOOKS_NEAR)
                for name, score in likes[:60]:
                    if score >= least:
                        add(name, 3, -score, "looks")
        order = sorted(best.items(), key=lambda b: b[1][:2])[:100]
        return [{"id": name, "why": why, "snippet": words} for name, (_, _, why, words) in order]


def plain(query):
    return re.sub(r"^(?:(?:show|find)\s+(?:me\s+)?)?(?:an?\s+|the\s+|my\s+)?(?:pictures?|photos?|images?|pics?)\s+(?:of|with|showing)\s+", "",
                  query.casefold()).strip(" .") or query


def ready():
    """checked.txt is written once the downloads match their published hashes."""
    return os.path.exists(os.path.join(MODEL, "checked.txt"))


# ---- the helper process

class Worker:
    def __init__(self, threads):
        self.threads, self.sessions, self.reader = threads, {}, None

    def session(self, part):
        if part not in self.sessions:
            import onnxruntime as ort
            options = ort.SessionOptions()
            options.intra_op_num_threads, options.inter_op_num_threads = self.threads, 1
            options.enable_cpu_mem_arena = False
            options.add_session_config_entry("session.intra_op.allow_spinning", "0")
            self.sessions[part] = ort.InferenceSession(os.path.join(MODEL, "siglip2", part + ".onnx"), options, providers=["CPUExecutionProvider"])
        return self.sessions[part]

    def run(self, part, value):
        import numpy as np
        session = self.session(part)
        look = session.run(["pooler_output"], {session.get_inputs()[0].name: value})[0][0].astype(np.float32)
        return base64.b64encode((look / np.linalg.norm(look)).tobytes()).decode()

    def ask(self, message):
        import numpy as np
        if "tokenizer" not in self.sessions:
            from tokenizers import Tokenizer
            t = Tokenizer.from_file(os.path.join(MODEL, "siglip2", "tokenizer.json"))
            t.enable_truncation(64)
            t.enable_padding(length=64, pad_id=0, pad_token="<pad>")
            self.sessions["tokenizer"] = t
        ids = self.sessions["tokenizer"].encode(message["text"].casefold()).ids
        return {"look": self.run("text", np.array([ids], np.int64))}

    def image(self, message):
        import numpy as np
        from PIL import Image, ImageOps
        Image.MAX_IMAGE_PIXELS = 120_000_000
        with Image.open(message["path"]) as im:
            im = ImageOps.exif_transpose(im)
            im.thumbnail((2400, 2400))
            if im.mode in ("RGBA", "LA", "P"):
                im = im.convert("RGBA")
                im = Image.alpha_composite(Image.new("RGBA", im.size, "white"), im)
            im = im.convert("RGB")
        small = np.asarray(im.resize((224, 224), Image.BILINEAR), np.float32) / 127.5 - 1
        out = {"look": self.run("vision_q4f16", small.transpose(2, 0, 1)[None])}
        try:
            out["words"] = self.read(im)[:MOST_TEXT]
        except Exception:
            out["words"] = ""  # how it looks is still worth having
        return out

    def read(self, im):
        """Windows' own text recognition; it runs offline."""
        sys.path.append(os.path.join(MODEL, "packages"))
        from winrt.windows.graphics.imaging import BitmapPixelFormat, SoftwareBitmap
        from winrt.windows.media.ocr import OcrEngine
        from winrt.windows.storage.streams import DataWriter
        from PIL import Image
        if not self.reader:
            self.reader = OcrEngine.try_create_from_user_profile_languages()
        if not self.reader:
            return ""
        if max(im.size) < 1000:  # small letters are read much better enlarged
            im = im.resize((im.width * 2, im.height * 2), Image.LANCZOS)
        im.thumbnail((OcrEngine.max_image_dimension,) * 2)

        async def go():
            writer = DataWriter()
            writer.write_bytes(im.convert("RGBA").tobytes("raw", "BGRA"))
            bitmap = SoftwareBitmap.create_copy_from_buffer(writer.detach_buffer(), BitmapPixelFormat.BGRA8, im.width, im.height)
            return await self.reader.recognize_async(bitmap)
        return "\n".join(line.text for line in asyncio.run(go()).lines)

    def file(self, message):
        path = message["path"]
        if os.path.getsize(path) > MOST_FILE:
            return {"body": ""}
        ending = os.path.splitext(path)[1].lower()
        if ending in (".pdf", ".docx", ".xlsx", ".xlsm", ".pptx"):
            if ending != ".pdf":
                import zipfile
                with zipfile.ZipFile(path) as z:
                    if sum(i.file_size for i in z.infolist()) > 200 << 20:
                        return {"body": ""}  # tiny file, huge contents
            sys.path.append(os.path.dirname(HERE))
            from desk_mcp import extract
            return {"body": extract(path)[:MOST_TEXT]}
        with open(path, "rb") as f:
            data = f.read(MOST_TEXT * 2)
        if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
            return {"body": data.decode("utf-16", "replace")[:MOST_TEXT]}
        if b"\0" in data[:8000]:
            return {"body": ""}  # not text
        try:
            text = data.decode("utf-8-sig")
        except UnicodeDecodeError as e:
            text = data.decode("utf-8", "ignore") if e.start > len(data) - 4 else data.decode("cp1252", "replace")
        return {"body": text[:MOST_TEXT]}


def work(threads):
    worker, out = Worker(threads), sys.stdout.buffer
    sys.stdout = sys.stderr  # nothing a library prints may get between the answers
    for line in sys.stdin.buffer:
        message = json.loads(line)
        try:
            answer = getattr(worker, {"ask": "ask", "image": "image", "file": "file"}[message["do"]])(message)
        except Exception as e:
            answer = {"error": repr(e)[:300]}
        out.write(json.dumps(answer).encode() + b"\n")
        out.flush()


if __name__ == "__main__" and "--worker" in sys.argv:
    work(int(sys.argv[-1]))
