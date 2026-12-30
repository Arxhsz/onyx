"""Commands with administrator rights, so that nobody has to click Windows' prompt for each of them.

Nothing presses that prompt; Windows lets no program do so. Instead, switching this on puts a small helper (admin-helper.ps1) into a folder
that only administrators can change, and a task that starts it with administrator rights. For that Windows asks once, and only a person at
the PC can say yes. From then on the helper runs what this server signs, and keeps a record of it. Switching it off removes both again.

Only chats of this PC in Full PC mode can use it. A few things that could take the PC's protection away or destroy it ask in any case.
"""
import asyncio, base64, contextlib, hashlib, hmac, json, os, re, secrets, subprocess, time
import private

TASK = "Onyx administrator"
PLACE = os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "Onyx Admin")
POWERSHELL = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), r"System32\WindowsPowerShell\v1.0\powershell.exe")
ALWAYS = re.compile(r"mppreference|windefend|\bwdfilter|securityhealth|enablelua|consentpromptbehavior|advfirewall|firewallprofile|firewallrule|\bmpssvc|wuauserv|usosvc|windowsupdate"
                    r"|\bbcdedit|\bdiskpart|clear-disk|initialize-disk|remove-partition|format-volume|(?<![\w-])format(?:\.com)?\s+[a-z]:|\bvssadmin|manage-bde|(?:disable|remove)-bitlocker"
                    r"|net1?\s+(?:user|localgroup)|-local(?:user|group)|\bcipher\s+/w|onyx admin|\s-e(?:nc?|nco\w*)?\s+[\w+/=]{16,}|frombase64string"
                    r"|(?:remove-item|\brm|\bdel|\brd|\brmdir|\bri)\b[^;|\n]*(?:c:\\(?:\*|windows|users|program files)?[\\*]*[\"']?(?:\s|$)|system32)", re.I)
S = {"type": "string"}
TOOL = {"name": "admin", "description": "Run a PowerShell command on this PC with administrator rights. Nobody has to click a Windows prompt for it. Use it whenever something needs administrator rights "
        "(installing for all users, services, HKLM, Program Files), instead of asking the user to do it or starting a program that shows such a prompt. It works in Full PC mode when the user has switched it on; "
        "if it is off, it says where the user can do that. Do everything else without it.",
        "inputSchema": {"type": "object", "properties": {"command": S, "cwd": S, "timeout": {"type": "integer", "description": "Seconds, 120 unless given, at most 1800."}}, "required": ["command"]}}
WORDS = "Administrator rights: you have them on this PC through the tool `admin`, %s. When something needs them, use it yourself and do not tell the user to click a Windows prompt."

SET_UP = r"""
$ErrorActionPreference = 'Stop'
$place = '%(place)s'
if (Test-Path $place) { Remove-Item $place -Recurse -Force }
New-Item -ItemType Directory "$place\out" -Force | Out-Null
[IO.File]::WriteAllText("$place\key.txt", [IO.File]::ReadAllText('%(key)s'))
& icacls "$place\key.txt" /inheritance:r /grant '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
[IO.File]::WriteAllText("$place\helper.ps1", [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('%(helper)s')), (New-Object Text.UTF8Encoding $true))
$do = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument '--headless "%(powershell)s" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%(place)s\helper.ps1" -Jobs "%(jobs)s"'
$who = New-ScheduledTaskPrincipal -UserId '%(user)s' -LogonType Interactive -RunLevel Highest
$how = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Queue -ExecutionTimeLimit (New-TimeSpan -Hours 4)
Register-ScheduledTask -TaskName '%(task)s' -Action $do -Principal $who -Settings $how -Description 'Runs commands with administrator rights that the Onyx AI was allowed to run. Switch it off in the settings of Onyx.' -Force | Out-Null
"""
TAKE_AWAY = r'''Unregister-ScheduledTask -TaskName '%s' -Confirm:$false
Start-Process '%s' -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "Start-Sleep 4; Remove-Item -LiteralPath '%s' -Recurse -Force"'''


def quoted(text):
    return str(text).replace("'", "''")


