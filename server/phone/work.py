"""What a reply is made of while it runs: the plan of the AI, ticked off step by step, and its helpers.

Codex tells about both, but only once, to whoever listens at that moment. This keeps it for each turn, so every device shows the same card, also
when a chat is opened later. Helpers get limits here: there is one model on this PC, and one that goes round in circles would keep it from everybody.
"""
import asyncio, json, os, re, time

TURNS, CHATS = 40, 300  # what is kept
ROLES = {"reader": (14, 300), "coder": (70, 1500), None: (40, 900)}  # role -> (tool calls, seconds of work); after that it is told to finish
LOG, DETAILED = 60, 3  # steps that are kept of each helper, and the newest turns of a chat that keep them
MORE = 5  # tool calls it still gets after that
SAME = 3  # times the same call is made before it is stopped from going round
WORK = {"commandExecution", "fileChange", "mcpToolCall", "webSearch", "dynamicToolCall", "imageView"}
ENOUGH = "Stop working now. Write your report from what you have: what you found or did, and what is still open. No more tool calls."
FOLDER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "helpers")
ABOUT = {"reader": "Looks up one thing on the web or in files and reports it. Reads only, changes nothing. Quick.",
         "coder": "Writes and tests one separate piece of a program in the files you name. Slower."}


def codex_args(allowed=True):
    """The roles, for the command line of Codex."""
    if not allowed:
        return ["-c", "agents.max_depth=0"]
    args = ["-c", "agents.max_depth=1"]
    for role, about in ABOUT.items():
        args += ["-c", f"agents.{role}.description={json.dumps(about)}", "-c", f"agents.{role}.config_file={json.dumps(os.path.join(FOLDER, role + '.toml'))}"]
    return args


def one_line(text, most):
    text = " ".join(str(text or "").split())
    return text if len(text) <= most else text[:most - 1].rstrip() + "\u2026"


def call_of(item):
    """The same for two calls that do the same."""
    return json.dumps([item.get("type"), item.get("command"), item.get("tool"), item.get("arguments"), item.get("query"),
                       [c.get("path") for c in item.get("changes") or []], [c.get("diff") for c in item.get("changes") or []]], sort_keys=True, default=str)


