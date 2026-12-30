"""Reads the commands of the AI: which files they write, what they do in a few plain words, and the code inside them, also while it is still being
written. Used by the relay (codex_proxy.py), which keeps a file as it was before, and by the phone server for titles and for live code."""
import difflib, json, ntpath, os, re, shlex

ARG = r"""('[^'\n]*'|"[^"\n]*"|\$\w+|[^\s|;,()'"]+)"""
BLOCK = re.compile(r"""@(['"])[ \t]*\r?\n(.*?)(?:\r?\n\1@|\Z)""", re.S)
WRAPPER = re.compile(r'''^"?[^"\n]*?(?:powershell|pwsh)(?:\.exe)?"?\s+(?:-\w+\s+(?:Bypass\s+)?)*?-(?:Command|c)\s+''', re.I)
UNIX = re.compile(r"^/\S*/(?:zsh|bash|sh) -l?c (.+)$", re.S)
PATCH = re.compile(r"^\*\*\* (Add|Update|Delete) File: (.+?)\s*$", re.M)
NOISE = re.compile(r"\s-(?:Encoding|ErrorAction|ea|Delimiter|Width)\s+\S+|\s-(?:NoNewline|Force|Append|Raw|Recurse|Confirm:\$false|File|Directory)\b", re.I)
WRITES = [re.compile(r"(?:WriteAll(?:Text|Lines|Bytes)|AppendAll(?:Text|Lines))\(\s*" + ARG, re.I),
          re.compile(r"(?<![\w-])(?:Set-Content|Add-Content|Out-File|Clear-Content|Remove-Item|Tee-Object)\s+(?:-(?:LiteralPath|Path|FilePath)\s+)?" + ARG, re.I),
          re.compile(r"(?<![\w-])(?:Set-Content|Add-Content|Out-File|Clear-Content|Remove-Item|New-Item)\b[^|;\n]*?\s-(?:LiteralPath|Path|FilePath)\s+" + ARG, re.I),
          re.compile(r"(?<![\w-])(?:Move-Item|Copy-Item)\s+(?:-(?:LiteralPath|Path)\s+)?" + ARG, re.I),
          re.compile(r"(?<![\w-])(?:Move-Item|Copy-Item)\s+(?:-(?:LiteralPath|Path)\s+)?(?:'[^'\n]*'|\"[^\"\n]*\"|\S+)\s+(?:-Destination\s+)?" + ARG, re.I),
          re.compile(r"(?<![\w=>*2-])>{1,2}\s*" + ARG)]
CODE_FILE = re.compile(r"[^\\/:*?\"<>|\n]+\.\w{1,8}$")
MOST_LINES = 1200


def unquoted(text):
    """Codex hands a command over quoted for a shell, in pieces: C:'"\\\\src"' and so on. This is what was meant."""
    try:
        words = shlex.split(text)
    except ValueError:  # cut off, or not quoted that way
        words = []
    if len(words) == 1:
        return words[0]
    return text[1:-1] if len(text) > 1 and text[0] == text[-1] and text[0] in "\"'" else text


def plain(command):
    """Without the shell it is started with."""
    try:
        words = shlex.split(command) if re.search(r"powershell|pwsh", command[:120], re.I) else []
    except ValueError:
        words = []
    if len(words) > 2 and words[-2].lower() in ("-command", "-c") and re.search(r"(?:powershell|pwsh)(?:\.exe)?$", words[0], re.I):
        return words[-1]
    m = WRAPPER.match(command)
    if m:
        return unquoted(command[m.end():].strip())
    m = UNIX.match(command)
    return unquoted(m[1].strip()) if m else command


def bare(command):
    """The command itself, without the texts it carries."""
    return NOISE.sub("", BLOCK.sub("''", command))


def names_in(command):
    return {m[1].lower(): m[3] for m in re.finditer(r"""\$(\w+)\s*=\s*(['"])([^'"\n]*)\2""", command)}


def value(arg, known):
    """What an argument stands for, or nothing when only PowerShell knows."""
    if arg.startswith("$"):
        return known.get(arg[1:].lower())
    if arg[:1] in "'\"":
        text = arg[1:-1]
        if arg[0] == '"':
            text = re.sub(r"\$\{?(\w+)\}?", lambda m: known.get(m[1].lower(), m[0]), text)
        return None if "$" in text else text
    return None if arg.startswith("-") or "$" in arg else arg


def files(command, cwd=""):
    """The files that a command writes, moves or deletes, as far as its text shows. In the order of the command."""
    command, found = plain(command), []
    if "*** Begin Patch" in command:
        found = [(m.start(), m[2]) for m in PATCH.finditer(command)]
    short = bare(command)
    known = names_in(short)
    for rule in WRITES:
        for m in rule.finditer(short):
            path = value(m[1], known)
            if path and not re.search(r'[*?<>|"\n]|^&|^\$null$|^/dev/', path) and not re.fullmatch(r"\d+", path):
                found.append((m.start(), path))
    out = []
    for _, path in sorted(found):
        path = path.replace("/", "\\") if re.match(r"[A-Za-z]:|[^/]", path) and os.name == "nt" and not path.startswith("/") else path
        full = path if ntpath.isabs(path) or path.startswith("/") else ntpath.join(cwd, path) if cwd else ""
        full = ntpath.normpath(full) if full and not full.startswith("/") else full
        if full and full not in out:
            out.append(full)
    return out


