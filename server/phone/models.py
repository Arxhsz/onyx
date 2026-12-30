"""Which kind of chat the model works for, and starting and stopping it.

Chat and Coding are two ways to use the same model, so changing between them takes no time: only a word in mode.txt changes, which the relay
(modes.py) reads too. The older chat model (9B, chat-server.cmd) still counts as chat when somebody starts it by hand.
What the setup page wrote into onyx.json goes before all of this: there each kind can have a model of its own."""
import asyncio, json, os, subprocess, sys, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODELS = {
    "coding": {"label": "Coding", "launcher": os.path.join(ROOT, "server.cmd")},
    "chat": {"label": "Chat", "launcher": os.path.join(ROOT, "server.cmd")},
}
SHARED, SMALL = "Qwen4-35B", "Qwen3.5-9B"  # parts of the file names
MODE = os.path.join(ROOT, "mode.txt")


def chosen():
    """The models of the setup page: {kind: {name, launcher, match}}. `match` is the name of the file, or empty for what was set up by hand."""
    try:
        with open(os.environ.get("ONYX_CONFIG") or os.path.join(ROOT, "onyx.json"), encoding="utf-8") as f:
            found = json.load(f).get("models") or {}
        return {k: found[k] for k in ("coding", "chat")} if found else {}
    except (OSError, ValueError, KeyError):
        return {}


CHOSEN, loader = {}, None  # loader: what brings in a model right now


def refresh():
    """After another model was chosen."""
    CHOSEN.clear()
    CHOSEN.update(chosen())
    for kind, m in CHOSEN.items():
        MODELS[kind]["launcher"] = m["launcher"]


refresh()


def percent():
    return loader.percent() if loader else None


async def load(name):
    """Starts a model of the setup page as switch.py does: with a second try for a full graphics card, and with the one before when it does not start."""
    global loader
    if ROOT not in sys.path:
        sys.path.append(ROOT)
    import switch
    set_mode(name)
    loader = switch.Onyx()
    loader.power = "starting"
    try:
        if not await asyncio.to_thread(loader.start, False):
            raise RuntimeError(loader.problem or "The model did not start.")
    finally:
        loader = None
        refresh()


def fetch(path):
    try:
        with urllib.request.urlopen("http://127.0.0.1:8081" + path, timeout=5) as r:
            return json.load(r)
    except (OSError, ValueError):
        return None


def current():
    path = str((fetch("/props") or {}).get("model_path", ""))
    if CHOSEN and path:
        fits = [k for k, m in CHOSEN.items() if m["match"] and m["match"] in path] or [k for k, m in CHOSEN.items() if not m["match"]]
        return mode() if len(fits) == 2 else fits[0] if fits else None
    return "chat" if SMALL in path else mode() if SHARED in path else None


def shared():
    """Whether the one model for both kinds is loaded, so that changing between them takes no time."""
    if CHOSEN:
        return CHOSEN["chat"]["match"] == CHOSEN["coding"]["match"] and current() is not None
    return SHARED in str((fetch("/props") or {}).get("model_path", ""))


def mode():
    try:
        with open(MODE, encoding="utf-8") as f:
            return "chat" if f.read().strip() == "chat" else "coding"
    except OSError:
        return "chat" if CHOSEN else "coding"


def set_mode(name):
    with open(MODE + ".new", "w", encoding="utf-8") as f:
        f.write(name)
    os.replace(MODE + ".new", MODE)


def available():
    return {k: m["label"] for k, m in MODELS.items() if os.path.exists(m["launcher"])}


def working():
    return any(s.get("is_processing") for s in fetch("/slots") or [])


def start(name):
    set_mode(name)
    subprocess.Popen(["cmd.exe", "/c", MODELS[name]["launcher"]], creationflags=subprocess.CREATE_NEW_CONSOLE,
                     startupinfo=subprocess.STARTUPINFO(dwFlags=subprocess.STARTF_USESHOWWINDOW, wShowWindow=7))