class Work:
    def __init__(self, app, path):
        self.app, self.path = app, path
        try:
            with open(path, encoding="utf-8") as f:
                self.chats = json.load(f)  # chat -> turn -> {"plan": [...], "helpers": [...]}
        except (OSError, ValueError):
            self.chats = {}
        for turns in self.chats.values():
            for w in turns.values():
                for h in w.get("helpers", []):  # a restart ended them
                    if h["state"] in ("working", "waiting"):
                        h.update(state="stopped", doing="")
                        for row in h.get("log", []):
                            row["state"] = "stopped" if row["state"] == "now" else row["state"]
        self.helpers = {}  # chat of a helper -> {"parent", "turn", "shown", "calls", "own", "told", "after"}
        self.tasks, self.saving, self.told = set(), None, {}

    def soon(self, work):
        task = asyncio.create_task(work)
        self.tasks.add(task)
        task.add_done_callback(lambda t: (self.tasks.discard(t), t.cancelled() or t.exception() and print("helpers:", t.exception())))

    def save(self):
        kept = {t: self.light(turns) for t, turns in list(self.chats.items())[-CHATS:] if t not in self.app.temp}
        with open(self.path + ".new", "w", encoding="utf-8") as f:
            json.dump(kept, f)
        os.replace(self.path + ".new", self.path)

    # Who belongs to whom

    def root(self, thread):
        """The chat of a person that a helper works for; a chat itself otherwise."""
        for _ in range(8):
            if thread not in self.helpers:
                break
            thread = self.helpers[thread]["parent"]
        return thread

    def asked(self, request):
        """An approval of a helper is shown in the chat it works for, with its name in front."""
        helper = self.helpers.get(request["params"].get("threadId"))
        if not helper:
            return request
        params = {**request["params"], "threadId": self.root(request["params"]["threadId"]), "helper": helper["shown"]["name"]}
        helper["shown"]["state"] = "waiting"
        self.tell(helper["parent"], helper["turn"])
        return {**request, "params": params}

    # What the devices get

    def of(self, thread, turn):
        turns = self.chats.pop(thread, {})
        self.chats[thread] = turns  # the newest last
        return turns.setdefault(turn, {})

    @staticmethod
    def light(turns):
        """The last turns; only the newest of them with every step of their helpers."""
        rows = list(turns.items())[-TURNS:]
        return {t: w if n >= len(rows) - DETAILED or not w.get("helpers") else {**w, "helpers": [{k: v for k, v in h.items() if k != "log"} for h in w["helpers"]]}
                for n, (t, w) in enumerate(rows)}

    def message(self, thread, turn=None):
        turns = self.chats.get(thread, {})
        shown = {turn: turns.get(turn, {})} if turn else self.light(turns)
        return {"type": "work", "threadId": thread, "part": bool(turn), "turns": shown}

    def at_work(self):
        """How many helpers each chat has at work, for the card on the Lock Screen. It is also there when the chat is not open."""
        count = {}
        for one, h in self.helpers.items():
            if h["shown"]["state"] in ("working", "waiting") and self.root(one) not in self.app.temp:
                count[self.root(one)] = count.get(self.root(one), 0) + 1
        return {"type": "agents", "chats": count}

    def tell(self, thread, turn):
        now = self.at_work()
        if now["chats"] != self.told:
            self.told = now["chats"]
            self.soon(self.app.codex.tell(now, [p for p in self.app.codex.phones if p.get("native")]))
        self.soon(self.app.codex.tell(self.message(thread, turn), self.app.codex.watchers(thread)))

    # What Codex tells

    def observe(self, method, params):
        thread = params.get("threadId")
        if method == "turn/plan/updated" and thread not in self.helpers:
            steps = [{"text": one_line(s.get("step"), 200), "state": {"inProgress": "now", "completed": "done"}.get(s.get("status"), "open")} for s in params.get("plan") or []]
            self.of(thread, params["turnId"])["plan"] = steps[:20]
            self.tell(thread, params["turnId"])
        elif method == "item/completed" and (params.get("item") or {}).get("type") == "agentMessage" and thread not in self.helpers:
            self.written(thread, params.get("turnId"), params["item"].get("text") or "")
        elif method == "item/completed" and (params.get("item") or {}).get("type") == "collabAgentToolCall":
            self.spoken(thread, params["item"])
        elif thread in self.helpers:
            self.helper(thread, method, params)
        elif method == "turn/completed" and params["turn"]["id"] in self.chats.get(thread, {}):
            w = self.chats[thread][params["turn"]["id"]]
            # nobody ticks off the last step when the answer is written right after it
            if params["turn"].get("status") == "completed" and w.get("plan") and all(s["state"] != "open" for s in w["plan"]):
                for s in w["plan"]:
                    s["state"] = "done"
            self.tell(thread, params["turn"]["id"])
            self.save()

    def written(self, thread, turn, text):
        """Small models sometimes write their checklist instead of calling the tool. It counts just the same."""
        steps = [(m[1].lower() == "x", re.sub(r"^\d+[.)]\s*", "", m[2])) for m in re.finditer(r"^\s*(?:[-*]|\d+[.)])\s*\[([ xX])\]\s+(.+)$", text, re.M)]
        if not turn or len(steps) < 2:
            return
        out, now = [], False
        for done, words in steps[:20]:
            out.append({"text": one_line(words.replace("**", ""), 200), "state": "done" if done else "open" if now else "now"})
            now = now or not done
        self.of(thread, turn)["plan"] = out
        self.tell(thread, turn)

    def spoken(self, parent, item):
        """Codex does not announce a helper. The call that started it is the news, and its name is asked for right after."""
        if item.get("tool") != "spawnAgent" or parent in self.helpers:
            return
        turn = self.app.codex.turns.get(parent) or "?"
        for one in item.get("receiverThreadIds") or []:
            if one in self.helpers:
                continue
            shown = {"id": one, "name": "Helper", "role": "helper", "task": one_line(item.get("prompt"), 300), "state": "working", "doing": "Starting", "steps": 0, "since": time.time(),
                     "brief": str(item.get("prompt") or "").strip()[:4000], "report": "", "log": []}
            self.helpers[one] = {"parent": parent, "turn": turn, "shown": shown, "calls": {}, "own": self.app.codex.turns.get(one), "told": 0, "after": 0, "limit": ROLES[None], "rows": {}}
            self.of(parent, turn).setdefault("helpers", []).append(shown)
            self.tell(parent, turn)
            self.soon(self.name(one))

    async def name(self, thread):
        h, known = self.helpers[thread], (await self.app.codex.call("thread/read", {"threadId": thread}))["thread"]
        role = known.get("agentRole")
        h["shown"].update(name=known.get("agentNickname") or "Helper", role=role if role in ABOUT else "helper")
        h["limit"] = ROLES.get(role, ROLES[None])
        self.tell(h["parent"], h["turn"])

    def helper(self, thread, method, params):
        h = self.helpers[thread]
        shown = h["shown"]
        if method == "turn/started":
            h["own"] = params["turn"]["id"]
            shown.update(state="working", doing="Thinking")
            shown.pop("until", None)
        elif method == "item/started":
            item = params.get("item") or {}
            if item.get("type") not in WORK:
                return
            shown["steps"] += 1
            shown.update(state="working", doing=one_line(self.app.doing(item), 80))
            h["rows"][item.get("id")] = row = {"text": one_line(self.app.doing(item), 160), "state": "now", "at": time.time()}
            shown["log"] = [*shown.get("log", []), row][-LOG:]
            self.watch(thread, h, item)
        elif method == "item/completed" and (params.get("item") or {}).get("type") == "agentMessage":
            words = str(params["item"].get("text") or "").strip()
            shown.update(result=one_line(words.replace("**", ""), 400), report=words[:8000])
        elif method == "item/completed" and (params.get("item") or {}).get("id") in h["rows"]:
            item, row = params["item"], h["rows"].pop(params["item"]["id"])
            row["state"] = "bad" if item.get("status") in ("failed", "declined") or item.get("error") else "done"
            shown["doing"] = "Thinking"
        elif method == "serverRequest/resolved":
            shown["state"] = "working"
        elif method == "turn/completed":
            how = params["turn"].get("status")
            shown.update(state={"completed": "done", "interrupted": "stopped"}.get(how, "failed"), doing="", until=time.time())
            for row in h["rows"].values():
                row["state"] = "stopped"
            h["rows"].clear()
            if h["told"] and how == "interrupted":
                shown["result"] = shown.get("result") or "It took too long and was stopped."
        else:
            return
        self.tell(h["parent"], h["turn"])

    # Limits

    def watch(self, thread, h, item):
        call = call_of(item)
        h["calls"][call] = h["calls"].get(call, 0) + 1
        most, seconds = h["limit"]
        if h["told"]:
            h["after"] += 1
            if h["after"] > MORE:
                self.soon(self.stop(thread))
        elif h["calls"][call] >= SAME or h["shown"]["steps"] >= most or time.time() - h["shown"]["since"] > seconds:
            h["told"] = time.time()
            self.soon(self.enough(thread, h))

    async def enough(self, thread, h):
        if h["own"]:
            await self.app.codex.call("turn/steer", {"threadId": thread, "expectedTurnId": h["own"], "input": [{"type": "text", "text": ENOUGH}]})

    async def stop(self, thread):
        turn = self.app.codex.turns.get(thread) or (self.helpers.get(thread) or {}).get("own")
        if turn:
            try:
                await self.app.codex.call("turn/interrupt", {"threadId": thread, "turnId": turn})
            except RuntimeError:
                pass  # it finished in the same moment

    async def handle(self, phone, msg):
        if msg.get("op") != "helperStop":
            return False
        helper = str(msg.get("id"))
        if helper in self.helpers:
            await self.stop(helper)
        return True

    def forget(self, threads):
        if [self.chats.pop(t) for t in threads if t in self.chats]:
            self.save()
