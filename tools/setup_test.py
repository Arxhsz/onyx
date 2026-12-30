"""Goes through the setup like a person does, on a fresh Windows PC, with a very small model: choose, download, start, make the passcode, say hello.

    python setup_test.py <folder of Onyx>        only for a computer that has no Onyx yet"""
import asyncio, os, shutil, subprocess, sys, time
import aiohttp

ROOT, HOME = sys.argv[1], os.path.expanduser("~")
CODE = os.path.join(HOME, ".codex", "phone-setup-code.txt")
BASE = "http://127.0.0.1:8787"
MODEL = "unsloth/Qwen3.5-0.8B-GGUF:Q4_K_M"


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
            shown = set()

            async def talk(name, stop=None, seconds=1500):
                """A new chat with one message. With `stop` it is stopped after so many seconds."""
                await ws.send_json({"op": "new", "mode": "chat"})
                chat, words, asked, begun, turn = None, "", 0, time.time(), None
                while time.time() < begun + seconds:
                    try:
                        msg = await ws.receive_json(timeout=1)
                    except asyncio.TimeoutError:
                        msg = {"type": ""}
                    if stop and turn and time.time() - begun > stop:
                        await ws.send_json({"op": "stop", "threadId": chat})
                        stop = None
                    if msg["type"] == "reading" and msg.get("percent") is not None:
                        shown.add(msg["percent"])
                    if msg["type"] == "thread" and not chat:
                        chat, asked, begun = msg["thread"]["id"], 1, time.time()
                    elif msg["type"] == "error":
                        raise SystemExit(f"FAILED: {name}: {msg}")
                    elif msg.get("method") == "turn/started":
                        turn = True
                        continue
                    elif msg.get("method") == "item/completed" and msg["params"]["item"]["type"] == "agentMessage":
                        words = msg["params"]["item"]["text"]
                        continue
                    elif msg.get("method") == "turn/completed" and chat:
                        state = msg["params"]["turn"].get("status")
                        print(f"{name}: {state} after {time.time() - begun:.0f} s: {words[:120]!r}", flush=True)
                        if state == "interrupted" or words.strip():
                            return time.time() - begun
                        assert asked < 3, f"{name}: no answer"  # so small a model sometimes only thinks
                        asked += 1
                    else:
                        continue
                    await ws.send_json({"op": "send", "threadId": chat, "text": "Say hello in one short sentence.", "images": [], "files": [], "mode": "chat"})
                raise SystemExit(f"TOO LONG: {name}")

            async def become(kind):
                begun = time.time()
                await ws.send_json({"op": "model", "name": kind})
                while time.time() < begun + 60:
                    msg = await ws.receive_json(timeout=60)
                    if msg["type"] == "error":
                        raise SystemExit(f"FAILED: {kind}: {msg}")
                    if msg["type"] == "model" and msg["current"] == kind and not msg["switching"]:
                        print(f"now {kind}, after {time.time() - begun:.1f} s", flush=True)
                        return
                raise SystemExit(f"TOO LONG: changing to {kind}")
            await talk("stopped while it reads", stop=4)
            await talk("the first answer")
            assert shown, "nobody saw how far it was"
            print("shown while it read:", sorted(shown), flush=True)
            await talk("the second answer")
            await become("coding")
            await talk("coding, the first time")
            await become("chat")
            await talk("chat again")
            await become("coding")
            await talk("coding again")

        async def picker(**what):
            async with web.post(BASE + "/models", json=what, headers=signed) as r:
                return await r.json()

        async def choose(file, *kinds):
            """As the app does it: the loaded model makes room for another one. Onyx itself goes on."""
            begun, seen = time.time(), set()
            said = await picker(do="use", kinds=kinds, file=file)
            assert said["loading"], said

            async def there():
                said = await picker()
                if said["loading"]:
                    seen.add(said["loading"]["percent"])
                    return None
                return said
            said = await until("another model", 400, there)
            print(f"chosen for {kinds} in {time.time() - begun:.0f} s, seen {sorted(p for p in seen if p is not None)}:", {k: os.path.basename(m["file"]) for k, m in said["now"].items()}, "|", said["problem"], flush=True)
            await asyncio.sleep(4)
            await until("the server after it", 90, on)
            return said
        signed = {"Origin": BASE, "Cookie": session}
        async def looked():
            said = await picker()
            return said if said["models"] and not said["looking"] else None
        mine = (await until("the list of models", 120, looked))["models"]
        print("here:", [m["file"] for m in mine], flush=True)
        good = mine[0]["file"]
        other, broken = os.path.join(os.path.dirname(good), "other.gguf"), os.path.join(os.path.dirname(good), "broken.gguf")
        shutil.copyfile(good, other)
        with open(good, "rb") as f, open(broken, "wb") as g:
            g.write(f.read(60 << 20))  # its beginning is right, but most of it is missing
        said = await choose(other, "chat", "coding")
        assert said["now"]["chat"]["file"] == said["now"]["coding"]["file"] == other and not said["problem"], said
        said = await choose(good, "coding")
        assert said["now"]["chat"]["file"] == other and said["now"]["coding"]["file"] == good and not said["problem"], said
        said = await choose(broken, "chat", "coding")
        assert said["now"]["chat"]["file"] == other and said["now"]["coding"]["file"] == good and said["problem"], "it goes back to the ones that work"
        async with web.ws_connect(BASE + "/ws", headers={"Origin": BASE, "Cookie": session}, max_msg_size=0) as ws:
            await ws.send_json({"op": "visible", "on": True})
            await talk("after all of that")
        print("Setup: all fine", flush=True)


try:
    asyncio.run(main())
except BaseException:
    tell_logs()
    raise
finally:
    subprocess.run(["powershell", "-NoProfile", "-Command", "Get-CimInstance Win32_Process | ? { $_.CommandLine -like '*" + ROOT.replace("'", "''") + "*' -and $_.ProcessId -notin " + f"{os.getpid()},{os.getppid()},$PID" + " } | % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"])
