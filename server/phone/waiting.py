"""Messages written while a chat is at work: those the AI takes in at its next step, and those that wait for the end of its reply. They are kept here on the PC, so every device sees the same line and none has to stay on."""
import asyncio, secrets

JOINED = """[Joined] The user sent the message next to this note while you were still working on the message before it. Judge yourself how it belongs to that work:
- It adds to it, corrects it or answers something: take it into the work you are doing, change the checklist if the steps change, and go on. Where the two disagree, the newer message counts.
- It is a separate task: finish what you are doing first, then do this too, before you end your answer. Put it on the checklist as its own step.
- It is a question or a remark: answer it in one or two sentences, then go on with the work at once.
- It tells you to stop or to leave something out: do that.
Never drop the earlier work because of it, and begin with a few words on how you take it."""
MOST = 20         # messages in one line
SHOWN = 20000     # characters of a message that the devices get to see and change


class Nobody(dict):
    """Stands in for the device that wrote a message: it may be gone by the time the message is sent. A reason why it failed goes to everybody."""
    def __init__(self, app, thread, phone):
        super().__init__({k: phone[k] for k in phone})
        self.app, self.chat = app, thread

    async def send_json(self, data, *_, **__):
        await self.app.codex.tell(data, self.app.codex.watchers(self.chat))


class Line:
    def __init__(self, app):
        """app is the phone_app module."""
        self.app, self.chats, self.joining, self.held, self.tasks = app, {}, {}, set(), set()  # held: chats that were stopped, so nothing goes on by itself

    def busy(self, thread):
        return thread in self.app.codex.turns or thread in self.app.link.busy_chats

    def message(self, thread):
        items = [{"id": i["id"], "text": str(i["msg"].get("text") or "")[:SHOWN], "joins": joins,
                  "extra": sum(len(i["msg"].get(k) or []) for k in ("images", "files", "library", "media"))}
                 for joins, some in ((True, self.joining), (False, self.chats)) for i in some.get(thread, [])]
        return {"type": "queued", "threadId": thread, "held": thread in self.held, "items": items}

    def all(self, phone):
        return [{"type": "queued", "threadId": "", "items": []}] + [self.message(t) for t in {**self.joining, **self.chats} if t not in self.app.temp or phone.get("thread") == t]

    async def tell(self, thread):
        await self.app.codex.tell(self.message(thread), self.app.codex.watchers(thread))

    async def join(self, phone, thread, content, msg):
        """Hands a message to the reply that is being written. False when that takes nothing in, or ended in this moment."""
        item = {"id": secrets.token_hex(6), "msg": msg, "from": Nobody(self.app, thread, phone)}
        self.joining.setdefault(thread, []).append(item)
        await self.tell(thread)
        try:
            await self.app.codex.call("turn/steer", {"threadId": thread, "input": content, "expectedTurnId": self.app.codex.turns[thread], "clientUserMessageId": item["id"],
                                                           "additionalContext": {"onyx-" + item["id"]: {"kind": "application", "value": " ".join(filter(None, [JOINED, self.app.spoken(msg)]))}}})
            return True
        except (RuntimeError, KeyError):
            await self.joined(thread, item["id"])
            return False

    async def joined(self, thread, item):
        """The AI has read it, so it stands in the chat now."""
        left = [i for i in self.joining.get(thread, []) if i["id"] != item]
        if len(left) == len(self.joining.get(thread, [])):
            return
        self.joining[thread] = left
        if not left:
            del self.joining[thread]
        await self.tell(thread)

    def take(self, thread, item):
        items = self.chats.get(thread, [])
        found = next((i for i in items if i["id"] == item), None)
        if found:
            items.remove(found)
            if not items:
                self.forget(thread)
        return found

    def forget(self, thread):
        self.chats.pop(thread, None)
        self.held.discard(thread)

    async def handle(self, phone, msg):
        op, thread = msg.get("op"), str(msg.get("threadId") or "")
        if op == "send" and msg.pop("when", None) == "next" and (self.busy(thread) or self.chats.get(thread)):
            items = self.chats.setdefault(thread, [])
            if len(items) >= MOST:
                raise RuntimeError("Twenty messages are waiting already.")
            items.append({"id": secrets.token_hex(6), "msg": msg, "from": Nobody(self.app, thread, phone)})
            await self.tell(thread)
            if not self.busy(thread) and thread not in self.held:  # it finished in this moment
                self.done(thread, "completed")
            return True
        if op == "queue":
            found = self.take(thread, msg.get("id"))
            await self.tell(thread)
            if found and msg.get("do") == "now":
                await self.send(thread, found)
            return True
        if op in ("delete", "archive"):
            self.joining.pop(thread, None)
            self.forget(thread)
        return False

    async def send(self, thread, item):
        try:
            await self.app.handle(item["from"], dict(item["msg"]))
        except Exception as e:  # it keeps its place, and the person decides
            self.chats.setdefault(thread, []).insert(0, item)
            self.held.add(thread)
            await self.tell(thread)
            await item["from"].send_json({"type": "error", "message": "A waiting message could not be sent: " + (str(e) or type(e).__name__)})

    def done(self, thread, status):
        """A reply has ended. The next message goes out, unless the person stopped the chat or it failed."""
        if unread := self.joining.pop(thread, None):  # it ended before the AI came to read them
            self.chats[thread] = unread + self.chats.get(thread, [])
        if thread not in self.chats:
            return
        task = asyncio.create_task(self.next(thread, status == "completed"))
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def next(self, thread, go_on):
        if not go_on:
            self.held.add(thread)
            return await self.tell(thread)
        if self.busy(thread) or not self.chats.get(thread):
            return
        self.held.discard(thread)
        item = self.take(thread, self.chats[thread][0]["id"])
        await self.tell(thread)
        await self.send(thread, item)
