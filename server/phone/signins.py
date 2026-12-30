"""Accounts that the AI's browser is signed in to, such as Google. They are kept as the browser's own cookies in its profile, never here:
this file only knows where the browser is signed in, by the names of the cookies. No value of a cookie leaves this
file, except to the site it belongs to: a video that only signed-in people see is fetched as its owner (see video).

Signing in happens in an ordinary Edge window of the same profile on the PC, which another device can show and use (signview.py), or in the live picture
of the AI's own page after "Take over"."""
import asyncio, contextlib, hmac, json, os, re, secrets, subprocess, sys, time, urllib.parse

import private, signview
from aiohttp import web

OPEN = "A sign-in window of your browser is open on the PC. Wait until the user has closed it, then try again."
# id -> name, where to sign in, where its cookies are, the cookies that are there only while somebody is signed in
ASK = "The site shows this only to people who are signed in. Ask the user to sign in there once, under Sign-ins in Onyx's menu. Then it works."
SITES = {
    "google": ("Google", "https://accounts.google.com/", "google.com", {"SAPISID", "__Secure-1PSID"}),
    "microsoft": ("Microsoft", "https://login.live.com/", "live.com", {"MSPAuth", "__Host-MSAAUTHP", "MSPProf"}),
    "github": ("GitHub", "https://github.com/login", "github.com", {"user_session"}),
    "x": ("X", "https://x.com/i/flow/login", "x.com", {"auth_token"}),
    "facebook": ("Facebook", "https://www.facebook.com/login", "facebook.com", {"c_user"}),
    "reddit": ("Reddit", "https://www.reddit.com/login", "reddit.com", {"reddit_session"}),
    "linkedin": ("LinkedIn", "https://www.linkedin.com/login", "linkedin.com", {"li_at"}),
    "amazon": ("Amazon", "https://www.amazon.com/", "amazon.com", {"at-main"}),
}
FLAGS = ["--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-background-mode", "--disable-component-update",
         "--disable-features=msImplicitSignin,msEdgeStartupBoost,CalculateNativeWinOcclusion", "--disable-backgrounding-occluded-windows", "--new-window"]


def refused(url):
    """The site whose sign-in this page is and that refuses browsers steered by a program. It is done in the window on the PC (see window)."""
    parts = urllib.parse.urlsplit(url or "")
    return "google" if parts.hostname == "accounts.google.com" and re.search(r"/(signin|ServiceLogin|InteractiveLogin|AddSession)\b", parts.path) else ""


def belongs(domain, site):
    domain = domain.lstrip(".").lower()
    return domain == site or domain.endswith("." + site)


