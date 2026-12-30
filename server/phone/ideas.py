"""Greetings, suggestions and working words, written by the language model while nobody needs it.

Everything shown comes from the pool in ideas.json. The pool is filled in short requests that are dropped
the moment a chat starts. The user's chats and files are never part of a request.
"""
import asyncio, json, os, random, re, time

import aiohttp

MODES = {
    "chat": "a chat assistant that can search the web, open pages, read pictures and talk ideas through",
    "coding": "a coding agent on the user's own Windows PC that can write small programs, scripts, games and web pages, "
              "explain code, look at the PC's health and disk space, and search the web",
    "images": "a picture generator that draws anything described in words",
}
# only steers the model to varied subjects; none of this is ever shown
SUBJECTS = ("cooking, space, history, music, sport, language, money basics, travel, animals, film, science, health habits, "
            "puzzles, writing, art, games, nature, gadgets, philosophy, home, maps, weather, books, study, design, "
            "small tools, automation, charts, websites, tests, clean code, file overviews, PC speed").split(", ")
GIVE = {"greetings": 6, "ideas": 9, "words": 24}   # how many one answer holds
KEEP = {"greetings": 90, "ideas": 180, "words": 240}
# one tap must be harmless, so anything that could change, send or cost something is thrown away
RISKY = re.compile(r"\b(delet|remov|eras|wip|format|uninstall|install|buy|order|purchas|pay|send|email|e-mail|message|post|tweet|"
                   r"publish|upload|chang|disabl|enabl|turn o|shut|restart|reboot|kill|stop|clean|clear|move|renam|overwrit|updat|"
                   r"upgrad|registry|password|settings?|account|schedul|book|sell|trade|invest|encrypt|firewall|defender|hack)", re.I)


def fits(kind, text):
    words = text.split()
    if not text or len(text) > 80 or not text.isprintable() or re.search(r"[<>{}\[\]|*#\"]|https?:", text.replace("{name}", "") if kind == "greetings" else text):
        return False
    if kind == "words":
        return len(words) == 1 and re.fullmatch(r"[A-Z][a-z]{3,16}ing", text) is not None
    if kind == "greetings":
        return 1 < len(words) <= 7 and not RISKY.search(text) \
            and not re.search(r"morning|afternoon|evening|night|today is|monday|friday|weekend", text, re.I)
    return 2 < len(words) <= 9 and not RISKY.search(text)