def last(path):
    return re.split(r"[\\/]", path.rstrip("\\/"))[-1] or path


def listed(paths):
    names = list(dict.fromkeys(map(last, paths)))
    return ", ".join(names[:2]) + (f" and {len(names) - 2} more" if len(names) > 2 else "")


def title(command):
    """What the command does, in a few words, or nothing when that is not clear."""
    text = plain(command)
    short = bare(text)
    known = names_in(short)
    written = files(text, "C:\\")
    if written:
        gone = re.search(r"(?<![\w-])(Remove-Item|rm|del)\b", short, re.I) and not re.search(r"WriteAll|Set-Content|Out-File|\*\*\* ", text, re.I)
        return ("Deleting " if gone else "Editing ") + listed(written)
    program = re.search(r"(?:^|[;&|\n]\s*)(?:&\s*)?(?:'[^'\n]*[\\/]|\"[^\"\n]*[\\/]|\S*[\\/])?(pio|platformio|npm|npx|pnpm|yarn|node|cargo|python3?|py|pip3?|pytest|dotnet|gradlew?|make|cmake|"
                        r"go|javac?|xcodebuild|swift|adb|esptool|docker|git|winget|ffmpeg)(?:\.exe|\.cmd|\.py)?['\"]?(?=\s|$)([^\n;|]*)", short, re.I)
    if program:
        name, rest = program[1].lower(), re.sub(r"['\"]", "", program[2]).strip()
        if name in ("pio", "platformio"):
            return "Uploading to the board" if "upload" in rest else "Reading the board's output" if "monitor" in rest else "Building the firmware" if rest.startswith("run") else "Running PlatformIO"
        if name == "git":
            return "Git: " + (rest.split() or ["status"])[0]
        if name in ("pip", "pip3") or re.match(r"(i|install|add|ci)\b", rest):
            return f"Installing with {name}"
        if re.match(r"(run\s+)?(build|compile)\b", rest) or name in ("cmake", "make", "xcodebuild", "gradle", "gradlew"):
            return "Building the program"
        if re.match(r"(run\s+)?test\b", rest) or name == "pytest":
            return "Running the tests"
        script = next((last(w) for w in rest.split() if re.search(r"\.\w{1,4}$", w)), "")
        return "Running " + (script or (name + " " + " ".join(rest.split()[:2])).strip() if name not in ("python", "python3", "py") or script else "a Python script")
    path = lambda m: value(m[1], known) if m else None
    if re.search(r"IO\.Ports\.SerialPort", short, re.I):
        return "Reading the board's output"
    look = re.search(r"(?:Select-String|findstr|(?<![\w-])rg|(?<![\w-])grep)\b(.*)", short, re.I)
    if look:
        what = re.search(r"""-Pattern\s+(?:'([^'\n]+)'|"([^"\n]+)"|([^\s'"|-]\S*))""", look[1], re.I) or re.search(r"""(?:-Pattern\s+|^\s*(?:-\w+\s+)*)(?:'([^'\n]+)'|"([^"\n]+)"|([^\s'"|-]\S*))""", look[1])
        words = next((g for g in what.groups() if g), "") if what else ""
        where = re.search(r"-(?:LiteralPath|Path)\s+" + ARG, look[1], re.I)
        where = where and value(where[1].rstrip(","), known)
        where = f"Searching {last(where)}" if where and CODE_FILE.search(where) and "*" not in where else "Searching"
        return f"{where} for \u201c{words[:40] + ('…' if len(words) > 40 else '')}\u201d" if words else "Searching in files"
    read = re.findall(r"(?:ReadAll(?:Text|Lines|Bytes)\(\s*|(?<![\w-])(?:Get-Content|gc|cat|type|head|tail)\s+(?:-(?:LiteralPath|Path)\s+|-n?\s?\d+\s+)*|(?<![\w-])sed\s+-n\s+\S+\s+)" + ARG, short, re.I)
    read = [v for v in (value(a, known) or last(a.strip("'\"")) for a in read) if "$" not in v and CODE_FILE.search(v)]
    if read:
        return "Reading " + listed(read)
    folder = re.search(r"(?<![\w-])(?:Get-ChildItem|gci|ls|dir)\b(?:\s+-(?:LiteralPath|Path))?(?:\s+" + ARG + ")?", short, re.I)
    if folder:
        where = path(folder) if folder[1] else None
        return "Looking in " + last(where) if where and where != "." else "Looking at the files"
    site = re.search(r"(?:Invoke-WebRequest|Invoke-RestMethod|(?<![\w-])(?:iwr|irm|curl|wget))\b.*?https?://([^/\s'\"]+)", short, re.I | re.S)
    if site:
        return "Fetching from " + site[1]
    if re.search(r"\bGet-(?:Process|CimInstance|Service|PnpDevice|NetTCPConnection)\b", short, re.I):
        return "Checking the computer"
    return None


