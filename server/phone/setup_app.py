"""The setup page for a computer without Onyx. It listens only on this computer, shows the page, and gives its place to switch.py once all is there.

    python setup_app.py"""
import asyncio, hmac, os, secrets, subprocess, sys, webbrowser
from aiohttp import web
import private, wizard

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
HOME = os.path.join(os.path.expanduser("~"), ".codex")
CODE = os.path.join(HOME, "phone-setup-code.txt")  # phone_app.py asks for the same code when the passcode is made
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


async def main():
    key, over, setting = code(), asyncio.Event(), wizard.Wizard()

    @web.middleware
    async def guard(request, handler):
        origin = request.headers.get("Origin")
        if request.host not in (f"127.0.0.1:{PORT}", f"localhost:{PORT}") or origin and origin.split("://", 1)[-1] != request.host:
            raise web.HTTPForbidden(text="wrong address")
        if request.method == "POST" and not hmac.compare_digest(request.headers.get("X-Setup-Code", "").encode(), key.encode()):
            raise web.HTTPUnauthorized()
        response = await handler(request)
        response.headers.update({"Content-Security-Policy": "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"})
        return response

    async def go(_):
        if not wizard.load().get("kinds"):
            return web.json_response({"error": "The setup is not finished yet."}, status=409)
        asyncio.get_running_loop().call_later(0.7, over.set)  # the answer goes out first
        return web.json_response({"ok": True})

    async def home(_):
        raise web.HTTPFound("/setup")

    async def status(_):
        return web.json_response({"loggedIn": False, "needsSetup": True, "power": "setup"})

    app = web.Application(middlewares=[guard])
    app.add_routes([web.get("/", home), web.get("/status", status), web.post("/setup/go", go), *setting.routes(HERE)])
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "127.0.0.1", PORT).start()
    address = f"http://127.0.0.1:{PORT}/setup#code={key}"
    print("The setup page opens in your browser. If it does not, open this address there:\n\n   " + address + "\n\nLeave this window open until the page says that Onyx is ready.", flush=True)
    if "--quiet" not in sys.argv:
        webbrowser.open(address)
    await over.wait()
    await runner.cleanup()


if __name__ == "__main__":
    os.makedirs(WORKSPACE, exist_ok=True)
    rules = os.path.join(WORKSPACE, "AGENTS.md")
    if not os.path.exists(rules):
        with open(os.path.join(HERE, "setup", "AGENTS.md"), encoding="utf-8") as start, open(rules, "w", encoding="utf-8") as f:
            f.write(start.read())
    asyncio.run(main())
    subprocess.Popen([os.path.join(os.path.dirname(sys.executable), "pythonw.exe"), os.path.join(ROOT, "switch.py"), "--start"], cwd=ROOT,
                     creationflags=subprocess.DETACHED_PROCESS | subprocess.CREATE_NEW_PROCESS_GROUP)
