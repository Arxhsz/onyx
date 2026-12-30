"""Deep research in two steps, as in ChatGPT: first a plan in a box, and the work begins when somebody presses Start.

The plan is written by the model in a turn of its own. Its text is shown in the box only, never as a message. While the box is open, a message
changes the plan. The box is the same on every device.
"""
import json, os, re, time

STEP = re.compile(r"^\s*(?:\d{1,2}[.)]|[-*\u2022])\s+(.+)")
KEPT = 400  # turns whose text belongs to a box

PLAN = """Only for the next message: it is for deep research, and the person has to agree to a plan first. Do not research yet, use no tools and do not answer the question.
Reply with the plan and nothing else, in the language of the message:
- the first line is a short title for the report, at most eight words, without any marks
- then three to six numbered steps ("1. ..."), one line each: what you will look into, concretely
If the message changes an earlier plan, write the whole new plan."""


# Codex leaves earlier instructions in the chat, so they are taken back in words
OVER = "The request to write only a research plan is over. Do what the latest message asks, with your tools."


def read(text):
    """The title and the steps of a plan. No steps: it is something else, such as a question."""
    title, steps = "", []
    for line in text.splitlines():
        line = line.replace("**", "").replace("__", "").strip()
        found = STEP.match(line)
        if found:
            steps.append(found[1].strip()[:300])
        elif line and not title and not steps:
            title = re.sub(r"^(?:#+\s*|(?:title|titel)\s*:\s*)", "", line, flags=re.I).strip()[:120]
    return title or "Research", steps[:8]


