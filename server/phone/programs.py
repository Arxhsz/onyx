"""MCP servers that are programs on this PC, such as `npx -y some-server`: how one is written down, started, asked, and ended.

A program starts when it is needed and ends after ten quiet minutes, so it costs no memory in between. It gets no secrets of Onyx, only the keys the
user entered for it. It is started directly, never through a shell, so nothing in its arguments can become a second command.
"""
import asyncio, collections, ctypes, fnmatch, json, os, re, shlex, shutil, subprocess
from ctypes import wintypes as w

IDLE, START, ANSWER = 600, 180, 300  # seconds; the first start may have to download the server
MOST = 8_000_000                     # bytes of one message
SHELLS = {"cmd", "powershell", "pwsh", "bash", "sh", "zsh", "wsl", "wscript", "cscript", "mshta", "rundll32"}
ODD = re.compile(r'["%&|<>^!\r\n]')  # would mean something to cmd.exe, which runs .cmd files
EMPTY = re.compile(r"^$|^<.*>$|^\$?\{.*\}$|^\[.*\]$|your|xxx|\.\.\.|replace|changeme|placeholder", re.I)


# How a server is written down

def words(line):
    """A command line in parts; backslashes of Windows paths stay."""
    try:
        return [p[1:-1] if len(p) > 1 and p[0] == p[-1] and p[0] in "\"'" else p for p in shlex.split(line, posix=False)]
    except ValueError:
        raise RuntimeError("A quotation mark is missing in the command.")


def called(command, args):
    """A name for a server that came without one."""
    said = next((a for a in args if not a.startswith("-") and a not in ("dlx", "run", "exec")), command)
    said = re.sub(r"@[\w.^~-]+$", "", said) if said.count("@") > said.startswith("@") else said
    whole = re.split(r"[\\/]", said.rstrip("\\/"))
    said = whole[-2].lstrip("@") if whole[-1].lower() in ("mcp", "server", "mcp-server") and len(whole) > 1 else whole[-1]
    said = re.sub(r"\.(exe|cmd|js|mjs|py)$", "", said, flags=re.I)
    short = re.sub(r"^(mcp-server-|server-|mcp-)|(-mcp-server|-mcp|-server)$", "", said)
    return (short or said).replace("-", " ").replace("_", " ").strip().title()


def one(name, c):
    """One entry of a settings file."""
    if not isinstance(c, dict):
        raise RuntimeError("These settings are not in a form that MCP servers use.")
    pairs = lambda x: {str(k)[:100]: str(v)[:4000] for k, v in x.items()} if isinstance(x, dict) else {}
    url = c.get("url") or c.get("serverUrl") or c.get("httpUrl")
    if url:
        return {"name": name, "url": str(url), "headers": pairs(c.get("headers") or c.get("http_headers"))}
    command, args = c.get("command"), c.get("args") or []
    if isinstance(command, list):
        command, args = (command or [""])[0], command[1:]
    if not command or not isinstance(command, str) or not isinstance(args, list):
        raise RuntimeError("The settings need a command or a url.")
    if not args and " " in command and not os.path.exists(command):
        command, *args = words(command)
    return {"name": name or called(command, [str(a) for a in args]), "command": command, "args": [str(a) for a in args], "env": pairs(c.get("env") or c.get("environment"))}


