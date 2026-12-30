"""Temporary chats: only with the chat model, never written to disk, and without the memory.

Codex keeps such a chat in its own memory ("ephemeral"). It cannot give the messages back, so they are kept here, in this program's memory,
for a device that comes back. The chat ends when it is deleted, half an hour after the last device left it, or when the server restarts."""
import asyncio, os, time

WAIT = 1800
NAME = "Temporary chat"
NO_MEMORY = "This is a temporary chat: nothing is read from or written to the memory here. Go on without it."
CLOSED = {"rename": "A temporary chat has no name.", "pin": "A temporary chat cannot be pinned.", "fork": "A temporary chat cannot be copied.",
          "transfer": "A temporary chat stays in chat mode.", "edit": "Messages of a temporary chat cannot be changed. Send a new one."}


class Temporary:
    def __init__(self, app):
        """app is the phone_app module."""
        self.app, self.chats = app, {}  # chat -> {"thread", "turns", "files", "left": when the last device went}

    def __contains__(self, thread):
        return thread in self.chats

    def add(self, thread):
        self.chats[thread["id"]] = {"thread": {**thread, "name": NAME, "turns": []}, "turns": [], "files": set(), "left": None}

    def observe(self, method, params):
        chat = self.chats.get(params.get("threadId"))
        if not chat:
            return
        if method == "turn/started":
            chat["turns"].append({**params["turn"], "items": []})
        elif not chat["turns"]:
            return
        elif method == "item/completed":
            items = chat["turns"][-1]["items"]
            items[:] = [i for i in items if i["id"] != params["item"]["id"]] + [params["item"]]
        elif method == "turn/completed":
            chat["turns"][-1] = {**chat["turns"][-1], **{k: v for k, v in params["turn"].items() if k != "items"}}

    def opened(self, thread):
        """The chat as thread/resume would give it."""
        chat = self.chats[thread]
        chat["left"] = None
        return {**chat["thread"], "turns": chat["turns"]}

    def uses(self, thread, msg):
        """Files that were added for this chat go when it goes."""
        self.chats[thread]["files"] |= {os.path.basename(str(n)) for n in (msg.get("images") or []) + (msg.get("files") or [])}

    def check(self, op, thread):
        if thread in self.chats and op in CLOSED:
            raise RuntimeError(CLOSED[op])

    async def end(self, thread):
        chat, codex = self.chats.pop(thread, None), self.app.codex
        if not chat:
            return
        try:
            if thread in codex.turns:
                await codex.call("turn/interrupt", {"threadId": thread, "turnId": codex.turns[thread]})
            await codex.call("thread/unsubscribe", {"threadId": thread})
        except (RuntimeError, asyncio.TimeoutError) as e:
            print("temporary chat:", e)
        for kept in (codex.turns, codex.started, codex.doing, codex.said, codex.usage, codex.cwds, codex.wanted):
            kept.pop(thread, None)
        for kept in (codex.unread, codex.loaded, codex.unasked):
            kept.discard(thread)
        codex.requests = {k: r for k, r in codex.requests.items() if r["params"].get("threadId") != thread}
        for name in chat["files"]:
            path = os.path.join(self.app.UPLOADS, name)
            if name and os.path.isfile(path) and not self.app.library.notes.get(name, {}).get("thread"):  # no other chat has used it
                os.remove(path)
                self.app.library.notes.pop(name, None)
                self.app.library.save()
                self.app.chats.forget(path)
        state = self.app.load_state()
        if any([state.get(part, {}).pop(thread, None) for part in ("thinks", "modes")]):
            self.app.save_state(state)
        if chat["files"]:
            await self.app.library.changed()
        await codex.tell({"type": "deleted", "threadId": thread, "threadIds": [thread]})

    def output(self, thread, item):
        """All of a shortened output."""
        found = next((i for t in self.chats[thread]["turns"] for i in t["items"] if i["id"] == item), {})
        return found.get("aggregatedOutput") or "\n".join(c.get("text") or "" for c in (found.get("result") or {}).get("content") or [] if isinstance(c, dict))

    async def watch(self):
        while True:
            await asyncio.sleep(20)
            here = {p.get("thread") for p in self.app.codex.phones}
            for thread, chat in list(self.chats.items()):
                if thread in here or thread in self.app.codex.turns:
                    chat["left"] = None
                elif not chat["left"]:
                    chat["left"] = time.monotonic()
                elif time.monotonic() - chat["left"] > WAIT:
                    await self.end(thread)