# Live code

def field(text, name):
    """A text field of JSON that may still be growing."""
    m = re.search(rf'"{name}"\s*:\s*"', text)
    if not m:
        return None
    raw = re.match(r'(?:[^"\\]+|\\.)*', text[m.end():], re.S)[0]
    for cut in range(0, 7):  # an escape may have been cut in half
        try:
            return json.loads('"' + raw[:len(raw) - cut] + '"', strict=False).encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace")
        except ValueError:
            continue
    return ""


def compared(old, new, done):
    """Lines with their marks: ' ' as before, '-' gone, '+' new. While the new text is being written, only its beginning is compared."""
    old, new = old.splitlines(), new.splitlines()
    rows = []
    if done:
        for how, a, b, c, d in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
            if how == "equal":
                rows += [(" ", x) for x in old[a:b]]
            else:
                rows += [("-", x) for x in old[a:b]] + [("+", x) for x in new[c:d]]
        return rows
    same = 0
    while same < min(len(old), len(new)) and old[same] == new[same]:
        same += 1
    return [(" ", x) for x in new[:same]] + [("+", x) for x in new[same:]]


def edits(text, done):
    """old and new of each edit in the arguments of edit_file."""
    rows, parts = [], re.split(r'(?=\{\s*"(?:old|new)"\s*:)', text)
    for n, part in enumerate(parts[1:], 2):
        old, new = field(part, "old"), field(part, "new")
        if old is None and new is None:
            continue
        rows += [("~", "")] if rows else []
        rows += [("-", x) for x in (old or "").splitlines()] if new is None else compared(old or "", new, done or n < len(parts))
    return rows


def view(name, text, done):
    """One call as a section: {"title", "path", "what": "code" or "command", "rows": [(mark, line)]}. Nothing for calls without code."""
    name = name.rsplit("__", 1)[-1]
    if name in ("edit_file", "write_file"):
        path, whole = field(text, "path") or "", field(text, "text")
        if whole is None and '"edits"' in text:
            rows = edits(text[text.index('"edits"'):], done)
        else:
            rows = [("+", x) for x in (whole or "").splitlines()]
        return {"title": last(path) or "A file", "path": path, "what": "code", "rows": rows[-MOST_LINES:]}
    command = text if name == "apply_patch" and not text.startswith("{") else field(text, "cmd") or field(text, "command") or field(text, "input") if name in ("exec_command", "shell_command", "shell", "exec", "apply_patch", "run") else None
    if not command:
        return None
    if "*** Begin Patch" in command:
        found = list(PATCH.finditer(command))
        rows = []
        for n, m in enumerate(found):
            body = command[m.end():found[n + 1].start() if n + 1 < len(found) else len(command)].split("*** End Patch")[0]
            rows += [("~", last(m[2]))] if len(found) > 1 else []
            rows += [("~", "") if x.startswith("@@") else (x[:1] if x[:1] in "+-" else " ", x[1:]) for x in body.strip("\n").splitlines()]
        path = found[-1][2] if found else ""
        return {"title": listed([m[2] for m in found]) or "A file", "path": path, "what": "code", "rows": rows[-MOST_LINES:]}
    blocks = list(BLOCK.finditer(command))
    if blocks:
        short, rows = bare(command), []
        change = len(blocks) > 1 and re.search(r"ReadAll|Get-Content|\.Replace\(", command[:blocks[0].start()] + (short if done else ""), re.I)
        last_open = not re.search(r"""\n['"]@""", command[blocks[-1].start():])
        change = change or len(blocks) == 1 and last_open and re.search(r"ReadAllText|Get-Content", command[:blocks[0].start()], re.I)
        if change:
            for n in range(0, len(blocks), 2):
                rows += [("~", "")] if rows else []
                if n + 1 < len(blocks):
                    rows += compared(blocks[n][2], blocks[n + 1][2], n + 2 < len(blocks) or not last_open)
                else:
                    rows += [("-", x) for x in blocks[n][2].splitlines()]
        else:
            for b in blocks:
                rows += ([("~", "")] if rows else []) + [("+", x) for x in b[2].splitlines()]
        before = BLOCK.sub("''", command[:blocks[-1].start()])
        paths = files(command, "C:\\") or [m[2] for m in re.finditer(r"""(['"])((?:[A-Za-z]:|\.{0,2}[\\/])[^'"\n]*\.\w{1,8})\1""", before)]
        return {"title": listed(paths[-1:]) or "Code", "path": paths[-1] if paths else "", "what": "code", "rows": rows[-MOST_LINES:]}
    paths = files(command, "")
    return {"title": title(command) or "Command", "path": paths[-1] if paths else "", "what": "command", "rows": [(" ", x) for x in command.splitlines()][-MOST_LINES:]}
