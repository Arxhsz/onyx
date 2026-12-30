"""When the AI needs the user: cards with questions (Codex's request_user_input), and quick answers as buttons after a reply that asks for something.
Codex does not keep what was answered on a card, so it is kept here and shown in the chat as a message of the user."""
import asyncio, json, os, re
import aiohttp
import memory

SKIPPED = "(The user skipped this question. Decide yourself and go on.)"
MOST = 2000  # characters of one answer
# the end of a reply that may want something from the user; only then the model is asked for answers
WANTS = re.compile(r"\?|\b(let me know|tell me|once you|after you|when you|go ahead|please|you need to|you'll need|choose|pick|confirm|approve|click|sign in|log in)\b"
                   r"|[^\x00-\x7f]{12}", re.I)


class Asking:
    def __init__(self, app, path):
        """app is the phone_app module."""
        self.app, self.path, self.temporary, self.last, self.quick = app, path, {}, {}, {}
        try:
            with open(path, encoding="utf-8") as f:
                self.kept = json.load(f)
        except (OSError, ValueError):
            self.kept = {}  # chat -> [{"turn", "after", "item"}]

    # Cards

    @staticmethod
    def given(params, msg):
        """The answers of a device, as Codex wants them. Older apps send one text for everything."""
        answers, out = msg.get("answers") if isinstance(msg.get("answers"), dict) else {}, {}
        for q in params.get("questions") or []:
            said = answers.get(q["id"], [msg.get("text")])
            said = [str(a).strip()[:MOST] for a in (said if isinstance(said, list) else [said])[:8] if a and str(a).strip()]
            out[q["id"]] = {"answers": said if said and msg.get("ok") is True else [SKIPPED]}
        return {"answers": out}

    async def answered(self, params, result):
        """Puts question and answer into the chat, where the user said it. A secret answer is not shown."""
        thread, turn, lines = params.get("threadId"), params.get("turnId"), []
        for q in params.get("questions") or []:
            said = result["answers"][q["id"]]["answers"]
            lines.append(q["question"] + "\n" + ("Skipped" if said == [SKIPPED] else "Answered" if q.get("isSecret") else ", ".join(said)))
        item = {"type": "userMessage", "id": f"answer-{params.get('itemId')}", "content": [{"type": "text", "text": "\n\n".join(lines)}]}
        kept = self.temporary if thread in self.app.temp else self.kept
        kept.setdefault(thread, []).append({"turn": turn, "after": self.last.get(thread), "item": item})
        if kept is self.kept:
            while len(self.kept) > 400:
                self.kept.pop(next(iter(self.kept)))
            await asyncio.to_thread(self.save)
        await self.app.codex.tell({"type": "event", "method": "item/completed", "params": {"threadId": thread, "turnId": turn, "item": item}},
                                  self.app.codex.watchers(thread))

    def save(self):
        with open(self.path + ".new", "w", encoding="utf-8") as f:
            json.dump(self.kept, f)
        os.replace(self.path + ".new", self.path)

    def insert(self, turns, thread):
        """The answers at their places in turns that come from Codex."""
        lines = self.kept.get(thread) or self.temporary.get(thread)
        if not lines:
            return turns
        out = []
        for turn in turns:
            items = list(turn.get("items") or [])
            for line in (e for e in lines if e["turn"] == turn["id"]):
                at = next((n + 1 for n, i in enumerate(items) if i["id"] == line["after"].get("id")), None) if line["after"] else None
                if at is None:  # a stored chat may number its items anew
                    at = min(line["after"]["count"], len(items)) if line["after"] else min(1, len(items))
                items.insert(at, line["item"])
            out.append({**turn, "items": items})
        return out

    # Quick answers

    def message(self, thread):
        return {"type": "quick", "threadId": thread, "answers": self.quick.get(thread, [])}

    def observe(self, method, params):
        thread, item = params.get("threadId"), params.get("item") or {}
        if method == "turn/started":
            self.last[thread] = None
            if self.quick.pop(thread, None):
                self.app.in_background(self.tell(thread))
        elif method == "item/completed" and item.get("type") not in ("reasoning", None):
            self.last[thread] = {"id": item.get("id"), "count": ((self.last.get(thread) or {}).get("count") or 0) + 1}
        elif method == "turn/completed" and (params.get("turn") or {}).get("status") == "completed" and thread not in self.app.work.helpers:
            self.app.in_background(self.offer(thread, self.app.codex.said.get(thread) or ""))

    async def tell(self, thread):
        await self.app.codex.tell(self.message(thread), [p for p in self.app.codex.phones if p.get("thread") == thread])

    async def offer(self, thread, said):
        """Asks the model for two or three short answers, when the reply wants something. Chats that work go first."""
        # what stands in code or quotes is not said to the user
        if not WANTS.search(re.sub(r"```.*?(?:```|$)|`[^`\n]*`|\"[^\"\n]*\"|“[^”\n]*”", " ", said, flags=re.S)[-400:]):
            return
        for _ in range(40):
            await asyncio.sleep(1)
            if thread in self.app.codex.turns:
                return
            if self.app.nobody_needs_it() and await self.app.model_is_idle():
                break
        else:
            return
        try:
            async with self.app.codex.session.post(f"http://127.0.0.1:{self.app.RELAY}/choices", json={"thread": thread, "said": said[-1600:]},
                                                   timeout=aiohttp.ClientTimeout(total=60)) as reply:
                got = await reply.json(content_type=None)
        except (ValueError, aiohttp.ClientError, asyncio.TimeoutError):
            return
        answers = [a for a in got or [] if isinstance(a, str) and 0 < len(a) <= 60 and a.isprintable() and not memory.secret(a)][:3]
        if len(answers) > 1 and thread not in self.app.codex.turns:
            self.quick[thread] = answers
            self.quick = dict(list(self.quick.items())[-50:])
            await self.tell(thread)