async def stop(force=False):
    """Frees the graphics card. With `force` also when it works on something, which nobody waits for then."""
    if not force and working():
        raise RuntimeError("The model is busy. Stop that reply or wait.")
    shells = await asyncio.to_thread(windows)
    if not force:
        await asyncio.to_thread(leave)
    subprocess.run(["taskkill", "/F", "/IM", "llama-server.exe"], capture_output=True)
    for pid, _ in await asyncio.to_thread(servers, 8081):
        subprocess.run(["taskkill", "/F", "/T", "/PID", pid], capture_output=True)
    for pid in shells:  # each would wait for a key for ever
        subprocess.run(["taskkill", "/F", "/PID", pid], capture_output=True)
    await asyncio.sleep(2)


def windows():
    """The console windows that `start` opened."""
    ask = "Get-CimInstance Win32_Process -Filter \"Name='cmd.exe'\" | ForEach-Object { \"$($_.ProcessId) $($_.CommandLine)\" }"
    found = subprocess.run(["powershell", "-NoProfile", "-Command", ask], capture_output=True, text=True, creationflags=subprocess.CREATE_NO_WINDOW).stdout
    ends = tuple(f"cmd.exe /c {os.path.join(ROOT, name)}".lower() for name in ("server.cmd", "chat-server.cmd", "model-chat.cmd", "model-coding.cmd"))
    return [line.split(" ", 1)[0] for line in found.splitlines() if line.strip().lower().endswith(ends)]


# Runs as a program of its own, because it joins the console of the model server for a moment.
BREAK = """import ctypes, sys
k = ctypes.windll.kernel32
k.FreeConsole()
if k.AttachConsole(int(sys.argv[1])):
    k.SetConsoleCtrlHandler(None, True)
    k.GenerateConsoleCtrlEvent(0, 0)
"""


def servers(port):
    """(process, its parent) of the model servers on `port` that can end by themselves. The venv's python starts the real one, which is the last."""
    ask = "Get-CimInstance Win32_Process -Filter \"Name='llama-server.exe' or Name='python.exe'\" | ForEach-Object { \"$($_.ProcessId) $($_.ParentProcessId) $($_.CommandLine)\" }"
    found = subprocess.run(["powershell", "-NoProfile", "-Command", ask], capture_output=True, text=True, creationflags=subprocess.CREATE_NO_WINDOW).stdout
    ours = [line.split(" ", 2) for line in found.splitlines() if f"--port {port}" in line and ("--cache-disk" in line or "--engine strata" in line)]
    return [(pid, parent) for pid, parent, _ in ours]


def leave(most=60, port=8081):
    """Asks the model server to end by itself, as Ctrl+C in its window would. Only then does it write what it has read of the open chats to the
    disk (--cache-disk), and a long chat goes on in a second instead of a quarter of an hour."""
    ours = servers(port)
    pids = [pid for pid, _ in ours]
    if port == 8081:
        try:  # PolyStrata keeps the open chat only when it is asked to
            subprocess.run([sys.executable, os.path.join(ROOT, "engines", "polystrata", "resume.py"), "save"], capture_output=True, timeout=90,
                           creationflags=subprocess.CREATE_NO_WINDOW)
        except (OSError, subprocess.TimeoutExpired):
            pass
    for pid, parent in ours:
        if parent in pids:
            continue  # it shares the console of its parent and ends with it
        subprocess.run([sys.executable, "-c", BREAK, pid], creationflags=subprocess.CREATE_NEW_CONSOLE, startupinfo=subprocess.STARTUPINFO(
            dwFlags=subprocess.STARTF_USESHOWWINDOW, wShowWindow=0))
        end = time.time() + most
        while time.time() < end and pid in subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/NH"], capture_output=True, text=True).stdout:
            time.sleep(0.5)
        subprocess.run(["taskkill", "/F", "/FI", "IMAGENAME eq cmd.exe", "/PID", parent], capture_output=True)  # its window would ask whether to end the batch job


async def switch(name, force=False):
    if name == await asyncio.to_thread(current):
        return
    if await asyncio.to_thread(shared):
        return set_mode(name)
    await stop(force)
    if CHOSEN:
        return await load(name)
    start(name)
    for _ in range(120):
        await asyncio.sleep(3)
        if await asyncio.to_thread(current) == name:
            return
    raise RuntimeError("The model did not start. Check server.log on the PC.")