def parse(text, name=""):
    """What people paste: an address, a command, settings as JSON, or `claude mcp add ...`. Gives a list of servers."""
    text, name = re.sub(r"^```\w*\s*|\s*```$", "", str(text or "").strip()), str(name or "").strip()
    if not text:
        raise RuntimeError("Give the address, the command, or the settings of the MCP server.")
    if text[0] == "{" or re.match(r'"[^"]+"\s*:\s*\{', text):
        for attempt in (text, "{" + text.rstrip(",") + "}"):
            try:
                got = json.loads(attempt)
                break
            except ValueError:
                got = None
        if not isinstance(got, dict):
            raise RuntimeError("These settings are not valid JSON.")
        got = got.get("mcp") if isinstance(got.get("mcp"), dict) else got
        got = next((got[k] for k in ("mcpServers", "servers", "mcp_servers") if isinstance(got.get(k), dict)), got)
        if "command" in got or "url" in got:
            return [one(name or str(got.get("name") or ""), got)]
        if not got:
            raise RuntimeError("There is no server in these settings.")
        return [one(name if name and len(got) == 1 else str(k), v) for k, v in list(got.items())[:10]]
    if re.match(r"https?://\S+$", text):
        return [{"name": name, "url": text, "headers": {}}]
    parts, env, headers = words(text), {}, {}
    if parts[1:3] == ["mcp", "add"]:  # the way other assistants write it
        parts, first = parts[3:], ""
        while parts:
            p = parts.pop(0)
            if p in ("-e", "--env", "-H", "--header") and parts:
                k, _, v = parts.pop(0).strip("\"'").partition("=" if p in ("-e", "--env") else ":")
                (env if p in ("-e", "--env") else headers)[k.strip()] = v.strip()
            elif p in ("-t", "--transport", "-s", "--scope", "--url") and parts and p != "--url":
                parts.pop(0)
            elif p == "--":
                break
            elif p == "--url":
                continue
            elif not first:
                first = p
            else:
                parts.insert(0, p)
                break
        name = name or first
        if parts and re.match(r"https?://", parts[0]):
            return [{"name": name, "url": parts[0], "headers": headers}]
    while parts and re.match(r"[A-Z][A-Z0-9_]*=", parts[0]):
        k, _, v = parts.pop(0).partition("=")
        env[k] = v
    if len(parts) == 1 and re.match(r"@[\w.-]+/[\w.-]+", parts[0]):  # only the name of a package
        parts = ["npx", "-y", parts[0]]
    if not parts:
        raise RuntimeError("The command is missing.")
    return [{"name": name or called(parts[0], parts[1:]), "command": parts[0], "args": parts[1:], "env": env}]


def missing(pairs):
    """The keys that are still empty or only a placeholder."""
    return [k for k, v in (pairs or {}).items() if EMPTY.search(str(v).removeprefix("Bearer ").strip())]


def plain(command, args):
    """Settings for Windows often start a program through cmd; that is left out."""
    if os.path.basename(command).lower() in ("cmd", "cmd.exe") and args and args[0].lower() == "/c" and len(args) > 1:
        return args[1], list(args[2:])
    return command, list(args)


def start_of(command, args):
    """What is really started."""
    command, args = plain(command, args)
    base = re.sub(r"\.(exe|cmd|bat)$", "", os.path.basename(command).lower())
    if base in SHELLS:
        raise RuntimeError("An MCP server cannot be started through a shell. Give its own command, such as npx or uvx.")
    if any(re.match(r"^<.+>$", a) for a in args):
        raise RuntimeError("Replace this in the command first: " + ", ".join(a for a in args if re.match(r"^<.+>$", a)))
    if base == "npx" and (node := shutil.which("node")):
        script = os.path.join(os.path.dirname(node), "node_modules", "npm", "bin", "npx-cli.js")
        if os.path.exists(script):
            return [node, script, *([] if {"-y", "--yes"} & set(args) else ["-y"]), *args]
    path = shutil.which(command)
    if not path:
        raise RuntimeError(f"{command} is not installed on the PC.")
    if path.lower().endswith((".cmd", ".bat")) and any(ODD.search(a) for a in args):
        raise RuntimeError("These arguments cannot be given to this program safely.")
    return [path, *args]


def line(c):
    """The command as people read it, without any key."""
    command, args = plain(c["command"], c.get("args") or [])
    return " ".join(f'"{p}"' if " " in p else p for p in [command, *args])


# A running one

kernel = ctypes.WinDLL("kernel32", use_last_error=True)
kernel.CreateJobObjectW.restype = kernel.OpenProcess.restype = w.HANDLE
kernel.CreateJobObjectW.argtypes = [ctypes.c_void_p, w.LPCWSTR]
kernel.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
kernel.AssignProcessToJobObject.argtypes = [w.HANDLE, w.HANDLE]
kernel.SetInformationJobObject.argtypes = [w.HANDLE, ctypes.c_int, ctypes.c_void_p, w.DWORD]
kernel.TerminateJobObject.argtypes = [w.HANDLE, w.UINT]
kernel.CloseHandle.argtypes = [w.HANDLE]


def job_for(pid):
    """Windows ends everything in the job, also what the program started, as soon as Onyx's server is gone."""
    job = kernel.CreateJobObjectW(None, None)
    limits = (ctypes.c_byte * 144)()
    ctypes.c_uint32.from_buffer(limits, 16).value = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    kernel.SetInformationJobObject(job, 9, limits, 144)
    process = kernel.OpenProcess(0x0101, False, pid)  # set quota, terminate
    if process:
        kernel.AssignProcessToJobObject(job, process)
        kernel.CloseHandle(process)
    return job