class Research:
    def __init__(self, app, path):
        self.app, self.path = app, path
        try:
            with open(path, encoding="utf-8") as f:
                kept = json.load(f)
        except (OSError, ValueError):
            kept = {}
        self.hidden = list(kept.get("hidden") or [])
        # what was running when the PC went off can be started again
        self.plans = {t: {**p, "state": "ready"} for t, p in (kept.get("plans") or {}).items() if p.get("steps")}
        self.planned = list(kept.get("planned") or [])  # chats that have had a plan
        self.pages = {}

    def save(self):
        self.hidden, self.planned = self.hidden[-KEPT:], self.planned[-KEPT:]
        new = self.path + ".new"
        with open(new, "w", encoding="utf-8") as f:
            json.dump({"plans": {t: p for t, p in self.plans.items() if p.get("steps") and t not in self.app.temp}, "hidden": self.hidden, "planned": self.planned}, f)
        os.replace(new, self.path)

    def message(self, thread):
        p = self.plans.get(thread)
        shown = p and {k: p.get(k) for k in ("state", "title", "steps", "searches", "pages", "now", "since")}
        return {"type": "research", "threadId": thread, "plan": shown}

    async def tell(self, thread):
        self.save()
        await self.app.codex.tell(self.message(thread), self.app.codex.watchers(thread))

    def planning(self, thread):
        return self.plans.get(thread, {}).get("state") == "planning"

    def words(self, thread):
        return PLAN if self.planning(thread) else OVER if thread in self.planned else ""

    async def sending(self, thread, msg):
        """A message is about to go to the model. Asks for a plan first when it is meant for deep research, or while the box is open."""
        picked = [s for s in msg.get("skills") or [] if s != "deep-research"] if isinstance(msg.get("skills"), list) else []
        open_now = self.plans.get(thread, {}).get("state") == "ready"
        wanted = "deep-research" in (msg.get("skills") or [])
        if thread in self.app.codex.turns or not (wanted or open_now):
            return
        msg["skills"] = picked
        # how deeply the chat thought before; it goes back to that when the box closes
        was = self.plans.get(thread, {}).get("was") or msg.get("think") or (self.app.brain.think(thread) if self.app.codex.now == "chat" else None)
        if msg.get("think") or open_now:
            msg["think"] = "instant"  # the plan should be there at once; the research itself thinks deeply
        self.plans[thread] = {**self.plans.get(thread, {}), "state": "planning", "mode": "full" if msg.get("mode") == "full" else "safe", "turn": None, "was": was}
        if thread not in self.planned:
            self.planned.append(thread)
        await self.tell(thread)

    async def failed(self, thread):
        """The message did not go out."""
        if self.planning(thread):
            await self.close(thread)

    async def close(self, thread):
        p = self.plans.pop(thread, None)
        self.pages.pop(thread, None)
        if p:
            await self.tell(thread)
            if p.get("was"):
                await self.app.brain.set_think(thread, p["was"])

    async def handle(self, phone, msg):
        op, thread = msg.get("op"), str(msg.get("threadId") or "")
        if op in ("delete", "archive"):
            self.plans.pop(thread, None)
            return False
        if op not in ("researchStart", "researchCancel"):
            return False
        p = self.plans.get(thread)
        if not p or p["state"] != "ready":  # another device was faster
            await phone.send_json(self.message(thread))
            return True
        if op == "researchCancel":
            await self.close(thread)
            return True
        if thread in self.app.codex.turns:
            raise RuntimeError("Wait for the reply to finish first.")
        content = [{"type": "text", "text": "I agree with the plan. Start the deep research now: " + p["title"] + "\n\n" + "\n".join(f"{n}. {s}" for n, s in enumerate(p["steps"], 1))}]
        content += await self.app.skilled.content(["deep-research"])
        p.update(state="running", searches=0, pages=0, now="", since=time.time(), turn=None)
        self.pages[thread] = set()
        await self.tell(thread)
        try:
            more = {"think": "deep"} if self.app.codex.now == "chat" else {}
            await self.app.send_content(phone, thread, content, {"op": "send", "threadId": thread, "mode": p.get("mode"), **more})
        except Exception:
            p["state"] = "ready"
            await self.tell(thread)
            raise
        return True

    def hides(self, method, params):
        """The words of a plan go into the box, not into the chat."""
        thread = params.get("threadId")
        if not self.planning(thread):
            return False
        return method == "item/agentMessage/delta" or method in ("item/started", "item/completed") and (params.get("item") or {}).get("type") == "agentMessage"

    def turns(self, turns):
        """The same for a chat that is opened later."""
        hidden = set(self.hidden)
        return [{**t, "items": [i for i in t.get("items", []) if i.get("type") != "agentMessage"]} if t.get("id") in hidden else t for t in turns]

    async def observe(self, method, params):
        thread = params.get("threadId")
        p = self.plans.get(thread)
        if not p or p["state"] == "ready":
            return
        turn = (params.get("turn") or {}).get("id") or params.get("turnId")
        if method == "turn/started":
            p["turn"] = turn
            if p["state"] == "planning":
                self.hidden.append(turn)
        elif method == "item/completed" and p["state"] == "planning" and (params.get("item") or {}).get("type") == "agentMessage":
            p["said"] = params["item"], turn
        elif method == "item/started" and p["state"] == "running":
            await self.step(thread, p, params.get("item") or {})
        elif method == "turn/completed" and turn == p.get("turn"):
            await self.ended(thread, p, turn, params["turn"].get("status"))

    async def step(self, thread, p, item):
        about = item.get("arguments") if isinstance(item.get("arguments"), dict) else {}
        tool = item.get("tool") if item.get("type") == "mcpToolCall" else item.get("type")
        if tool in ("web_search", "webSearch"):
            p["searches"] += 1
            p["now"] = str(about.get("query") or item.get("query") or "")[:200]
        elif tool == "web_fetch" and about.get("url"):
            self.pages.setdefault(thread, set()).add(str(about["url"]))
            p["pages"] = len(self.pages[thread])
            p["now"] = re.sub(r"^https?://(?:www\.)?", "", str(about["url"])).split("/")[0][:80]
        else:
            return
        await self.tell(thread)

    async def ended(self, thread, p, turn, status):
        if p["state"] == "running":
            if status == "completed":
                return await self.close(thread)
            p["state"] = "ready"  # stopped: it can be started again
            return await self.tell(thread)
        said, of = p.pop("said", (None, None))
        title, steps = read((said or {}).get("text", ""))
        if status == "completed" and steps:
            p.update(state="ready", title=title, steps=steps)
            return await self.tell(thread)
        # it asked something, or was stopped: what it said is an ordinary message then
        self.hidden = [t for t in self.hidden if t != turn]
        await self.close(thread)
        if said:
            await self.app.codex.tell({"type": "event", "method": "item/completed", "params": {"threadId": thread, "turnId": of, "item": said}}, self.app.codex.watchers(thread))