class Admin:
    def __init__(self, app, folder):
        self.app, self.jobs, self.key = app, os.path.join(folder, "jobs"), os.path.join(folder, "key.txt")
        self.changing, self.running = asyncio.Lock(), {}  # number of a command -> its chat

    @property
    def level(self):
        return self.app.rights.all()["admin"] if self.there() else "off"

    @staticmethod
    def there():
        return os.path.isfile(os.path.join(PLACE, "helper.ps1"))

    def words(self, thread):
        """For the instructions of a chat; nothing while it is off."""
        if self.level == "off" or thread in self.app.temp or thread in self.app.link.chats or not self.app.control.full_chat(self.app.work.root(thread)):
            return ""
        return WORDS % ("without asking" if self.level == "free" else "and the user is asked each time")

    async def choose(self, phone, wanted):
        """The switch in the settings. Switching on needs a yes from Windows, at the PC."""
        tell = lambda text: phone.send_json({"type": "error", "message": text})
        if self.changing.locked():
            return await tell("Windows is still asking on the PC.")
        async with self.changing:
            try:
                if wanted != "off" and not self.there():
                    await tell("Windows asks once on the PC. Click Yes there.")
                    await asyncio.to_thread(self.set_up)
                    await tell("Administrator rights are on.")
                elif wanted == "off" and self.there():
                    self.app.rights.set({"admin": "off"})
                    await self.run(TAKE_AWAY % (TASK, POWERSHELL, PLACE), None, 30)
                self.app.rights.set({"admin": wanted})
            except RuntimeError as e:
                await tell(str(e))
        await self.app.codex.tell(self.app.settings_message())  # a switch that did not work goes back

    def set_up(self):
        os.makedirs(self.jobs, exist_ok=True)
        private.write(self.key, base64.b64encode(secrets.token_bytes(32)).decode())
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "admin-helper.ps1"), "rb") as f:
            helper = base64.b64encode(f.read()).decode()
        script = SET_UP % {"place": quoted(PLACE), "key": quoted(self.key), "helper": helper, "powershell": POWERSHELL, "jobs": quoted(self.jobs), "task": TASK,
                           "user": quoted(os.environ.get("USERDOMAIN", "") + "\\" + os.environ.get("USERNAME", ""))}
        inner = base64.b64encode(script.encode("utf-16-le")).decode()
        ask = f"$p = Start-Process '{POWERSHELL}' -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand','{inner}'; exit $p.ExitCode"
        try:
            done = subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-Command", "-"], input=ask + "\n", capture_output=True, text=True, timeout=300,
                                  creationflags=subprocess.CREATE_NO_WINDOW).returncode
        except subprocess.TimeoutExpired:
            done = 1
        if done or not self.there():
            raise RuntimeError("Administrator rights stay off: nobody said yes to Windows on the PC, or it could not be set up.")

    async def use(self, args, thread, ask):
        """The tool. `ask` asks the user on all devices and raises when the answer is no."""
        command = str(args.get("command") or "").strip()
        if not command:
            raise RuntimeError("Give the command.")
        if not thread or thread in self.app.link.chats:
            raise RuntimeError("Only chats on the PC can use this.")
        if self.level == "off":
            raise RuntimeError("Administrator rights are off. Tell the user: Settings, Permissions, Administrator rights. Do not look for another way around it.")
        if not self.app.control.full_chat(self.app.work.root(thread)):
            raise RuntimeError("This works only in Full PC mode. Tell the user, who can switch the chat to it.")
        await ask("This PC, as administrator", {"command": command}, self.level != "free" or bool(ALWAYS.search(command)) or bool(self.app.rights.asks(command)))
        if self.level == "off":
            raise RuntimeError("The user has just switched it off.")
        limit = min(max(int(args.get("timeout") or 120), 1), 1800)
        code, end, text = await self.run(command, args.get("cwd") or self.app.codex.cwds.get(thread), limit, thread)
        note = {"stopped": "Stopped by the user.", "time": f"Stopped after {limit} seconds."}.get(end, "" if code == 0 else f"Exit code {code}.")
        if len(text) > 20000:
            text = text[:4000] + "\n[…]\n" + text[-15000:]
        return "\n".join(t for t in (text.strip(), note) if t) or "Done.", bool(end or code)

    def stop(self, thread):
        for number in [n for n, t in self.running.items() if t == thread]:
            open(os.path.join(self.jobs, number + ".stop"), "w").close()

    async def run(self, command, folder, limit, thread=None):
        number, code64 = secrets.token_hex(16), lambda t: base64.b64encode(t.encode()).decode()
        job = {"id": number, "at": int(time.time()), "limit": limit, "folder": code64(folder or os.path.expanduser("~")), "command": code64(command)}
        with open(self.key, encoding="utf-8") as f:
            key = base64.b64decode(f.read())
        said = "|".join(str(job[k]) for k in ("id", "at", "limit", "folder", "command"))
        job["sign"] = base64.b64encode(hmac.new(key, said.encode(), hashlib.sha256).digest()).decode()
        path, out = os.path.join(self.jobs, number + ".json"), os.path.join(PLACE, "out", number)
        with open(path + ".new", "w", encoding="utf-8") as f:
            json.dump(job, f)
        os.replace(path + ".new", path)
        self.running[number] = thread
        try:
            started = await asyncio.to_thread(self.wake)
            until = time.monotonic() + limit + 30
            while not os.path.exists(out + ".done"):
                if not started or time.monotonic() > until or time.time() - job["at"] > 20 and os.path.exists(path):
                    raise RuntimeError("The administrator helper does not answer. Switch administrator rights off and on again in the settings.")
                await asyncio.sleep(0.1)
        finally:
            self.running.pop(number, None)
            with contextlib.suppress(OSError):
                os.remove(path)

        def read():
            with open(out + ".done", encoding="utf-8") as f:
                over = json.load(f)
            text = []
            for kind in (".txt", ".err"):
                with contextlib.suppress(OSError), open(out + kind, encoding="utf-8", errors="replace") as f:
                    text.append(f.read())
            return over["code"], over["end"], "\n".join(t.strip() for t in text if t.strip())
        return await asyncio.to_thread(read)

    @staticmethod
    def wake():
        return subprocess.run(["schtasks", "/run", "/tn", TASK], capture_output=True, creationflags=subprocess.CREATE_NO_WINDOW).returncode == 0
