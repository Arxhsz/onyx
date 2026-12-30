"""Editing sent messages, pinning, deleting, and a clean list of chats.

Editing: the chat is copied first (that copy is the older version), then taken back to before the message, then the new
text is sent. Older versions are chats of their own that are left out of the list until somebody writes in them."""
import asyncio, contextlib, os
import private

PAGE = 60
SOURCES = ["cli", "vscode", "exec", "appServer", "subAgent", "subAgentReview", "subAgentCompact", "subAgentThreadSpawn", "subAgentOther", "unknown"]
KINDS = {"chat": "chats", "folder": "folders", "file": "files"}
RUNNING = "Stop the reply first, then try again."
HAS_FORK = "This chat has a fork. Delete the fork first, or archive this chat."


class Keeper:
    def __init__(self, app):
        self.app = app
        state = app.load_state()
        self.pins = {k: list(state.get("pins", {}).get(k, [])) for k in KINDS.values()}
        self.older = dict(state.get("older", {}))  # older version -> the chat it belongs to
        self.versions = [[list(e) for e in g] for g in state.get("versions", [])]  # for each edited message: [chat, turn], oldest first
        self.editing, self.pending = set(), {}
        self.going, self.parents = set(), {}  # chats being deleted; chat -> what it was copied from
        self.shown = {}  # where the next page of a list starts -> the chats its earlier pages had
        for group in self.versions:  # an edit that was cut off by a restart: its older version must not stay out of sight
            if len(group) == 1:
                self.older.pop(group[0][0], None)
        self.versions = [g for g in self.versions if len(g) > 1]

    def save(self):
        self.app.save_state({**self.app.load_state(), "pins": self.pins, "older": self.older, "versions": self.versions})

    # The list of chats

    async def listing(self, cursor, search):
        """One full page. Codex lists a chat once more for every time it was taken back, and older versions do not belong in it."""
        out, seen = [], set(self.shown.get(cursor, ()))
        for _ in range(60):
            got = await self.app.codex.call("thread/list", {
                "modelProviders": ["llamacpp-local"], "limit": PAGE - len(out), "cursor": cursor, "searchTerm": search or None,
                "sourceKinds": ["cli", "vscode", "appServer"], "sortKey": "updated_at"})
            for t in got["data"]:
                if t["id"] not in seen and t["id"] not in self.older:
                    seen.add(t["id"])
                    out.append(t)
            cursor = got.get("nextCursor")
            if not cursor or len(out) >= PAGE:
                break
        if cursor:
            self.shown.pop(cursor, None)
            self.shown[cursor] = seen
            while len(self.shown) > 100:
                self.shown.pop(next(iter(self.shown)))
        return out, cursor

    def pins_message(self):
        return {"type": "pins", **self.pins}

    async def with_pinned(self, message):
        """Pinned chats that are not on the first page come along, marked, so that apps can put them on top."""
        link, there = self.app.link, {t["id"] for t in message["threads"]}
        for thread in self.pins["chats"]:
            if thread in there:
                continue
            if thread in link.chats:
                found = link.chats[thread]["thread"]
            else:
                try:
                    found = (await self.app.codex.call("thread/read", {"threadId": thread}))["thread"]
                except RuntimeError:
                    continue
            message["threads"].append({**found, "home": link.home_of(thread), "pinnedOnly": True})
        return message

    async def pin(self, msg):
        kind, name, on = KINDS.get(msg.get("kind")), str(msg.get("id") or "")[:500], msg.get("on") is True
        if not kind or not name:
            raise RuntimeError("Nothing to pin.")
        if on and kind == "folders" and not (os.path.isabs(name) and os.path.isdir(name)):
            raise RuntimeError("That folder is not on the PC.")
        now = [p for p in self.pins[kind] if p != name]
        self.pins[kind] = (now + [name])[-200:] if on else now
        self.save()
        await self.app.codex.tell(self.pins_message())

    def forget(self, threads):
        """These chats are archived or deleted."""
        self.pins["chats"] = [p for p in self.pins["chats"] if p not in threads]
        self.app.points.forget(threads)
        self.app.work.forget(threads)
        self.app.projects.forget(threads)

    # Versions of a message

    def of(self, thread, turn):
        """What a device needs for '< 1/2 >' under a message, or None."""
        for group in self.versions:
            if len(group) > 1 and [thread, turn] in group:
                return {"at": group.index([thread, turn]) + 1, "threads": [t for t, _ in group]}

    def started(self, thread, turn):
        """The new text was sent: this is its turn."""
        group = self.pending.pop(thread, None)
        if group is not None:
            group.append([thread, turn])
            self.save()

    async def used(self, thread):
        """Somebody writes in an older version: from now on it is an ordinary chat."""
        if self.older.pop(thread, None):
            self.save()
            await self.app.codex.tell({"type": "relist"})

    async def back_to(self, thread, turn):
        """The ids of this turn and all after it. Refuses while a reply runs, which Codex itself does not."""
        gone, cursor = [], None
        while True:
            got = await self.app.codex.call("thread/turns/list", {"threadId": thread, "cursor": cursor, "limit": 100,
                                                                  "sortDirection": "desc", "itemsView": "notLoaded"})
            if any(t["status"] == "inProgress" for t in got["data"]):
                raise RuntimeError(RUNNING)
            for t in got["data"]:
                gone.append(t["id"])
                if t["id"] == turn:
                    return gone
            cursor = got.get("nextCursor")
            if not cursor:
                raise RuntimeError("That message is no longer in this chat.")

    def runs(self, thread):
        codex = self.app.codex
        return thread in codex.turns or thread in codex.wanted or thread in self.editing or thread in self.pending

    async def edit(self, phone, msg):
        app, codex = self.app, self.app.codex
        thread, turn = str(msg.get("threadId")), str(msg.get("turnId"))
        if thread in app.link.chats:
            raise RuntimeError("Messages of a chat on another computer cannot be edited yet.")
        if self.runs(thread):
            raise RuntimeError(RUNNING)
        self.editing.add(thread)
        copy = None
        try:
            content = await app.content_of(thread, msg)
            if not content:
                raise RuntimeError("Write something first.")
            await codex.ready(thread)
            gone = await self.back_to(thread, turn)
            old = (await codex.call("thread/read", {"threadId": thread}))["thread"]
            copy = (await codex.call("thread/fork", {"threadId": thread, "excludeTurns": True}))["thread"]
            codex.cwds[copy["id"]] = copy.get("cwd") or app.WORKSPACE
            codex.loaded.add(copy["id"])
            name = (old.get("name") or old.get("preview") or "Chat").translate(private.MARKS).split("\n")[0].strip()[:60]
            await codex.call("thread/name/set", {"threadId": copy["id"], "name": name + " (older version)"})
            if thread in codex.turns:  # a reply began on another way meanwhile
                raise RuntimeError(RUNNING)
            await codex.call("thread/revert", {"threadId": thread, "beforeTurnId": turn})
        except Exception:
            self.editing.discard(thread)
            if copy:  # nothing was taken back, so the copy is not needed
                await codex.call("thread/delete", {"threadId": copy["id"]})
            raise
        self.older[copy["id"]] = thread
        group = None
        for g in self.versions:  # what was taken back lives on in the copy
            for entry in g:
                if entry[0] == thread and entry[1] in gone:
                    entry[0] = copy["id"]
                    group = g if entry[1] == turn else group
        if group is None:
            group = [[copy["id"], turn]]
            self.versions.append(group)
        self.save()
        codex.usage.pop(thread, None)
        self.pending[thread] = group
        mode = app.load_state().get("modes", {}).get(thread)
        if mode:
            await app.remember_mode(copy["id"], mode)
        await codex.tell({"type": "reverted", "threadId": thread, "turnId": turn})
        try:
            await app.send_content(phone, thread, content, msg)
        except Exception:  # the old version must not get lost: it shows up in the list
            self.pending.pop(thread, None)
            await self.used(copy["id"])
            raise
        finally:
            self.editing.discard(thread)

    # Deleting

    async def has_fork(self, family):
        """Codex keeps a chat that another one was copied from. Only thread/read tells which that is, the list does not."""
        call, others = self.app.codex.call, set()
        for archived in (False, True):
            cursor = None
            while True:
                got = await call("thread/list", {"archived": archived, "limit": 100, "cursor": cursor, "modelProviders": [], "sourceKinds": SOURCES})
                others |= {t["id"] for t in got["data"]} - family
                cursor = got.get("nextCursor")
                if not cursor:
                    break

        async def parent(thread):
            if thread not in self.parents:  # what a chat was copied from never changes, so each one is read only once
                try:
                    self.parents[thread] = (await call("thread/read", {"threadId": thread}))["thread"].get("forkedFromId")
                except RuntimeError:
                    return None
            return self.parents[thread]
        others = list(others)
        for i in range(0, len(others), 20):
            if family & set(await asyncio.gather(*map(parent, others[i:i + 20]))):
                return True
        return False

    async def warm(self):
        """Learns after the start what every chat was copied from, so that the first delete is quick too."""
        await asyncio.sleep(20)
        with contextlib.suppress(RuntimeError, asyncio.TimeoutError, ConnectionError):
            await self.has_fork({""})

    async def delete(self, thread):
        """All devices show at once that the chat is going, and get it back when that was not possible."""
        if thread in self.going:
            return
        self.going.add(thread)
        await self.app.codex.tell({"type": "deleting", "threadId": thread, "on": True})
        try:
            await self.really_delete(thread)
        except BaseException:
            await self.app.codex.tell({"type": "deleting", "threadId": thread, "on": False})
            raise
        finally:
            self.going.discard(thread)

    async def really_delete(self, thread):
        app, codex = self.app, self.app.codex
        if thread in app.link.chats:
            raise RuntimeError("This chat lives on another computer. Delete it there.")
        if thread in self.older:
            raise RuntimeError("This is an older version of a message. Delete the chat it belongs to.")
        family = {thread}
        while more := {c for c, owner in self.older.items() if owner in family} - family:
            family |= more
        if any(self.runs(t) for t in family):
            raise RuntimeError(RUNNING)
        if await self.has_fork(family):  # look first: a refused delete must not have deleted anything
            raise RuntimeError(HAS_FORK)
        left = [*(family - {thread}), thread]  # copies before what they were copied from
        while left:
            again, why = [], None
            for t in left:
                if t == thread and again:
                    again.append(t)
                    continue
                try:
                    await codex.call("thread/delete", {"threadId": t})
                    codex.loaded.discard(t)
                    self.older.pop(t, None)
                except RuntimeError as e:
                    again.append(t)
                    why = e
            if len(again) == len(left):
                self.save()
                raise RuntimeError(HAS_FORK if "references" in str(why) else str(why))
            left = again
        self.forget(family)
        self.versions = [g for g in ([e for e in group if e[0] not in family] for group in self.versions) if len(g) > 1]
        self.save()
        state = app.load_state()
        if family & set(state.get("modes", {})):
            app.save_state({**state, "modes": {k: v for k, v in state["modes"].items() if k not in family}})
        codex.unread -= family
        await codex.tell({"type": "deleted", "threadId": thread})
