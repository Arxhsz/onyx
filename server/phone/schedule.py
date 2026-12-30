"""Tasks the AI does by itself at a set time. Each run is a chat of its own, so it shows up on all devices with the usual alerts.

A task waits until the PC's model is free and never interrupts a chat. What needs an approval waits for the user like in any chat.
"""
import asyncio, json, os, re, secrets, time
from datetime import datetime, timedelta

LATE = 12 * 3600      # a run the PC slept through still happens within this time
LONGEST = 2 * 3600    # a run that takes longer is stopped
DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
S, N = {"type": "string"}, {"type": "integer"}
TOOLS = [{"name": "schedule_add", "description": "Plan a task that you do later or regularly in a new chat, or a reminder. The user confirms it.",
          "inputSchema": {"type": "object", "required": ["name", "prompt", "kind"], "properties": {
              "name": S, "prompt": {**S, "description": "Complete instructions; the later chat does not know this one."},
              "kind": {"type": "string", "enum": ["once", "daily", "hours"]}, "date": {**S, "description": "once: YYYY-MM-DD"},
              "time": {**S, "description": "once and daily: HH:MM, 24 hours, the user's local time"},
              "days": {"type": "array", "items": {"type": "string", "enum": DAYS}, "description": "daily: only on these days"},
              "every": {**N, "description": "hours: how many between two runs"}}}}]
NAMES = {t["name"] for t in TOOLS}


