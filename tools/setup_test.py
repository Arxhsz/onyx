"""Goes through the setup like a person does, on a fresh Windows PC, with a very small model: choose, download, start, make the passcode, say hello.

    python setup_test.py <folder of Onyx>        only for a computer that has no Onyx yet"""
import asyncio, os, subprocess, sys, time
import aiohttp

ROOT, HOME = sys.argv[1], os.path.expanduser("~")
CODE = os.path.join(HOME, ".codex", "phone-setup-code.txt")
BASE = "http://127.0.0.1:8787"
MODEL = "unsloth/Qwen3-0.6B-GGUF:Q4_K_M"


async def until(what, seconds, look):
    end, last = time.time() + seconds, None
    while time.time() < end:
        try:
            if (last := await look()):
                return last
        except (aiohttp.ClientError, OSError, ValueError) as e:
            last = e
        await asyncio.sleep(1)
    raise SystemExit(f"TOO LONG: {what} ({last!r})")


def tell_logs():
    for name in ("setup.log", "phone-codex-server.log", "phone-app.log", "model.log"):
        path = os.path.join(ROOT, name)
        if os.path.exists(path):
            with open(path, encoding="utf-8", errors="replace") as f:
                print(f"--- {name}\n" + f.read()[-5000:], flush=True)


async def main():
    if os.path.exists(os.path.join(HOME, ".codex", "phone-app.json")):
        raise SystemExit("There is an Onyx on this computer already.")
    python = os.path.join(ROOT, "tools-venv", "Scripts", "python.exe")
    with open(os.path.join(ROOT, "setup.log"), "wb") as log:
        subprocess.Popen([python, os.path.join(ROOT, "phone", "setup_app.py"), "--quiet"], cwd=ROOT, stdout=log, stderr=log)
    async with aiohttp.ClientSession() as web:
        async def status():
            async with web.get(BASE + "/status") as r:
                return await r.json()
        await until("the setup page", 60, status)
        with open(CODE, encoding="utf-8") as f:
            code = f.read().strip()
        async with web.post(BASE + "/setup/ask", json={"do": "computer"}) as r:
            assert r.status == 401, "nobody without the code"

        async def ask(**what):
            async with web.post(BASE + "/setup/ask", json=what, headers={"X-Setup-Code": code}) as r:
                said = await r.json()
                assert "error" not in said, said
                return said
        pc = await ask(do="computer")
        print("computer:", {k: v for k, v in pc.items() if k in ("ram", "cards", "cores", "system")}, flush=True)
        found = (await ask(do="find", kind="chat"))["models"]
        print("found for chat:", [(m["name"], m.get("tag")) for m in found[:4]], flush=True)
        assert found, "nothing was found that fits"
        small = (await ask(do="given", kind="chat", words=MODEL))["models"][0]
        await ask(do="start", chosen={"chat": {"id": MODEL, "name": small["name"]}})

        async def loaded():
            job = await ask(do="state")
            if job.get("stage") == "failed" or job.get("problem"):
                raise SystemExit(f"FAILED: {job}")
            return job.get("stage") == "done"
        await until("the download", 600, loaded)
        print("downloaded", flush=True)
        async with web.post(BASE + "/setup/passcode", json={"passcode": "short"}, headers={"X-Setup-Code": code}) as r:
            assert r.status == 400, await r.text()
        async with web.post(BASE + "/setup/passcode", json={"passcode": "only-for-this-test"}, headers={"X-Setup-Code": code}) as r:
            assert r.status == 200, await r.text()
        async with web.post(BASE + "/setup/go", headers={"X-Setup-Code": code}) as r:
            assert (await r.json()).get("ok")

        async def on():
            now = await status()
            return now if now.get("power") in (None, "on") else None
        print("on:", await until("Onyx starting", 300, on), flush=True)
        async with web.post(BASE + "/login", json={"passcode": "wrong-one", "code": code}, headers={"Origin": BASE}) as r:
            assert r.status == 403, await r.text()
        async with web.post(BASE + "/login", json={"passcode": "only-for-this-test", "code": code}, headers={"Origin": BASE}) as r:
            assert r.status == 200, await r.text()
            session = r.headers["Set-Cookie"].split(";")[0]
        async with web.ws_connect(BASE + "/ws", headers={"Origin": BASE, "Cookie": session}, max_msg_size=0) as ws:
            await ws.send_json({"op": "visible", "on": True})
            await ws.send_json({"op": "new", "mode": "chat"})
            say = lambda: ws.send_json({"op": "send", "threadId": chat, "text": "Say hello in one short sentence.", "images": [], "files": [], "mode": "chat"})
            chat, words, asked, end = None, "", 1, time.time() + 1800  # a cloud computer reads the long beginning very slowly
            while time.time() < end:
                msg = await ws.receive_json(timeout=max(1, end - time.time()))
                if msg["type"] == "thread" and not chat:
                    chat = msg["thread"]["id"]
                    await say()
                elif msg["type"] == "error":
                    raise SystemExit(f"FAILED: {msg}")
                elif msg.get("method") == "item/completed" and msg["params"]["item"]["type"] == "agentMessage":
                    words = msg["params"]["item"]["text"]
                elif msg.get("method") == "turn/completed" and chat:
                    print("turn:", msg["params"]["turn"].get("status"), msg["params"]["turn"].get("error"), "\nanswer:", words[:300], flush=True)
                    if not words.strip():  # so small a model sometimes only thinks
                        assert asked < 3, "no answer"
                        asked += 1
                        await say()
                        continue
                    print("Setup: all fine", flush=True)
                    return
            raise SystemExit("TOO LONG: the answer")


try:
    asyncio.run(main())
except BaseException:
    tell_logs()
    raise
finally:
    subprocess.run(["powershell", "-NoProfile", "-Command", "Get-CimInstance Win32_Process | ? { $_.CommandLine -like '*" + ROOT.replace("'", "''") + "*' -and $_.ProcessId -notin " + f"{os.getpid()},{os.getppid()},$PID" + " } | % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"])