class Signins:
    def __init__(self, browser):
        self.browser, self.path, self.looking = browser, os.path.join(browser.app.ROOT, "onyx-signins.json"), None
        self.view = signview.View(self)
        try:
            with open(self.path, encoding="utf-8") as f:
                self.known = json.load(f)  # id -> {"state": "in" or "again", "since", "ends"}
        except (OSError, ValueError):
            self.known = {}

    def message(self):
        now, out = time.time(), []
        for i, (name, url, _, _) in SITES.items():
            k = self.known.get(i) or {}
            state = "again" if k.get("state") == "in" and 0 < k.get("ends", 0) < now else k.get("state", "out")
            out.append({"id": i, "name": name, "url": url, "state": state, "since": k.get("since")})
        return {"type": "signins", "accounts": out, "window": self.browser.window_open is not None}

    async def tell(self):
        await self.browser.app.codex.tell(self.message())

    def moved(self):
        """The browser went to another page: that is when a sign-in begins or ends. Looked at once it has calmed down."""
        if not self.looking or self.looking.done():
            async def later():
                await asyncio.sleep(4)
                await self.look()
            self.looking = self.browser.go(later())

    async def look(self):
        if not self.browser.pipe:
            return
        try:
            cookies = (await self.browser.pipe.call("Storage.getCookies", limit=8)).get("cookies", [])
        except (RuntimeError, AttributeError):
            return
        now, before = time.time(), json.dumps(self.known, sort_keys=True)
        for i, (_, _, site, names) in SITES.items():
            ends = [c.get("expires", -1) for c in cookies if c["name"] in names and belongs(c["domain"], site) and (c.get("expires", -1) < 0 or c["expires"] > now)]
            old = self.known.get(i)
            if ends:
                self.known[i] = {"state": "in", "since": old["since"] if old and old["state"] == "in" else int(now), "ends": int(max(ends))}
            elif old and old["state"] == "in":
                self.known[i] = {**old, "state": "again"}
        if json.dumps(self.known, sort_keys=True) != before:
            await self.keep()

    async def keep(self):
        await asyncio.to_thread(private.write, self.path, json.dumps(self.known))
        await self.tell()

    async def window(self, url, limit, phone=None, size=None):
        """Opens Edge on the PC for the person at it, and waits until they have closed it. No program steers or reads that window.
        With `phone` that device shows it and passes on the person's own taps and letters."""
        browser = self.browser
        if browser.window_open:
            raise RuntimeError(OPEN)
        if not re.match(r"https://[^/\\\s]+(/|$)", url) and not re.match(r"http://(localhost|127\.0\.0\.1)[:/]", url):
            raise RuntimeError("Only a secure address opens there.")
        exe = next((e for e in browser.EDGE if os.path.isfile(e)), None)
        if not exe:
            raise RuntimeError("Microsoft Edge is not installed on this PC.")
        if any(t.work and not t.work.done() for t in browser.tabs.values()):
            raise RuntimeError("The browser is busy in another chat. Try again in a moment.")
        await asyncio.to_thread(browser.prepare_folder)
        await browser.shut()  # two Edges cannot share one profile
        await asyncio.to_thread(self.no_saving)
        shape = []
        if phone:
            wide, high = size if size else (520, 860)
            shape = ["--window-position=0,0", f"--window-size={min(max(int(wide), 520), 1280)},{min(max(int(high), 560), 1000)}"]
        browser.window_open = process = subprocess.Popen([exe, f"--user-data-dir={browser.folder}", *FLAGS, *shape, url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        await self.tell()
        if phone:
            await self.view.show(phone)
            browser.go(self.view.watch(process))
        try:
            await asyncio.wait_for(asyncio.shield(browser.go(self.after(process))), limit)
        except asyncio.TimeoutError:
            raise RuntimeError("The sign-in window is still open on the PC. The user has to close it first.")

    def no_saving(self):
        """The window does not offer to save passwords: they belong into the vault."""
        path = os.path.join(self.browser.folder, "Default", "Preferences")
        with contextlib.suppress(OSError, ValueError):
            with open(path, encoding="utf-8") as f:
                kept = json.load(f)
            if kept.get("credentials_enable_service") is not False:
                kept["credentials_enable_service"] = False
                with open(path, "w", encoding="utf-8") as f:
                    json.dump(kept, f)

    async def after(self, process):
        """Once the window is really gone the hidden browser may use the profile again, and looks where it is signed in now."""
        await asyncio.to_thread(process.wait)
        self.browser.window_open = None
        await self.view.ended()
        with contextlib.suppress(RuntimeError):
            await self.browser.start()
            await self.look()
        await self.tell()
        await self.rest()

    async def rest(self):
        """Nobody looks at the browser that was only started for this."""
        if not self.browser.tabs:
            await self.browser.shut()

    # Videos that a site shows only to people who are signed in

    def open_door(self):
        """The tool that watches videos is another program of this user. The word it has to know lies in a file that nobody else on this PC can read."""
        self.word = secrets.token_urlsafe(32)
        private.write(self.browser.app.DOOR, json.dumps({"port": self.browser.app.PORT, "word": self.word}))

    async def video(self, request):
        given = request.headers.get("Authorization", "").removeprefix("Bearer ")
        passed_on = any(h.lower().startswith(("x-forwarded", "tailscale-")) for h in request.headers)
        if passed_on or request.remote != "127.0.0.1" or not hmac.compare_digest(given.encode(), self.word.encode()):
            raise web.HTTPForbidden()
        try:
            return web.json_response(await self.fetch(str((await request.json()).get("url"))))
        except (RuntimeError, OSError, ValueError, asyncio.TimeoutError) as e:
            return web.json_response({"error": str(e) or "It took too long."})

    async def fetch(self, url):
        """Hands the site its own cookies, as the browser does it, and nothing of them to anybody else."""
        parts = urllib.parse.urlsplit(url)
        host = {"youtu.be": "www.youtube.com"}.get((parts.hostname or "").lower(), (parts.hostname or "").lower())
        browser = self.browser
        if parts.scheme != "https" or "." not in host:
            raise RuntimeError("Only a secure link works with the user's sign-in.")
        if browser.window_open:
            raise RuntimeError(OPEN)
        if not os.path.isdir(browser.folder):
            raise RuntimeError(ASK)
        await browser.start()
        found = (await browser.pipe.call("Storage.getCookies"))["cookies"]
        await self.rest()
        cookies = [{k: c.get(k) for k in ("name", "value", "domain", "path", "secure", "expires")} for c in found if belongs(host, c["domain"].lstrip(".").lower())]
        if not cookies:
            raise RuntimeError(ASK)
        run = await asyncio.create_subprocess_exec(sys.executable, os.path.join(os.path.dirname(os.path.abspath(private.__file__)), "..", "video.py"), "--fetch",
                                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                                   env={**os.environ, "PYTHONUTF8": "1"}, creationflags=subprocess.CREATE_NO_WINDOW)
        try:
            out, _ = await asyncio.wait_for(run.communicate(json.dumps({"url": url, "cookies": cookies}).encode()), 900)
        finally:
            if run.returncode is None:
                run.kill()
        return json.loads(out)

    async def out(self, i):
        """Signs out by deleting the cookies of that site in the AI's browser."""
        site = SITES[i][2]
        await self.browser.start()
        for c in (await self.browser.pipe.call("Storage.getCookies"))["cookies"]:
            if belongs(c["domain"], site):
                page = next((s for s, v in self.browser.sessions.items() if v["type"] == "page"), None)
                if page:
                    await self.browser.pipe.call("Network.deleteCookies", {"name": c["name"], "domain": c["domain"], "path": c["path"]}, page)
        self.known.pop(i, None)
        await self.keep()
        await self.rest()
