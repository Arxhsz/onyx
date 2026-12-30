"""Turns Onyx on and off. This small program is the only part that keeps running: while Onyx is off it answers in its place on port 8787, so every
device can start it with a button. It uses only what Python brings along, to stay small (nothing of the server is loaded here).

    pythonw switch.py <Tailscale name> [--start]"""
import ctypes, hashlib, http.server, json, math, os, subprocess, sys, threading, time, urllib.request
from http.cookies import CookieError, SimpleCookie

ROOT = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("ONYX_SWITCH_PORT", 8787))
STATE = os.environ.get("ONYX_SWITCH_STATE") or os.path.join(os.path.expanduser("~"), ".codex", "phone-app.json")  # the logins, only read here


def config():
    """What the setup page wrote. Without it, server.cmd starts the model."""
    try:
        with open(os.environ.get("ONYX_CONFIG") or os.path.join(ROOT, "onyx.json"), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"} | {a for a in sys.argv[1:] if not a.startswith("--")} | set(config().get("hosts", []))
OFF, AGAIN = 75, 76  # how phone_app.py ends when somebody pressed Shut down or Restart
TIMES = os.environ.get("ONYX_SWITCH_TIMES") or os.path.join(os.path.dirname(STATE), "onyx-start-times.json")  # how long the last starts took
MODEL_LOG = os.path.join(ROOT, "engines", "polystrata", "coding.log")
PYTHON = os.path.join(ROOT, "tools-venv", "Scripts", "python.exe")
RELAY = os.path.join(os.path.expanduser("~"), r"AppData\Local\Programs\Python\Python311\pythonw.exe")
if not os.path.exists(RELAY):
    RELAY = os.path.join(ROOT, "tools-venv", "Scripts", "pythonw.exe")
QUIET = getattr(subprocess, "CREATE_NO_WINDOW", 0)
PAGE = """<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Onyx</title>
<style>body{background:#000;color:#f4f4f4;font:17px/1.5 -apple-system,"Segoe UI",sans-serif;display:grid;place-items:center;min-height:100dvh;margin:0;text-align:center}
button{font:600 16px inherit;border:0;border-radius:99px;padding:13px 30px;background:#fff;color:#000}button:disabled{opacity:.4}p{color:#8a8a8e}
#r{width:min(300px,76vw);height:6px;border-radius:3px;background:#262628;margin:0 auto 26px;overflow:hidden}#f{height:100%;width:0;background:#fff;border-radius:3px;transition:width 1s linear}</style>
<main><h1 id=t>Onyx is off</h1><p id=p>Your PC has its memory and graphics card for itself.</p><div id=r hidden><div id=f></div></div><button id=b>Start Onyx</button></main><script src=/switch.js></script></html>"""
SCRIPT = """const $=i=>document.getElementById(i);
async function look(){try{const s=await(await fetch('/status')).json();if(!s.power||s.power==='on')return location.reload();
const n=s.percent,on=s.power==='starting'&&n!=null;$('r').hidden=!on;if(on)$('f').style.width=n+'%';
$('b').hidden=s.power!=='off';$('b').disabled=!s.loggedIn;$('t').textContent={off:'Onyx is off',starting:on?'Starting… '+n+'%':'Starting…',closing:s.restart?'Restarting…':'Shutting down…'}[s.power];
$('p').textContent=s.problem||(s.power==='starting'?'Loading the model.':s.power==='closing'?'The open chats are being kept.':s.loggedIn?'Your PC has its memory and graphics card for itself.':'Start it from a device that is signed in.');}catch{}setTimeout(look,1000)}
$('b').onclick=async()=>{$('b').disabled=true;await fetch('/power',{method:'POST',headers:{'Content-Type':'application/json'},body:'{"on":true}'})};look()"""


def launcher():
    """The file that starts the model for the kind of chat that was used last."""
    models, kind = config().get("models") or {}, "coding"
    try:
        with open(os.path.join(ROOT, "mode.txt"), encoding="utf-8") as f:
            kind = "chat" if f.read().strip() == "chat" else "coding"
    except OSError:
        pass
    return (models.get(kind) or {}).get("launcher") or os.path.join(ROOT, "server.cmd")


class Onyx:
    """What is going on: off, starting or closing. While Onyx is on, it answers for itself."""

    def __init__(self):
        self.power, self.problem, self.relay = "off", "", None
        self.wanted = threading.Event()   # somebody pressed Start
        self.unwanted = threading.Event()  # somebody pressed Shut down while it was starting
        self.began, self.log_from = None, 0  # when the model began to load, and where its log ended then

    def healthy(self):
        try:
            with urllib.request.urlopen("http://127.0.0.1:8081/health", timeout=4) as r:
                return r.status == 200
        except OSError:
            return False

    def usual(self):
        try:
            with open(TIMES, encoding="utf-8") as f:
                last = sorted(float(t) for t in json.load(f))
            return min(max(last[len(last) // 2], 5), 600)
        except (OSError, ValueError, TypeError, IndexError):
            return 45

    def took(self, seconds):
        try:
            with open(TIMES, encoding="utf-8") as f:
                last = json.load(f)[-4:]
        except (OSError, ValueError, TypeError):
            last = []
        try:
            with open(TIMES, "w", encoding="utf-8") as f:
                json.dump([*last, round(seconds, 1)], f)
        except OSError:
            pass

    def percent(self):
        """How far the start is: the time against how long the last starts took, held to what the model's own log says is done."""
        if self.power != "starting" or self.began is None:
            return None
        share = (time.monotonic() - self.began) / self.usual()
        guess = 90 * share if share < 1 else 90 + 8 * (1 - math.exp(1 - share))
        try:
            with open(MODEL_LOG, "rb") as f:
                f.seek(self.log_from if os.path.getsize(MODEL_LOG) >= self.log_from else 0)
                said = f.read(200000)
        except OSError:
            said = b""
        low, high = (85, 98) if b"ready for requests" in said else (60, 98) if b": loaded in" in said else (5, 80) if b"engine started" in said else (0, 98)
        return int(min(max(guess, low), high))

    def start(self):
        """Loads the model. True when it is ready."""
        self.problem = ""
        if not self.relay or self.relay.poll() is not None:
            self.relay = subprocess.Popen([RELAY, os.path.join(ROOT, "codex_proxy.py")], cwd=ROOT, creationflags=QUIET)
        if self.healthy():
            return True
        self.log_from = os.path.getsize(MODEL_LOG) if os.path.exists(MODEL_LOG) else 0
        self.began = began = time.monotonic()
        window = subprocess.STARTUPINFO(dwFlags=subprocess.STARTF_USESHOWWINDOW, wShowWindow=7)
        subprocess.Popen(["cmd.exe", "/c", launcher()], creationflags=subprocess.CREATE_NEW_CONSOLE, startupinfo=window)
        end = time.monotonic() + 900
        while time.monotonic() < end:
            if self.unwanted.wait(1):
                return False
            if self.healthy():
                self.took(time.monotonic() - began)
                return True
        self.problem = "The model did not load. Try again, or look at the model window on the PC."
        return False

    def run(self):
        """Onyx itself, until it ends. Returns how it ended."""
        subprocess.run(["powershell", "-NoProfile", "-Command", LEFT], creationflags=QUIET)
        with open(os.path.join(ROOT, "phone-app.log"), "ab") as log:
            return subprocess.run([PYTHON, os.path.join(ROOT, "phone", "phone_app.py"), *sorted(h for h in HOSTS if ":" not in h)], cwd=ROOT, stdout=log, stderr=log,
                                  env={**os.environ, "ONYX_SWITCH": "1"}, creationflags=QUIET).returncode

    def stop(self):
        """The model writes down what it has read of the open chats first, so that a long chat goes on at once the next time."""
        ask = "import asyncio, models; models.leave(); asyncio.run(models.stop(True))"
        try:
            subprocess.run([PYTHON, "-c", ask], cwd=os.path.join(ROOT, "phone"), creationflags=QUIET, timeout=200)
        except subprocess.TimeoutExpired:
            pass
        if self.relay:
            self.relay.kill()
            self.relay = None
        subprocess.run(["powershell", "-NoProfile", "-Command", SWEEP], creationflags=QUIET)


# An old Codex server holds its port with an old key. One Codex server at most belongs to Onyx.
LEFT = r"""Get-CimInstance Win32_Process | ? { $_.Name -eq 'node.exe' -and $_.CommandLine -like '*app-server*ws://127.0.0.1:8085*' } | % { taskkill /T /F /PID $_.ProcessId | Out-Null }"""
# Whatever is left of Onyx after it was shut down: only programs of this folder, never this one.
SWEEP = LEFT + "\n$root = '" + ROOT.replace("'", "''") + r"""\'
Get-CimInstance Win32_Process | ? { $_.Name -match '^(python|pythonw|strata.*|llama-server|cmd)\.exe$' -and
  ("$($_.ExecutablePath)".StartsWith("${root}engines\", 'OrdinalIgnoreCase') -or $_.CommandLine -match [regex]::Escape($root) + '(server\.cmd|model-(chat|coding)\.cmd|codex_proxy\.py|phone\\phone_app\.py|engines\\)') } |
  % { taskkill /T /F /PID $_.ProcessId | Out-Null }"""

onyx = Onyx()


class Door(http.server.BaseHTTPRequestHandler):
    protocol_version, timeout = "HTTP/1.1", 20

    def log_message(self, *_):
        pass

    def known(self):
        try:
            token = SimpleCookie(self.headers.get("Cookie", "")).get("session")
            with open(STATE, encoding="utf-8") as f:
                return bool(token) and json.load(f)["sessions"].get(hashlib.sha256(token.value.encode()).hexdigest(), 0) > time.time()
        except (OSError, ValueError, KeyError, CookieError):
            return False

    def fine(self):
        """The same rules as the server's: the right name, and no page of somebody else."""
        host, origin = self.headers.get("Host", ""), self.headers.get("Origin")
        return host in HOSTS and (not origin or origin.split("://", 1)[-1] == host)

    def answer(self, code, body, kind="application/json"):
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
        self.send_response(code)
        for name, value in {"Content-Type": kind + "; charset=utf-8", "Content-Length": len(data), "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Connection": "close",
                            "Content-Security-Policy": "default-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'"}.items():
            self.send_header(name, str(value))
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def do_GET(self):
        path = self.path.split("?")[0]
        if not self.fine():
            self.answer(403, {})
        elif path in ("/status", "/power"):
            self.answer(200, {"loggedIn": self.known(), "needsSetup": False, "power": onyx.power, "problem": onyx.problem, "percent": onyx.percent(), "restart": onyx.power == "closing" and onyx.wanted.is_set()})
        elif path == "/":
            self.answer(200, PAGE, "text/html")
        elif path == "/switch.js":
            self.answer(200, SCRIPT, "text/javascript")
        else:
            self.answer(503, {"error": "Onyx is off."})

    def do_POST(self):
        size = self.headers.get("Content-Length", "0")
        body = self.rfile.read(int(size)) if size.isdigit() and int(size) < 4096 else b""
        if not self.fine():
            return self.answer(403, {})
        if self.path != "/power":
            return self.answer(503, {"error": "Onyx is off. Start it first."})
        if not self.known():
            return self.answer(401, {"error": "Sign in first."})
        try:
            on = json.loads(body)["on"] is True
        except (ValueError, KeyError, TypeError):
            return self.answer(400, {})
        if on and onyx.power != "starting":  # pressed while it closes: it starts again right after
            onyx.wanted.set()
        elif not on and onyx.power == "starting":
            onyx.unwanted.set()
        elif not on:
            onyx.wanted.clear()
        self.answer(200, {"power": "starting" if on else onyx.power if onyx.power == "off" else "closing"})


class Listening:
    """Answers on the port for as long as Onyx does not."""

    def __enter__(self):
        while True:
            try:
                self.server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Door)
                break
            except OSError:  # the old one is still letting go of it
                time.sleep(1)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 1}, daemon=True).start()

    def __exit__(self, *_):
        self.server.shutdown()
        self.server.server_close()


def serve(start):
    if start:
        onyx.wanted.set()
    while True:
        with Listening():
            onyx.began = None
            onyx.power = "starting" if onyx.wanted.is_set() else "off"
            onyx.wanted.wait()
            onyx.power = "starting"
            onyx.wanted.clear()
            onyx.unwanted.clear()
            ready = onyx.start()
        while ready:
            onyx.began, ended = None, onyx.run()
            if ended == AGAIN:
                onyx.wanted.set()
            if ended in (OFF, AGAIN):
                break
            with Listening():  # it broke: again in a moment, unless somebody does not want it any more
                onyx.power = "starting"
                if onyx.unwanted.wait(10):
                    break
        with Listening():
            onyx.power = "closing"
            onyx.stop()


http.server.ThreadingHTTPServer.allow_reuse_address = False  # on Windows two programs could otherwise share the port

if __name__ == "__main__":
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateEventW.restype = ctypes.c_void_p
    kernel.SetEvent.argtypes = kernel.CloseHandle.argtypes = [ctypes.c_void_p]
    kernel.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
    bell = kernel.CreateEventW(None, False, False, f"Onyx start {PORT}")
    if ctypes.get_last_error() == 183:  # it runs already: that one is told to start Onyx
        if "--start" in sys.argv:
            kernel.SetEvent(bell)
        sys.exit()

    def listen():
        while kernel.WaitForSingleObject(bell, 0xFFFFFFFF) == 0:
            if onyx.power == "off":
                onyx.wanted.set()
    threading.Thread(target=listen, daemon=True).start()
    serve("--start" in sys.argv)
