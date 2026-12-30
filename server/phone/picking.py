"""Choosing a model that is on this computer, for each kind of work, from inside the app. The one that is loaded steps aside for the new one, and nothing
else ends. When the new one does not start, switch.py brings the one before back and says why."""
import asyncio, os
from aiohttp import web
import images, models, wizard


class Picking:
    def __init__(self, app, setting):
        self.app, self.setting = app, setting  # phone_app.py itself, and the wizard that knows this computer
        self.found, self.pictures, self.looking, self.loading, self.problem, self.everywhere = None, [], None, None, "", False

    def now(self):
        config = wizard.load()
        out = {k: {"name": m.get("name"), "file": m.get("file")} for k, m in (config.get("models") or {}).items()}
        if images.ready():
            file = next(iter(images.FILES.values()))
            out["image"] = {"name": wizard.shown(file), "file": os.path.join(images.MODEL, file)}
        return out

    def state(self):
        loading = self.loading and {**self.loading, "percent": models.percent()}
        return {"type": "models", "now": self.now(), "models": self.found, "images": self.pictures, "looking": bool(self.looking and not self.looking.done()), "everywhere": self.everywhere,
                "loading": loading, "problem": self.problem or (wizard.load().get("notice") or "")}

    def look(self):
        """First where models usually lie, which takes seconds, then on every drive. Whatever is known already can be chosen meanwhile."""
        if self.looking and not self.looking.done():
            return
        few = ("name", "file", "size", "normal", "how", "why")

        async def work():
            if not self.setting.pc:
                self.setting.pc = await asyncio.to_thread(wizard.computer)
            used = [m["file"] for m in self.now().values() if m["file"]]
            if self.found is None:
                self.found = [{k: m[k] for k in few} for m in self.setting.usable(await asyncio.to_thread(wizard.beside, used), self.setting.pc)]
                await self.tell()
            for self.everywhere in (False, True):
                extra = []
                found = [{k: m[k] for k in few} for m in await self.setting.mine(self.setting.pc, self.everywhere, extra)]
                have = {os.path.normcase(m["file"]) for m in found}
                rest = [m for m in self.found or [] if os.path.normcase(m["file"]) not in have and os.path.isfile(m["file"])]
                self.found = sorted(found + rest, key=lambda m: (bool(m["why"]), m["normal"], -m["size"]))
                await self.tell()
                self.pictures = await asyncio.to_thread(wizard.painters, extra)
                await self.tell()
        self.looking = asyncio.create_task(self.told(work()))

    async def told(self, work):
        """Everybody who has the list open sees it change."""
        try:
            await work
        except (OSError, ValueError, RuntimeError) as e:
            self.problem = str(e) or "That did not work."
        finally:
            asyncio.get_running_loop().call_later(.05, lambda: self.app.in_background(self.tell()))

    async def tell(self):
        if phones := [p for p in self.app.codex.phones if p.get("picking")]:
            await self.app.codex.tell(self.state(), phones)

    async def ticks(self):
        while self.loading:
            await self.tell()
            await asyncio.sleep(1)

    async def use(self, kinds, file):
        """`kinds`: chat, coding or both, or image."""
        if self.loading:
            raise RuntimeError("Another model is being loaded. Wait a moment.")
        if kinds == ["image"]:
            one = next((p for p in self.pictures if p["file"] == file), None)
            if not one or one["why"]:
                raise RuntimeError(one["why"] if one else "Look for the models once more.")
            if self.app.studio.job:
                raise RuntimeError("A picture is being made. Wait for it, or stop it, then switch.")
            await asyncio.to_thread(self.setting.write, {"image": {"name": one["name"], "files": one["files"]}}, self.setting.pc)
            images.use(one["files"])
            self.problem = "" if images.ready() else "The program that draws is missing. Get the picture model under More models once."
            await self.app.codex.tell(self.app.studio.state())
            return await self.tell()
        if not kinds or set(kinds) - {"chat", "coding"}:
            raise RuntimeError("Choose what the model is for.")
        if not self.setting.engine_path():
            raise RuntimeError("The program that runs such models is missing. Get one model under More models once.")
        m = await asyncio.to_thread(wizard.described, file)
        if busy := await self.app.at_work():
            raise RuntimeError(f"“{busy[0]}” is still working. Stop it or wait, then choose again.")
        self.loading, self.problem = {"name": m["name"], "kinds": kinds}, ""
        self.app.in_background(self.ticks())
        self.app.in_background(self.load(kinds, m))

    async def load(self, kinds, m):
        app, before = self.app, wizard.profile.context()
        try:
            now = app.models.mode()
            kind = now if now in kinds else kinds[0]
            await asyncio.to_thread(self.setting.write, {k: m for k in kinds}, self.setting.pc)
            models.refresh()
            await app.change_model(kind, asked=True)
            self.problem = wizard.load().get("notice") or ""
        except RuntimeError as e:
            self.problem = str(e)
            if wizard.load().get("fresh"):  # it was refused before anything was loaded
                await asyncio.to_thread(self.setting.back)
                models.refresh()
        except (OSError, ValueError) as e:
            self.problem = str(e) or "That did not work."
        finally:
            self.loading = None
            await self.tell()
        if wizard.profile.context() != before:
            app.renew()  # Codex only reads how long a chat may be when it starts

    async def answer(self, msg):
        do = msg.get("do")
        if do == "use":
            self.problem = ""
            await self.use([str(k) for k in msg.get("kinds") or []], str(msg.get("file") or ""))
        elif do == "choose":
            got = (await self.setting.answer({"do": "choose"}))["models"]
            self.found = [{k: m[k] for k in ("name", "file", "size", "normal", "how", "why")} for m in got] + [m for m in self.found or [] if m["file"] not in [g["file"] for g in got]]
        elif do == "everywhere" or self.found is None:
            self.look()
        return self.state()

    async def heard(self, phone, msg):
        """From an app that is connected."""
        phone["picking"] = msg.get("do") != "shut"
        try:
            await phone.send_json(await self.answer(msg))
        except (RuntimeError, OSError, ValueError) as e:
            await phone.send_json({**self.state(), "problem": str(e) or "That did not work."})

    def routes(self):
        async def ask(request):
            if not self.app.logged_in(request):
                raise web.HTTPUnauthorized()
            try:
                return web.json_response(await self.answer(await request.json()))
            except (RuntimeError, OSError, ValueError) as e:
                return web.json_response({**self.state(), "problem": str(e) or "That did not work."})
        return [web.post("/models", ask)]
