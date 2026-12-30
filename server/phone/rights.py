"""What the AI may do without asking. One set for all devices, changed in the settings of any of them.

browser   when buttons that buy, send, post or delete ask first: never, folder (only in chats in Folder mode) or always
web       whether reading a web page asks first in Folder mode
helpers   whether the AI may start helpers

What a chat in Full PC mode does without asking. Usually everything; each of these can be made to ask first:
delete    deleting files          install   installing and removing programs     system    changing Windows' own settings
close     closing programs, restarting and shutting down                         control   using the mouse and keyboard
admin     commands with administrator rights: off, ask or free. See admin.py.

A command is judged by its words. That catches what an AI plainly does, not what a script that it wrote may do later: a wall is only
Folder mode. Saved passwords are another matter: the vault asks for each use, whatever is set here.
"""
import re

CHOICES = {"browser": ("folder", "never", "always"), "web": (True, False), "helpers": (True, False), "delete": (True, False), "install": (True, False),
           "system": (True, False), "close": (True, False), "control": (True, False), "admin": ("off", "ask", "free")}  # the first one is the usual

HANDS = {"act", "click", "type", "keys", "move", "drag", "scroll", "open"}  # tools that use the mouse and keyboard
word = lambda names: rf"(?<![\w.-])(?:{names})(?![\w-])"
DOES = {
    "delete": ("Deletes files", word(r"remove-item|rm|ri|del|erase|rd|rmdir|unlink|shred|clear-recyclebin|clear-content|git\s+clean|git\s+reset\s+--hard")
               + r"|\brmtree\b|\bos\.(?:remove|unlink|rmdir)\b|\.delete\(|\.unlink\(|\bfind\b[^;|\n]*-delete\b|robocopy[^;|\n]*/(?:mir|purge)\b"),
    "install": ("Installs or removes a program", word(r"(?:winget|choco|scoop|brew|apt|apt-get)\s+(?:install|uninstall|upgrade|remove|update)|msiexec(?:\.exe)?"
                r"|(?:add|remove)-appx\w*|(?:un)?install-(?:module|package|script|windowsfeature)|(?:pip3?|cargo)\s+(?:un)?install|npm\s+(?:i|install|uninstall|remove)\s[^;|\n]*(?:-g|--global)")
                + r"|[\w-]*(?:setup|install)[\w.-]*\.(?:exe|msi|msix)\b"),
    "system": ("Changes the settings of the computer", word(r"reg(?:\.exe)?\s+(?:add|delete|import|copy|restore)|set-service|new-service|remove-service|(?:stop|start|restart)-service"
               r"|sc(?:\.exe)?\s+(?:config|create|delete|stop|start)|netsh|(?:set|new|remove|enable|disable)-net\w+|(?:set|add|remove)-mppreference|powercfg|schtasks"
               r"|(?:un)?register-scheduledtask|(?:enable|disable|set)-scheduledtask|bcdedit|dism|(?:enable|disable)-windowsoptionalfeature|set-executionpolicy|setx|takeown|icacls"
               r"|net\s+(?:user|localgroup)|(?:new|set|remove|add)-local\w+|defaults\s+write|systemsetup|pmset|launchctl")
               + r"|\b(?:set|new|remove|rename|clear|copy|move)-item(?:property)?\b[^;|\n]*(?:\bhk(?:lm|cu|cr|u|cc):|registry::)|\[environment\]::setenvironmentvariable"),
    "close": ("Closes programs or the computer", word(r"stop-process|spps|taskkill(?:\.exe)?|kill|pkill|killall|shutdown(?:\.exe)?|restart-computer|stop-computer|logoff|tskill")),
}
DOES = {k: (why, re.compile(p, re.I)) for k, (why, p) in DOES.items()}
HIDDEN = re.compile(r"\s-e(?:nc?|nco\w*)?\s+[\w+/=]{16,}|frombase64string", re.I)  # nobody can see what it does


class Rights:
    def __init__(self, app, full):
        self.app, self.full = app, full  # full: whether a chat has Full PC mode

    def all(self):
        kept = self.app.load_state().get("rights") or {}
        return {k: kept[k] if any(kept.get(k) is v or isinstance(v, str) and v == kept.get(k) for v in c) else c[0] for k, c in CHOICES.items()}

    def set(self, new):
        """Takes what it knows and leaves out the rest. True when something was changed."""
        new = {k: v for k, v in new.items() if k in CHOICES and any(v is c or isinstance(c, str) and v == c for c in CHOICES[k])}
        now = self.all()
        if not new or {**now, **new} == now:
            return False
        self.app.save_state({**self.app.load_state(), "rights": {**now, **new}})
        return True

    def browser_asks(self, thread):
        when = self.all()["browser"]
        return when == "always" or when == "folder" and not self.full(thread)

    def limited(self):
        """Whether Full PC has to look at commands at all."""
        now = self.all()
        return any(not now[k] for k in DOES)

    def asks(self, command):
        """Why a command has to be asked in Full PC mode, or nothing."""
        now, command = self.all(), " ".join(command) if isinstance(command, list) else str(command or "")
        kept = [k for k in DOES if not now[k]]
        if kept and HIDDEN.search(command):
            return "Does something that cannot be read"
        return next((DOES[k][0] for k in kept if DOES[k][1].search(command)), "")

    def tool_asks(self, name, args):
        """The same for the tools that work on a computer."""
        return bool(self.asks(args.get("command"))) if name == "run" else name in HANDS and not self.all()["control"]

    def given(self, thread, method, params):
        """An approval that Codex asks for and that needs nobody."""
        if method == "item/tool/requestUserInput":
            return False
        if self.full(thread):
            why = self.asks(params.get("command")) if method in ("item/commandExecution/requestApproval", "execCommandApproval") else ""
            if why:
                params["reason"] = why
            return not why
        return method == "mcpServer/elicitation/request" and params.get("serverName") == "web" and not self.all()["web"]