def following(when, now):
    """The next time after now, or None."""
    here = datetime.fromtimestamp(now)
    if when["kind"] == "once":
        return when["at"] if when["at"] > now else None
    if when["kind"] == "hours":
        steps = int(max(0, now - when["from"]) // (when["every"] * 3600)) + 1
        return when["from"] + steps * when["every"] * 3600
    hour, minute = map(int, when["time"].split(":"))
    for ahead in range(9):
        day = (here + timedelta(days=ahead)).replace(hour=hour, minute=minute, second=0, microsecond=0)
        if day.timestamp() > now and (not when["days"] or day.weekday() in when["days"]):
            return day.timestamp()


def parsed(w):
    """When, checked."""
    w = w if isinstance(w, dict) else {}
    kind = w.get("kind")
    if kind == "hours":
        every = w.get("every")
        if type(every) is not int or not 1 <= every <= 168:
            raise RuntimeError("Choose between 1 and 168 hours.")
        return {"kind": kind, "every": every, "from": time.time()}
    m = re.fullmatch(r"(\d{1,2}):(\d{2})", str(w.get("time") or ""))
    if not m or int(m[1]) > 23 or int(m[2]) > 59:
        raise RuntimeError("Choose a time, such as 08:00.")
    if kind == "daily":
        days = sorted({DAYS.index(d) if d in DAYS else d for d in w.get("days") or [] if d in DAYS or type(d) is int and 0 <= d < 7})
        return {"kind": kind, "time": f"{int(m[1]):02}:{m[2]}", "days": [] if len(days) == 7 else days}
    if kind == "once":
        try:
            at = datetime.strptime(f"{w.get('date')} {m[0]}", "%Y-%m-%d %H:%M").timestamp()
        except ValueError:
            raise RuntimeError("Choose a day.")
        if at <= time.time():
            raise RuntimeError("That time has already passed.")
        return {"kind": kind, "at": at, "date": w["date"], "time": f"{int(m[1]):02}:{m[2]}"}
    raise RuntimeError("Choose how often.")


def said(when):
    if when["kind"] == "once":
        return datetime.fromtimestamp(when["at"]).strftime("%a %d %b, %H:%M")
    if when["kind"] == "hours":
        return "Every hour" if when["every"] == 1 else f"Every {when['every']} hours"
    days = when["days"]
    return ("Every day" if not days else "Weekdays" if days == [0, 1, 2, 3, 4] else "Weekends" if days == [5, 6] else ", ".join(DAYS[d] for d in days)) + " at " + when["time"]


class Schedule:
    def __init__(self, app, path):
        self.app, self.path, self.running, self.awake = app, path, None, asyncio.Event()
        try:
            with open(path, encoding="utf-8") as f:
                self.tasks = json.load(f)
        except (OSError, ValueError):
            self.tasks = {}

    async def save(self):
        def put():
            with open(self.path + ".new", "w", encoding="utf-8") as f:
                json.dump(self.tasks, f)
            os.replace(self.path + ".new", self.path)
        await asyncio.to_thread(put)
        await self.app.codex.tell(self.message())
        self.awake.set()

    def message(self):
        return {"type": "schedule", "tasks": [{"id": i, **t, "words": said(t["when"]), "running": self.running == i, "waits": bool(t.get("now"))}
                                              for i, t in sorted(self.tasks.items(), key=lambda x: (x[1].get("next") or 9e12))]}

    def put(self, i, msg):
        name, prompt = " ".join(str(msg.get("name") or "").split())[:60], str(msg.get("prompt") or "").strip()[:20_000]
        if not prompt:
            raise RuntimeError("Write what should be done.")
        if len(self.tasks) >= 50 and i not in self.tasks:
            raise RuntimeError("There are already 50 tasks.")
        when, old = parsed(msg.get("when")), self.tasks.get(i, {})
        cwd = str(msg.get("cwd") or "")
        if cwd and not os.path.isdir(cwd):
            raise RuntimeError("That folder is not on the PC.")
        self.tasks[i] = {"name": name or prompt.split("\n")[0][:60], "prompt": prompt, "when": when, "model": msg.get("model") if msg.get("model") in ("chat", "coding") else "chat",
                         "mode": "full" if msg.get("mode") == "full" else "safe", "research": msg.get("research") is True, "cwd": cwd, "on": True,
                         "next": following(when, time.time()), "last": old.get("last"), "thread": old.get("thread"), "problem": ""}

    async def handle(self, phone, msg):
        op, i = msg.get("op"), str(msg.get("id") or "")
        if op == "schedule":
            await phone.send_json(self.message())
            return True
        if op not in ("scheduleSet", "scheduleOn", "scheduleRemove", "scheduleRun"):
            return False
        if op == "scheduleSet":
            self.put(i if i in self.tasks else secrets.token_hex(6), msg)
        elif i not in self.tasks:
            raise RuntimeError("That task is no longer there.")
        elif op == "scheduleOn":
            t = self.tasks[i]
            t["on"] = msg.get("on") is True
            t["next"] = following(t["when"], time.time()) if t["on"] else None
            if t["on"] and not t["next"]:
                t["on"] = False
                raise RuntimeError("That time has already passed. Choose a new one.")
        elif op == "scheduleRemove":
            del self.tasks[i]
        else:
            self.tasks[i]["now"] = True
        await self.save()
        return True

    async def use(self, args, thread, approve):
        when = parsed(args)
        if thread in self.app.temp:
            raise RuntimeError("Tasks cannot be planned from a temporary chat.")
        await approve("Schedule", {"name": args.get("name"), "when": said(when), "prompt": args.get("prompt")})
        self.put(secrets.token_hex(6), {"name": args.get("name"), "prompt": args.get("prompt"), "when": args, "model": self.app.codex.now or "chat"})
        await self.save()
        return f"Planned: {said(when)}. The user can change it in Onyx under Scheduled."

    async def watch(self):
        await asyncio.sleep(30)  # after a start everything else comes first
        while True:
            try:
                await self.look()
            except Exception as e:
                print("schedule:", type(e).__name__, str(e)[:200])
            self.awake.clear()
            try:
                await asyncio.wait_for(self.awake.wait(), 20)
            except asyncio.TimeoutError:
                pass

    async def look(self):
        now = time.time()
        for i, t in sorted(self.tasks.items(), key=lambda x: x[1].get("next") or 0):
            due = t["on"] and t.get("next") and t["next"] <= now
            if not due and not t.get("now"):
                continue
            missed = due and now - t["next"] > LATE and not t.get("now")
            if not missed and not (self.app.nobody_needs_it() and await self.app.model_is_idle()):
                return  # it stays due
            t.pop("now", None)
            if due:
                t["next"] = following(t["when"], now)
                t["on"] = t["next"] is not None
            if missed:
                t["problem"] = "The PC was off at that time."
                await self.save()
                continue
            t["last"], t["problem"], self.running = now, "", i
            await self.save()
            try:
                await self.run(t)
            except Exception as e:
                t["problem"] = str(e)[:300] or type(e).__name__
            self.running = None
            await self.save()
            return

    async def run(self, t):
        app, codex = self.app, self.app.codex
        want = t["model"] if t["model"] in app.models.available() else None
        cwd = t["cwd"] or (app.chat_folder() if t["model"] == "chat" else app.WORKSPACE)
        thread = (await codex.call("thread/start", {"cwd": cwd}))["thread"]["id"]
        t["thread"] = thread
        codex.cwds[thread] = cwd
        codex.loaded.add(thread)
        if want:
            codex.wanted[thread] = want
        try:
            await app.when_ready(want)
        finally:
            codex.wanted.pop(thread, None)
        await app.remember_mode(thread, t["mode"])
        (codex.unasked.add if t["mode"] == "full" else codex.unasked.discard)(thread)
        content = [{"type": "text", "text": t["prompt"]}]
        if t["research"]:
            content += await app.skilled.content(["deep-research"])
            await app.brain.set_think(thread, "deep")
        ending = codex.endings[thread] = asyncio.get_running_loop().create_future()
        if t["model"] == "coding":
            await app.points.before(thread)
        settings = dict(app.MODES[t["mode"]])
        if t["mode"] == "safe" and app.broad(cwd):
            settings["approvalPolicy"] = "untrusted"
        try:
            await codex.turn(thread, content, **settings)
            await app.many.rename([(thread, f"{t['name']} · {datetime.now():%d %b}")])
            await codex.tell({"type": "relist"})
            how = await asyncio.wait_for(ending, LONGEST)
            if how != "completed":
                t["problem"] = "It was stopped." if how == "interrupted" else "It ended with an error."
        except asyncio.TimeoutError:
            t["problem"] = "It took longer than two hours and was stopped."
            if thread in codex.turns:
                await codex.call("turn/interrupt", {"threadId": thread, "turnId": codex.turns[thread]})
        finally:
            codex.endings.pop(thread, None)