class Program:
    def __init__(self, c, folder, hidden):
        self.c, self.folder, self.hidden = c, folder, hidden
        self.process, self.job, self.number, self.waits, self.errors = None, None, 0, {}, collections.deque(maxlen=12)
        self.begin, self.busy, self.clock, self.tasks = asyncio.Lock(), 0, None, []

    def alive(self):
        return self.process is not None and self.process.returncode is None

    async def start(self, hello):
        if self.alive():
            return
        await self.close()
        what = start_of(self.c["command"], self.c.get("args") or [])
        env = {k: v for k, v in os.environ.items() if not any(fnmatch.fnmatch(k.upper(), p) for p in self.hidden)}
        env.update(self.c.get("env") or {}, PYTHONUTF8="1", NO_COLOR="1")
        os.makedirs(self.folder, exist_ok=True)
        try:
            self.process = await asyncio.create_subprocess_exec(*what, stdin=-1, stdout=-1, stderr=-1, cwd=self.folder, env=env, limit=MOST,
                                                                creationflags=subprocess.CREATE_NO_WINDOW)
        except OSError as e:
            raise RuntimeError(f"It could not be started: {e.strerror or e}")
        self.job = job_for(self.process.pid)
        self.errors.clear()
        self.tasks = [asyncio.create_task(self.listen(self.process)), asyncio.create_task(self.grumble(self.process))]
        try:
            got = await self.ask("initialize", hello, START)
            if "error" in got:
                raise RuntimeError(str(got["error"].get("message", "It refused."))[:300])
            await self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        except BaseException:
            await self.close()
            raise

    async def listen(self, process):
        try:
            while raw := await process.stdout.readline():
                try:
                    msg = json.loads(raw)
                except ValueError:
                    continue  # some print a greeting
                if not isinstance(msg, dict):
                    continue
                if "method" in msg:
                    if "id" in msg:  # it asks something; only a sign of life is answered
                        await self.send({"jsonrpc": "2.0", "id": msg["id"], **({"result": {}} if msg["method"] == "ping" else {"error": {"code": -32601, "message": "not supported"}})})
                elif msg.get("id") in self.waits and not self.waits[msg["id"]].done():
                    self.waits[msg["id"]].set_result(msg)
        except (ValueError, OSError, RuntimeError):
            pass  # too long a line, or it is gone
        await asyncio.sleep(0.2)  # its last words
        for f in self.waits.values():
            if not f.done():
                f.set_exception(RuntimeError("It ended by itself. " + self.last()))

    async def grumble(self, process):
        try:
            while raw := await process.stderr.readline():
                if text := raw.decode("utf-8", "replace").strip():
                    self.errors.append(text[:300])
        except (ValueError, OSError):
            pass

    def last(self):
        said = [e for e in self.errors if re.search(r"error|fail|not found|missing|required|invalid|must", e, re.I)] or list(self.errors)
        text = " ".join(said[-3:])
        for v in (self.c.get("env") or {}).values():
            text = text.replace(v, "…") if len(v) > 5 else text  # a key never shows up in a message
        return ("It said: " + text[:400]) if text else ""

    async def send(self, msg):
        try:
            self.process.stdin.write(json.dumps(msg).encode() + b"\n")
            await self.process.stdin.drain()
        except (OSError, AttributeError):
            raise RuntimeError("It ended by itself. " + self.last())

    async def ask(self, method, params, most):
        self.number += 1
        number, self.waits[self.number] = self.number, asyncio.get_running_loop().create_future()
        try:
            await self.send({"jsonrpc": "2.0", "id": number, "method": method, "params": params})
            return await asyncio.wait_for(self.waits[number], most)
        except asyncio.TimeoutError:
            raise RuntimeError(f"It did not answer within {most} seconds. " + self.last())
        finally:
            self.waits.pop(number, None)

    async def call(self, hello, method, params):
        if self.clock:
            self.clock.cancel()
        self.busy += 1
        try:
            async with self.begin:
                await self.start(hello)
            return await self.ask(method, params, ANSWER)
        finally:
            self.busy -= 1
            if not self.busy:
                self.clock = asyncio.create_task(self.later())

    async def later(self):
        await asyncio.sleep(IDLE)
        self.clock = None
        await self.close()

    async def close(self):
        if self.clock:
            self.clock.cancel()
            self.clock = None
        if self.job:
            kernel.TerminateJobObject(self.job, 0)
            kernel.CloseHandle(self.job)
            self.job = None
        if self.process:
            try:
                await asyncio.wait_for(self.process.wait(), 5)
            except asyncio.TimeoutError:
                self.process.kill()
            self.process = None
        for t in self.tasks:
            t.cancel()
        self.tasks = []
