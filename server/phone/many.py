"""Many chats and projects at once: rename, delete, archive, move. And names: two chats never have the same one, nor do two projects.

A device sends {op: "many", do, chats, projects, ...} and gets {type: "many", ...} back when all is done. What could not be done is told
with its reason and does not hold up the rest."""
import asyncio, re, time
import keeper as keeping

MOST = 500    # chats and projects in one go
LONG = 80     # letters of a name
NUMBER = re.compile(r"\s*\((\d{1,4})\)$")
WHAT = ("rename", "delete", "archive", "move", "pin", "unpin")


def unique(name, taken):
    """This name, or with (1), (2) … the first one that is free. `taken` holds names in small letters."""
    name = " ".join(name.split())[:LONG].strip()
    if name.casefold() not in taken:
        return name
    stem, n = NUMBER.sub("", name) or name, 1
    while True:
        end = f" ({n})"
        new = stem[:LONG - len(end)].rstrip() + end
        if new.casefold() not in taken:
            return new
        n += 1


class Many:
    def __init__(self, app):
        """app is the phone_app module."""
        self.app = app
        self.naming = asyncio.Lock()  # two chats that get their name at the same moment must not get the same one

    # Names

    async def names(self):
        """Every chat that has a name -> that name. Older versions of messages are no chats of their own."""
        app, out, cursor = self.app, {}, None
        while True:
            got = await app.codex.call("thread/list", {"modelProviders": ["llamacpp-local"], "limit": 100, "cursor": cursor,
                                                       "sourceKinds": ["cli", "vscode", "appServer"], "sortKey": "updated_at"})
            out.update((t["id"], t["name"]) for t in got["data"] if t.get("name") and t["id"] not in app.keeper.older)
            cursor = got.get("nextCursor")
            if not cursor:
                break
        out.update((i, c["thread"]["name"]) for i, c in app.link.chats.items() if c["thread"].get("name") and not c["thread"].get("hidden"))
        return out

    async def rename(self, wanted, made=False):
        """Gives chats their names: [(chat, name)]. Returns those that did not work, with the reason."""
        app, failed = self.app, []
        async with self.naming:
            now = await self.names()
            for thread, _ in wanted:  # they give their old names back first, so "Trip" stays "Trip" when it is one of them
                now.pop(thread, None)
            taken = {n.casefold() for n in now.values()}
            for thread, name in wanted:
                try:
                    if thread in app.temp:
                        raise RuntimeError("A temporary chat has no name.")
                    name = unique(name, taken)
                    if made:  # first, so that devices write it letter by letter and do not find it in the list before
                        await app.codex.tell({"type": "renamed", "threadId": thread, "name": name, "made": True})
                    if thread in app.link.chats:
                        await app.link.rename(thread, name)
                    else:
                        await app.codex.call("thread/name/set", {"threadId": thread, "name": name})
                    taken.add(name.casefold())
                    if not made:
                        await app.codex.tell({"type": "renamed", "threadId": thread, "name": name})
                except RuntimeError as e:
                    failed.append((thread, str(e)))
        return failed

    def project_name(self, name, but=None):
        return unique(name, {p["name"].casefold() for p in self.app.projects.all if p is not but})

    # Many at once

    async def handle(self, phone, msg):
        op, thread = msg.get("op"), str(msg.get("threadId") or "")
        if op == "rename" and thread not in self.app.temp and str(msg.get("name") or "").strip():
            for _, why in await self.rename([(thread, str(msg["name"]))]):
                raise RuntimeError(why)
        elif op == "many":
            if msg.get("do") not in WHAT:
                raise RuntimeError("Onyx on the PC does not know that yet.")
            self.app.in_background(self.app.later(phone, self.run(phone, msg)))
        else:
            return False
        return True

    async def run(self, phone, msg):
        app, do = self.app, msg["do"]
        ids = lambda key: list(dict.fromkeys(str(i) for i in msg.get(key) or [] if i))
        chats, groups = ids("chats"), [p for p in app.projects.all if p["id"] in ids("projects")]
        groups.sort(key=lambda p: ids("projects").index(p["id"]))
        inside = [t for p in groups for t in p["chats"]] if do in ("delete", "archive") and msg.get("inside") is True else []
        chats = list(dict.fromkeys([*chats, *inside]))
        if not chats and not groups:
            raise RuntimeError("Nothing is selected.")
        if len(chats) + len(groups) > MOST:
            raise RuntimeError(f"Select at most {MOST} at once.")
        name, failed = " ".join(str(msg.get("name") or "").split()), []
        if do == "rename":
            if not name:
                raise RuntimeError("Give them a name.")
            failed = await self.rename([(t, name) for t in chats]) if chats else []
            for p in groups:
                p["name"] = ""
            for p in groups:
                p["name"] = self.project_name(name, p)
        elif do == "delete":
            failed = await self.delete(chats)
        elif do == "archive":
            failed = await self.each(chats, self.archive)
        elif do == "move":
            target = msg.get("id") and app.projects.get(msg["id"])["id"]
            failed = await self.each(chats, lambda t: app.projects.move(t, target))
        else:
            for t in chats:
                await app.keeper.pin({"kind": "chat", "id": t, "on": do == "pin"})
        if do in ("delete", "archive"):  # a project goes when nothing in it had to stay
            left = {t for t, _ in failed}
            for p in groups:
                if not (inside and left & set(p["chats"])):
                    app.projects.all.remove(p)
        if groups or do in ("move", "delete", "archive"):
            await app.projects.changed()
        await phone.send_json({"type": "many", "do": do, "chats": len(chats) - len(failed), "projects": len([p for p in groups if do == "rename" or p not in app.projects.all]),
                               "failed": [{"id": t, "why": why} for t, why in failed]})
        await app.codex.tell({"type": "relist"})

    @staticmethod
    async def each(chats, work):
        failed = []
        for t in chats:
            try:
                await work(t)
            except RuntimeError as e:
                failed.append((t, str(e)))
        return failed

    async def away(self, thread, op):
        """A chat on another computer is archived or deleted there."""
        link = self.app.link
        home = link.chats[thread]["home"]
        if home not in link.phones:
            raise RuntimeError(f"{link.devices[home]['name']} is offline.")
        if not link.devices[home]["steer"]:
            raise RuntimeError(f"Control from other devices is off on {link.devices[home]['name']}.")
        await link.answer(await link.request(home, {"op": op, "threadId": thread}))  # tells why when it is refused

    async def archive(self, thread):
        app = self.app
        if thread in app.temp:
            return await app.temp.end(thread)
        if thread in app.link.chats:
            return await self.away(thread, "archive")
        if thread in app.codex.turns:
            raise RuntimeError("Stop the reply first, then try again.")
        app.lineup.joining.pop(thread, None)
        app.lineup.forget(thread)
        await app.codex.call("thread/archive", {"threadId": thread})
        app.keeper.forget({thread})
        app.keeper.save()
        await app.codex.tell({"type": "archived", "threadId": thread})

    async def delete(self, chats):
        """A chat that another one was copied from can only go after that copy, so what is refused is tried again while others go."""
        told = 0

        async def one(thread):
            nonlocal told
            if time.monotonic() - told > 15:  # devices give a row back when they hear nothing for 45 seconds
                told = time.monotonic()
                for t in left[left.index(thread):]:
                    await self.app.codex.tell({"type": "deleting", "threadId": t, "on": True})
            self.app.lineup.joining.pop(thread, None)
            self.app.lineup.forget(thread)
            if thread in self.app.temp:
                await self.app.temp.end(thread)
            elif thread in self.app.link.chats:
                await self.away(thread, "delete")
            else:
                await self.app.keeper.delete(thread)
        left, failed = chats, []
        while left:
            refused = await self.each(left, one)
            again = [t for t, why in refused if why == keeping.HAS_FORK]
            if len(again) == len(left):
                failed += refused
                break
            failed += [f for f in refused if f[0] not in again]
            left = again
        for t, _ in failed:
            await self.app.codex.tell({"type": "deleting", "threadId": t, "on": False})
        return failed
