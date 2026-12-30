"""Pausing a chat by hand. The relay (gate.py) holds the chat's requests to the model back, so its place is free for others, and it goes on where it was.
A command that runs already comes to its end. Nothing is paused by itself."""
import asyncio, time
import aiohttp

SETTLED = 12  # seconds after which a paused chat is surely off the model


class Pauses:
    def __init__(self, app):
        """app is the phone_app module."""
        self.first, self.told = set(app.load_state().get("priority", [])), None  # chats that go before all others, and what the relay knows of it
        self.app, self.chats, self.families, self.lines, self.tidying = app, {}, None, {}, None  # chats: since when; lines: what each device was told that a chat does

    def runs(self, chat):
        return chat in self.app.codex.turns or chat in self.app.link.busy_chats

    def doing(self, chat):
        return "Paused" if chat in self.chats else self.app.codex.doing.get(chat, "Thinking")

    def at_work(self):
        """Something works that is not paused. A picture may be made while everything else is paused."""
        rest = {c for c, since in self.chats.items() if time.time() - since > SETTLED}
        return any(self.app.work.root(t) not in rest for t in self.app.codex.turns) or self.app.link.busy(rest)

    def message(self, phone=None):
        """All paused chats at once, so that a device that missed something is right again."""
        temp = self.app.temp
        return {"type": "paused", "chats": [c for c in self.chats if c not in temp or phone is not None and phone.get("thread") == c]}

    def first_message(self):
        return {"type": "priority", "chats": sorted(self.first)}

    async def put_first(self, chat, on):
        (self.first.add if on else self.first.discard)(chat)
        self.app.save_state({**self.app.load_state(), "priority": sorted(self.first)})
        await self.app.codex.tell(self.first_message())
        await self.tell_relay()

    async def tell_relay(self):
        now = sorted(self.first)
        if now != self.told:
            await self.relay("/priority", now)
            self.told = now

    async def tell(self):
        for phone in list(self.app.codex.phones):
            await self.app.codex.tell(self.message(phone), [phone])

    async def relay(self, path, body):
        async with self.app.codex.session.post(f"http://127.0.0.1:{self.app.RELAY}{path}", json=body, timeout=aiohttp.ClientTimeout(total=20)) as reply:
            if reply.status != 204:
                raise RuntimeError("The chat could not be paused or put first.")

    async def handle(self, phone, msg):
        op, chat = msg.get("op"), str(msg.get("threadId") or "")
        if op == "priority" and chat:
            await self.put_first(chat, msg.get("on") is True)
            return True
        if op == "pause" and msg.get("on") is True:
            await self.set(chat, True)
            return True
        if op == "pause":
            self.app.in_background(self.set(chat, False))  # it may have to wait for a picture
            return True
        if chat in self.chats and (op == "stop" or op == "send" and msg.get("when") != "next"):  # a stopped chat ends, and who writes to it wants an answer
            self.app.in_background(self.set(chat, False))
        return False

    async def set(self, chat, on):
        if on == (chat in self.chats) or on and not self.runs(chat):
            return await self.tell()
        if not on:
            await self.app.link.wait_for_model()  # a picture is being made
        await self.relay("/pause", {"thread": chat, "on": on})
        if on:
            self.chats[chat] = time.time()
        else:
            self.chats.pop(chat, None)
        await self.tell()

    def tidy_soon(self):
        if not self.tidying or self.tidying.done():
            self.tidying = asyncio.create_task(self.tidy())

    async def tidy(self):
        """A chat that has ended is not paused any more, and the relay learns which sub-agents belong to which chat."""
        try:
            for chat in [c for c in self.chats if not self.runs(c)]:
                await self.set(chat, False)
            await self.tell_relay()
            now = {one: self.app.work.root(one) for one in self.app.work.helpers}
            if now != self.families:
                await self.relay("/family", now)
                self.families = now
        except (aiohttp.ClientError, asyncio.TimeoutError, RuntimeError) as e:
            print("pausing:", type(e).__name__, e, flush=True)  # tried again in two seconds

    async def show(self, found):
        """What the chats do that want the model: reading, making room, or waiting for a place."""
        now = {}
        for one in found:
            chat = one["threadId"]
            if one.get("waits"):
                now[chat] = {"type": "modelWait", "threadId": chat, "why": "chat"}
            elif one.get("percent") is not None:
                now[chat] = {"type": "reading", "threadId": chat, "percent": one["percent"], "words": one.get("words") or "Reading the chat"}
        for chat, line in {**self.lines, **now}.items():
            before, new = self.lines.get(chat), now.get(chat)
            if before == new:
                continue
            if before and (not new or new["type"] != before["type"]):
                over = {"type": "modelWait", "threadId": chat, "why": None} if before["type"] == "modelWait" else {"type": "reading", "threadId": chat, "percent": None}
                await self.app.codex.tell(over, self.app.codex.watchers(chat))
            if new:
                await self.app.codex.tell(new, self.app.codex.watchers(chat))
        self.lines = now