class Pool:
    def __init__(self, path, server, free, mode, arrived):
        """free() tells whether nobody uses or waits for the model; arrived(mode) runs when an empty pool got its first texts."""
        self.path, self.server, self.free, self.mode, self.arrived = path, server, free, mode, arrived
        self.resume_at = time.monotonic() + 120
        self.asking, self.tries = False, {}  # tries: requests in a row that brought nothing new
        try:
            with open(path, encoding="utf-8") as f:
                self.pool = json.load(f)
        except (OSError, ValueError):
            self.pool = {}

    def part(self, mode, kind):
        """new: not shown yet. seen: shown before, oldest first."""
        return self.pool.setdefault("words" if kind == "words" else mode + "-" + kind, {"new": [], "seen": []})

    def save(self):
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        with open(self.path + ".new", "w", encoding="utf-8") as f:
            json.dump(self.pool, f, ensure_ascii=False)
        os.replace(self.path + ".new", self.path)

    def take(self, mode, counts=GIVE):
        out = {}
        for kind, count in counts.items():
            part = self.part(mode, kind)
            line = part["new"] + part["seen"]
            out[kind] = line[:count]
            part["seen"] = (part["seen"][max(0, count - len(part["new"])):] + out[kind])[-KEEP[kind]:]
            part["new"] = part["new"][count:]
        self.save()
        return out

    def peek(self, mode):
        """One idea for a widget, without using it up."""
        part = self.part(mode, "ideas")
        line = part["new"] or part["seen"]
        return random.choice(line) if line else ""

    def lack(self):
        """The most needed (mode, kind), or None: what is empty first, and the mode in use before the others."""
        now, found = self.mode(), []
        for mode in MODES:
            for kind, count in GIVE.items():
                fresh = len(self.part(mode, kind)["new"])
                if fresh < count * 2:
                    found.append((self.tries.get((mode, kind), 0), fresh > 0 or bool(self.part(mode, kind)["seen"]), fresh > 0, mode != now, fresh / count, mode, kind))
        return min(found)[-2:] if found else None

    def request(self, mode, kind):
        subjects = ", ".join(random.sample(SUBJECTS, 5))
        ask = {
            "greetings": "Write 14 different short lines that welcome someone to an empty chat, each at most 7 words. Mix warm, "
                         "playful, curious and calm. Some are questions. In about 4 of them write {name} exactly like that where the "
                         "person's name goes. Do not mention the time of day or a product.",
            "ideas": f"The app is {MODES[mode]}. Write 16 different things a person could ask it, each at most 9 words, written as "
                     f"the person would type it, specific and complete without extra details. Touch these subjects: {subjects}. "
                     "Only things that read, explain, create or look something up. Nothing that deletes, sends, buys, installs or "
                     "changes anything, and nothing that needs a file or picture from the person."
                     + (" Each is a picture to draw: subject, setting and style." if mode == "images" else ""),
            "words": f"Write 30 different single playful English verbs ending in -ing that say someone is busily working on "
                     f"something, such as from cooking, crafts, weather, {subjects}. Rare and funny ones are welcome. Capitalized.",
        }[kind]
        part = self.part(mode, kind)
        known = (part["new"] + part["seen"])[-25:]
        if known:
            ask += " Do not repeat these: " + "; ".join(known)
        return {"messages": [{"role": "user", "content": ask}], "stream": True, "temperature": 1.0, "top_p": 0.95,
                "seed": random.randrange(2**31), "max_tokens": 420, "chat_template_kwargs": {"enable_thinking": False, "reasoning_effort": "off"},
                "response_format": {"type": "json_schema", "json_schema": {"name": "texts", "schema": {
                    "type": "object", "properties": {"texts": {"type": "array", "items": {"type": "string"}}}, "required": ["texts"]}}}}

    async def ask(self, session, mode, kind):
        """The texts, or None when a chat started meanwhile. Closing the connection stops the model at once."""
        said = ""
        async with session.post(self.server + "/v1/chat/completions", json=self.request(mode, kind),
                                timeout=aiohttp.ClientTimeout(total=180)) as reply:
            reply.raise_for_status()
            lines = aiter(reply.content)
            pending = asyncio.ensure_future(anext(lines, None))
            try:
                while True:
                    if not self.free():
                        return None
                    if not (await asyncio.wait([pending], timeout=0.3))[0]:
                        continue
                    line = pending.result()
                    if line is None:
                        break
                    pending = asyncio.ensure_future(anext(lines, None))
                    if line.startswith(b"data: {"):
                        choice = json.loads(line[6:])["choices"]
                        said += (choice[0]["delta"].get("content") or "") if choice else ""
            finally:
                pending.cancel()
        # a list cut short by the length limit is still useful
        return [json.loads(t) for t in re.findall(r'"(?:[^"\\]|\\.)*"(?=\s*[,\]])', said)]

    async def fill(self, session):
        """One request. Returns False when nothing was needed or possible."""
        need = self.lack()
        if not need:
            return False
        self.asking = True
        try:
            texts = await self.ask(session, *need)
        finally:
            self.asking = False
        if texts is None:
            return False
        mode, kind = need
        part = self.part(mode, kind)
        first = not part["new"] and not part["seen"]
        known = {t.lower() for t in part["new"] + part["seen"]}
        good = []
        for text in texts:
            text = re.sub(r"\s+", " ", str(text)).strip().rstrip(".")
            if fits(kind, text) and text.lower() not in known:
                known.add(text.lower())
                good.append(text)
        part["new"] = (part["new"] + good)[:KEEP[kind]]
        self.tries[need] = 0 if good else self.tries.get(need, 0) + 1
        self.save()
        if first and good:
            await self.arrived(mode)
        return bool(good)

    async def let_go(self):
        """Before the model is unloaded. free() is already false then, so a running request ends by itself."""
        if self.asking:
            for _ in range(50):
                await asyncio.sleep(0.1)
                if not self.asking:
                    break
            await asyncio.sleep(0.5)  # until the model server noticed

    def chat_active(self):
        # A single model slot serves both replies and suggestions. Keep its prefix hot.
        self.resume_at = time.monotonic() + 600

    async def run(self, session, idle):
        """Forever: fills the pool when the PC has been quiet for a moment. idle() also asks the model server itself."""
        quiet = 0
        while True:
            await asyncio.sleep(3)
            try:
                if not self.free():
                    self.chat_active()
                    quiet = 0
                    continue
                if time.monotonic() < self.resume_at:
                    continue
                quiet = quiet + 1 if self.lack() and await idle() else 0
                if quiet >= 5 and not await self.fill(session):
                    quiet = -40  # two minutes until the next try
            except (aiohttp.ClientError, asyncio.TimeoutError, ValueError, KeyError, OSError) as e:
                print("ideas:", type(e).__name__, e)
                quiet = -40
