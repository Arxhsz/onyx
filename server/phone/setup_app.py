"""The setup page for a computer without Onyx. It listens only on this computer, shows the page, and gives its place to switch.py once all is there.
It needs no window, and every step is written down when it is done: after a restart, or when it was closed too early, it goes on from there.

    pythonw setup_app.py        a second start only shows the page again"""
import asyncio, hmac, json, os, secrets, subprocess, sys, time, urllib.request, webbrowser
from aiohttp import web
import private, wizard

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
HOME = os.path.join(os.path.expanduser("~"), ".codex")
CODE = os.path.join(HOME, "phone-setup-code.txt")  # phone_app.py asks for the same code when the passcode is made
STATE = os.environ.get("ONYX_SWITCH_STATE") or os.path.join(HOME, "phone-app.json")  # the logins, the same file as phone_app.py's
IDLE = 3 * 3600  # nobody has looked at the page for this long: it ends, and the start menu brings it back
PORT = int(os.environ.get("ONYX_SETUP_PORT", 8787))
WORKSPACE = os.path.join(os.path.expanduser("~"), "codex-workspace")


def code():
    try:
        with open(CODE, encoding="utf-8") as f:
            if known := f.read().strip():
                return known
    except OSError:
        pass
    os.makedirs(HOME, exist_ok=True)
    new = "".join(secrets.choice("ABCDEFGHJKMNPQRSTUVWXYZ23456789") for _ in range(8))
    private.write(CODE, new)
    return new


def logins():
    try:
        with open(STATE, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {"sessions": {}}


def keep(passcode):
    """Written down at once, so that nothing after it can lose it. A passcode that is there already is only changed in the app."""
    state = logins()
    if "hash" in state:
        return
    if len(passcode) < 8:
        raise ValueError("Use at least 8 characters.")
    state["salt"] = secrets.token_hex(16)
    state["hash"] = private.pass_hash(passcode, state["salt"])
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    private.write(STATE, json.dumps(state))


def running():
    """What answers on the port already: "setup", another state of Onyx, or None."""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{PORT}/status", timeout=5) as r:
            return json.load(r).get("power") or "on"
    except (OSError, ValueError, AttributeError):
        return None


async def main():
    key, over, setting, seen = code(), asyncio.Event(), wizard.Wizard(again="--again" in sys.argv), [time.monotonic()]

    @web.middleware
    async def guard(request, handler):
        origin = request.headers.get("Origin")
        if request.host not in (f"127.0.0.1:{PORT}", f"localhost:{PORT}") or origin and origin.split("://", 1)[-1] != request.host:
            raise web.HTTPForbidden(text="wrong address")
        if request.method == "POST" and not hmac.compare_digest(request.headers.get("X-Setup-Code", "").encode(), key.encode()):
            raise web.HTTPUnauthorized()
        if request.path.startswith("/setup"):
            seen[0] = time.monotonic()
        response = await handler(request)
        response.headers.update({"Content-Security-Policy": "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"})
        return response

    async def go(_):
        if not wizard.load().get("kinds") or "hash" not in logins():
            return web.json_response({"error": "The setup is not finished yet."}, status=409)
        asyncio.get_running_loop().call_later(0.7, over.set)  # the answer goes out first
        return web.json_response({"ok": True})

    async def passcode(request):
        try:
            given = (await request.json()).get("passcode")
            await asyncio.to_thread(keep, str(given or ""))
        except (OSError, ValueError, AttributeError) as e:
            return web.json_response({"error": str(e) or "The passcode could not be saved."}, status=400)
        return web.json_response({"ok": True})

    async def home(_):
        raise web.HTTPFound("/setup")

    async def status(_):
        return web.json_response({"loggedIn": False, "needsSetup": True, "passcode": "hash" in logins(), "power": "setup"})

    app = web.Application(middlewares=[guard])
    app.add_routes([web.get("/", home), web.get("/status", status), web.post("/setup/go", go), web.post("/setup/passcode", passcode), *setting.routes(HERE)])
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "127.0.0.1", PORT).start()
    address = f"http://127.0.0.1:{PORT}/setup#code={key}"
    if sys.stdout and sys.stdout.isatty():  # the address holds the code: it goes to a person, never into a log
        print("The setup page opens in your browser. If it does not, open this address there:\n\n   " + address, flush=True)
    if "--quiet" not in sys.argv:
        webbrowser.open(address)
    while not over.is_set():
        if time.monotonic() - seen[0] > IDLE and not setting.busy():
            break
        try:
            await asyncio.wait_for(over.wait(), 60)
        except asyncio.TimeoutError:
            pass
    await runner.cleanup()
    return over.is_set()


if __name__ == "__main__":
    os.makedirs(WORKSPACE, exist_ok=True)
    rules = os.path.join(WORKSPACE, "AGENTS.md")
    if not os.path.exists(rules):
        with open(os.path.join(HERE, "setup", "AGENTS.md"), encoding="utf-8") as start, open(rules, "w", encoding="utf-8") as f:
            f.write(start.read())
    if not sys.stdout:  # without a window, what happens goes into a file
        sys.stdout = sys.stderr = open(os.path.join(ROOT, "setup.log"), "a", encoding="utf-8", buffering=1)
    end = time.monotonic() + 15
    while "--again" in sys.argv and running() and time.monotonic() < end:  # switch.py is just leaving
        time.sleep(.5)
    if there := running():  # started a second time
        if "--quiet" not in sys.argv:
            webbrowser.open(f"http://127.0.0.1:{PORT}" + (f"/setup#code={code()}" if there == "setup" else ""))
        sys.exit()
    if not asyncio.run(main()):
        sys.exit()
    subprocess.Popen([os.path.join(os.path.dirname(sys.executable), "pythonw.exe"), os.path.join(ROOT, "switch.py"), "--start"], cwd=ROOT,
                     creationflags=subprocess.DETACHED_PROCESS | subprocess.CREATE_NEW_PROCESS_GROUP)
