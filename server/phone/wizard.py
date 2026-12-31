"""Setting Onyx up: what the person wants, what this computer can do, which models fit, getting them, and writing it all down.

Used by setup_app.py on a new computer, and by the running server when somebody wants other models later. Any model in the GGUF format can be
used: found by the search, given by a link, or lying on this computer already. What was chosen is in onyx.json beside the server; without
that file the computer runs as it was set up by hand."""
import asyncio, collections, contextlib, ctypes, glob, hashlib, json, os, re, shutil, struct, subprocess, sys, threading, time, urllib.parse, webbrowser, winreg, zipfile
import aiohttp
import profile_codex as profile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CONFIG = os.environ.get("ONYX_CONFIG") or os.path.join(ROOT, "onyx.json")
CHOSEN = os.path.join(os.path.dirname(CONFIG), "onyx-setup.json")  # what is being downloaded, so that a setup that was cut off goes on by itself
STORE = os.environ.get("ONYX_MODELS") or os.path.join(os.path.expanduser("~"), "models")
HUB, GIT = "https://huggingface.co", "https://api.github.com/repos/"
KINDS = ("chat", "coding", "image")
GB = 1 << 30
ROOM = 32768  # a chat needs this much: what Onyx tells the model at the start is about 14000 tokens long
AGENT = {"User-Agent": "onyx-setup"}
QUIET = getattr(subprocess, "CREATE_NO_WINDOW", 0)
QUANT = re.compile(r"(?i)(?:^|[-_./])((?:UD-)?(?:I?Q\d+(?:_[A-Z0-9]+)*|TQ\d_\d|BF16|F16|F32))(?=[-_./]|$)")
PART = re.compile(r"-(\d{5})-of-(\d{5})\.gguf$", re.I)
SIZE = re.compile(r"(?i)(?<![\d.a-z])(\d+(?:\.\d+)?)B(?:-A(\d+(?:\.\d+)?)B)?(?![a-z])")
FREE = re.compile(r"(?i)abliterat|uncensor|heretic|unfiltered|decensor|derestrict|dolphin")  # does not refuse. Everything else is called a normal model
PIECE = re.compile(r"(?i)ngram|imatrix|(?:^|[/_.-])(?:patch|draft|lora|adapter)(?=[-_./]|$)|(?:^|/)mtp-")  # files beside a model that are no model by themselves
NOT_CHAT = re.compile(r"(?i)embed|rerank|draft|tts|whisper|\bocr\b|guard|assistant-only|mmproj")

# Pictures: FLUX.2 klein in sizes that fit small and large graphics cards. Anything else can be given as a file.
FLUX, TEXT, VAE = "unsloth/FLUX.2-klein-4B-GGUF", "unsloth/Qwen3-4B-GGUF", "Comfy-Org/flux2-dev"
IMAGE = [  # (name, picture model, text model, GB of memory it needs)
    ("FLUX.2 klein 4B, best quality", "Q8_0", "Q4_K_M", 6.5), ("FLUX.2 klein 4B", "Q6_K", "Q4_K_M", 5), ("FLUX.2 klein 4B, small", "Q4_K_M", "Q4_K_M", 3.5), ("FLUX.2 klein 4B, smallest", "Q2_K", "Q3_K_M", 2.5)]


def load():
    try:
        with open(CONFIG, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save(config):
    with open(CONFIG + ".new", "w", encoding="utf-8") as f:
        json.dump(config, f, indent=1)
    os.replace(CONFIG + ".new", CONFIG)


# This computer

class Memory(ctypes.Structure):
    _fields_ = [("size", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [(n, ctypes.c_ulonglong) for n in ("total", "free", "page", "page_free", "virtual", "virtual_free", "more")]


def cards():
    """Graphics cards: [{name, memory in bytes, nvidia}], the largest first."""
    out = []
    with contextlib.suppress(OSError, subprocess.SubprocessError, ValueError):
        said = subprocess.run(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader,nounits"], capture_output=True, text=True, timeout=20, creationflags=QUIET).stdout
        for line in said.splitlines():
            name, size = line.rsplit(",", 1)
            out.append({"name": name.strip(), "memory": int(size) << 20, "nvidia": True})
    known = {c["name"] for c in out}
    with contextlib.suppress(OSError):
        place = r"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, place) as top:
            for n in range(40):
                with contextlib.suppress(OSError), winreg.OpenKey(top, f"{n:04}") as key:
                    name, size = winreg.QueryValueEx(key, "DriverDesc")[0], winreg.QueryValueEx(key, "HardwareInformation.qwMemorySize")[0]
                    if name not in known and size >= GB:
                        known.add(name)
                        out.append({"name": name, "memory": int(size), "nvidia": "nvidia" in name.lower()})
    return sorted(out, key=lambda c: -c["memory"])


def computer():
    memory = Memory(size=ctypes.sizeof(Memory))
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(memory))
    name = "Processor"
    with contextlib.suppress(OSError), winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"HARDWARE\DESCRIPTION\System\CentralProcessor\0") as key:
        name = " ".join(winreg.QueryValueEx(key, "ProcessorNameString")[0].split())
    drives = [{"path": d, "free": shutil.disk_usage(d).free, "total": shutil.disk_usage(d).total} for d in (f"{c}:\\" for c in "CDEFGHIJKLMNOPQRSTUVWXYZ")
              if ctypes.windll.kernel32.GetDriveTypeW(d) == 3 and os.path.exists(d)]
    build = sys.getwindowsversion().build
    return {"processor": name, "threads": os.cpu_count() or 4, "memory": memory.total, "cards": cards(), "drives": drives,
            "system": f"Windows {11 if build >= 22000 else 10}", "store": STORE}


# Models: how large, how fast, how good

def measures(name, size, total=0, arch=""):
    """(billions of parameters, those at work for each word). Some models use only a few of theirs at a time and are fast with little graphics memory."""
    found = SIZE.search(name.replace("_", "-"))
    whole = float(found[1]) if found else total / 1e9 if total > 2e8 else size / GB * 1.7
    if found and whole * 1.2 < total / 1e9 < whole * 2.5:  # some have more than their name says
        whole = total / 1e9
    active = min(float(found[2]), whole) if found and found[2] else whole / 8 if "moe" in arch else whole
    return whole, active


def bits(tag):
    """How many bits a size with this name keeps of each number."""
    n = re.search(r"\d+", tag)
    return min(16, int(n[0])) if n else 4


def fit(size, whole, active, pc):
    """How a model of this size runs here: {speed, how}, or None when it does not fit. `speed` is words a second, only a rough guess."""
    card = pc["cards"][0]["memory"] if pc["cards"] else 0
    ram, room = max(0, pc["memory"] - min(6 * GB, pc["memory"] * 0.45)), max(0, card - 1.2 * GB)
    need = size + 1.5 * GB
    if need > room + ram or not room and need > ram:
        return None
    share = active / whole if whole else 1
    on_card = min(1, room / need) if room else 0
    if share < 1 and room:  # the parts that change with each word stay in the main memory, all else goes to the card
        on_card = min(1, 0.25 + on_card)
    work = size * share
    speed = 0.6 / (work * on_card / (250 * GB) + work * (1 - on_card) / (32 * GB) + 0.004)
    return {"speed": round(speed), "how": "fast" if speed >= 20 else "good" if speed >= 9 else "slow"}


def worth(name, whole, active, kept, runs, created, downloads, kind, sees):
    import math
    points = math.log2(max(whole, 0.3)) * (0.8 if active < whole else 1)
    with contextlib.suppress(ValueError, TypeError):  # newer models of the same size are better
        points += (time.mktime(time.strptime(created[:10], "%Y-%m-%d")) - 1735689600) / (86400 * 30 * 9)
    points -= {1: 4, 2: 2, 3: 0.8, 4: 0.3, 5: 0.1}.get(kept, 0)  # what is left out of the numbers costs quality
    points -= 3.5 if runs["speed"] < 6 else 1.2 if runs["speed"] < 12 else 0.3 if runs["speed"] < 20 else 0
    points += min(math.log10(downloads + 1), 7) * 0.15 + (0.25 if sees else 0)
    coder = bool(re.search(r"(?i)coder|codestral|devstral|\bcode\b", name))
    points += (0.8 if coder else 0) if kind == "coding" else (-1 if coder else 0)
    if re.search(r"(?i)\bRP\b|roleplay|writing|story|[-_]ZH\b|pruned|reap", name):
        points -= 1.5
    return points


def header(path):
    """The first facts of a GGUF file: architecture, name, layers, context. Raises ValueError for another kind of file."""
    kinds = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}
    with open(path, "rb") as f:
        def take(form):
            data = f.read(struct.calcsize("<" + form))
            return struct.unpack("<" + form, data)[0]

        def text():
            size = take("Q")
            if size > 1 << 20:
                raise ValueError("not a GGUF model")
            return f.read(size).decode("utf-8", "replace")

        def value(kind):
            if kind == 8:
                return text()
            if kind == 9:
                inner, count = take("I"), take("Q")
                if inner in kinds:
                    f.seek(count * struct.calcsize("<" + kinds[inner]), 1)
                else:
                    for _ in range(count):
                        value(inner)
                return None
            return take(kinds[kind])
        try:
            if f.read(4) != b"GGUF":
                raise ValueError("not a GGUF model")
            take("I"), take("Q")
            out = {}
            for _ in range(min(take("Q"), 400)):
                key = text()
                if key.startswith("tokenizer."):  # long lists; all that matters comes before them
                    break
                out[key] = value(take("I"))
        except (struct.error, KeyError) as e:
            raise ValueError("not a GGUF model") from e
    arch = out.get("general.architecture", "")
    return {"arch": arch, "name": out.get("general.name") or "", "type": out.get("general.type", "model"), "context": out.get(arch + ".context_length") or 0, "experts": out.get(arch + ".expert_count") or 0,
            "width": out.get(arch + ".embedding_length") or 0, "sees": out.get("clip.vision.projection_dim") or 0}


def places():
    """Where other programs keep models."""
    home, local = os.path.expanduser("~"), os.environ.get("LOCALAPPDATA", "")
    out = [STORE, os.path.join(home, ".lmstudio", "models"), os.path.join(home, ".cache", "lm-studio", "models"), os.path.join(home, ".cache", "huggingface", "hub"), os.path.join(home, "jan", "models"),
           os.path.join(os.environ.get("APPDATA", ""), "Jan", "data", "llamacpp", "models"), os.path.join(local, "nomic.ai", "GPT4All"), os.path.join(home, "Downloads")]
    out += [f"{c}:\\models" for c in "CDEFGHIJ" if os.path.isdir(f"{c}:\\models")]
    return list(dict.fromkeys(os.path.normpath(p) for p in out if p and os.path.isdir(p)))


def ollama(base=None):
    """The models of Ollama lie under names that say nothing; its lists tell which file is which."""
    base = base or os.environ.get("OLLAMA_MODELS") or os.path.join(os.path.expanduser("~"), ".ollama", "models")
    for path in glob.glob(os.path.join(base, "manifests", "**", "*"), recursive=True):
        with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
            with open(path, encoding="utf-8") as f:
                layers = {l["mediaType"].rsplit(".", 1)[-1]: os.path.join(base, "blobs", l["digest"].replace(":", "-")) for l in json.load(f)["layers"]}
            if os.path.isfile(layers.get("model", "")):
                yield os.path.basename(os.path.dirname(path)) + ":" + os.path.basename(path), layers["model"], layers.get("projector")


def whole_size(path):
    part = PART.search(path)
    files = [path[:part.start()] + f"-{n:05}-of-{part[2]}.gguf" for n in range(1, int(part[2]) + 1)] if part else [path]
    return sum(os.path.getsize(f) for f in files)  # OSError when a part is missing


def belongs(eye, about):
    """Whether a file for seeing pictures was made for this model. Many models can lie in one folder."""
    with contextlib.suppress(OSError, ValueError):
        sees = header(eye)["sees"]
        return not sees or not about["width"] or sees == about["width"]
    return False


def described(path, name=None, eye=None):
    about = header(path)
    if not about["arch"] or about["arch"] == "clip" or about["type"] not in ("model", None):
        raise ValueError("This file is only a part of a model.")
    if not eye:
        eyes = [f for f in glob.glob(os.path.join(glob.escape(os.path.dirname(path)), "*mmproj*.gguf"))]
        eye = min((f for f in eyes if belongs(f, about)), key=os.path.getsize, default=None)
    size, shown = whole_size(path), name or PART.sub("", os.path.basename(path)).removesuffix(".gguf")
    whole, active = measures(shown + " " + about["name"], size, arch="moe" if about["experts"] else about["arch"])
    normal = not FREE.search(f"{shown} {about['name']} {os.path.basename(os.path.dirname(path))}")
    return {"id": path, "name": shown, "normal": normal, "file": path, "mmproj": eye, "size": size, "arch": about["arch"], "context": about["context"], "whole": whole, "active": active, "here": True}


PASS = {"windows", "$recycle.bin", "system volume information", "node_modules", "winsxs", "__pycache__", ".git", "$windows.~bt", "windows.old"}


def shown(path):
    return PART.sub("", os.path.basename(path)).removesuffix(".gguf")


def painters(extra):
    """The picture models that are here. Onyx draws with FLUX.2 klein, which needs two more files: one that reads the words and one that makes the pixels.
    `extra`: files that a search of all drives came by."""
    files = {os.path.realpath(p): p for p in extra}
    for folder in places():
        for at, inner, held in os.walk(folder):
            inner[:] = [i for i in inner if i.lower() not in PASS]
            for p in (os.path.join(at, n) for n in held if n.lower().endswith((".gguf", ".safetensors"))):
                files.setdefault(os.path.realpath(p), p)
    names, out = {p: os.path.basename(p).lower() for p in files.values()}, []
    for p, n in names.items():
        if not re.search(r"flux[-_.]?2.*klein.*4b.*\.gguf$", n):
            continue
        near = lambda sign: min((q for q, m in names.items() if re.search(sign, m)), key=lambda q: (os.path.dirname(q) != os.path.dirname(p), q), default=None)
        text, pixels = near(r"^qwen3-4b.*\.gguf$"), near(r"flux2[-_]?vae.*\.safetensors$")
        lacks = [w for w, f in (("Qwen3-4B (GGUF)", text), ("flux2-vae.safetensors", pixels)) if not f]
        with contextlib.suppress(OSError):
            out.append({"name": shown(p), "file": p, "size": os.path.getsize(p), "normal": False, "how": "", "why": f"It also needs {' and '.join(lacks)} on this computer." if lacks else None,
                        "files": {"--diffusion-model": p, "--llm": text, "--vae": pixels}})
    return out


def everywhere(seconds=100, extra=None):
    """Every model on every drive of this computer, wherever it lies. The folders near the top come first, and several are read at once."""
    found, seen, end, todo, busy, turn = [], set(), time.monotonic() + seconds, collections.deque(), [0], threading.Condition()
    for c in "CDEFGHIJKLMNOPQRSTUVWXYZ":
        if ctypes.windll.kernel32.GetDriveTypeW(f"{c}:\\") in (2, 3) and os.path.exists(f"{c}:\\"):
            todo.append(f"{c}:\\")

    def read(folder):
        inner, names = [], set()
        with contextlib.suppress(OSError), os.scandir(folder) as entries:  # a folder that may not be read is passed over
            for e in entries:
                low = e.name.lower()
                with contextlib.suppress(OSError):
                    if e.is_dir(follow_symlinks=False):
                        names.add(low)
                        if low not in PASS and not e.stat(follow_symlinks=False).st_file_attributes & 0x400:
                            inner.append(e.path)
                    elif extra is not None and re.search(r"flux[-_.]?2.*klein.*\.gguf$|^qwen3-4b.*\.gguf$|flux2[-_]?vae.*\.safetensors$", low):
                        extra.append(e.path)
                        if low.startswith("qwen3-4b"):
                            found.append((e.path, None, None))
                    elif low.endswith(".gguf") and "mmproj" not in low and e.stat().st_size > 50 << 20:
                        part = PART.search(e.name)
                        if not part or part[1] == "00001":
                            found.append((e.path, None, None))
        if {"manifests", "blobs"} <= names:  # Ollama, also when it was moved to another drive
            found.extend((path, name + " (Ollama)", eye) for name, path, eye in ollama(folder))
        return inner

    def work():
        while time.monotonic() < end:
            with turn:
                while not todo:
                    if not busy[0] or not turn.wait(1) and time.monotonic() > end:
                        turn.notify_all()
                        return
                folder = todo.popleft()
                busy[0] += 1
            inner = read(folder)
            with turn:
                todo.extend(inner)
                busy[0] -= 1
                turn.notify_all()
    workers = [threading.Thread(target=work, daemon=True) for _ in range(12)]
    for w in workers:
        w.start()
    for w in workers:
        w.join()
    out = []
    for path, name, eye in found[:300]:
        real = os.path.realpath(path)
        if real not in seen:
            seen.add(real)
            with contextlib.suppress(OSError, ValueError):
                out.append(described(path, name, eye))
    return out


CHOOSE = """import sys, tkinter, tkinter.filedialog as d
sys.stdout.reconfigure(encoding="utf-8")
w = tkinter.Tk(); w.withdraw(); w.attributes("-topmost", True)
print(d.askopenfilename(parent=w, title="Choose a model", filetypes=[("Models", "*.gguf"), ("All files", "*.*")]))"""


def beside(files):
    """The models that lie next to these, in the same folder or in one beside it. That takes no time."""
    folders = {os.path.dirname(f) for f in files} | {STORE, os.path.join(STORE, "x")}
    out, seen = [], set()
    for path in [p for f in folders for form in ("*.gguf", os.path.join("..", "*", "*.gguf")) for p in glob.iglob(os.path.join(glob.escape(f), form))]:
        path = os.path.normpath(path)
        part = PART.search(path)
        if part and part[1] != "00001" or path in seen or "mmproj" in os.path.basename(path).lower():
            continue
        seen.add(path)
        with contextlib.suppress(OSError, ValueError):
            out.append(described(path))
    return out


def here(more=None):
    """All models that are on this computer already."""
    out, seen = [], set()
    for folder in [more] if more else places():
        for path in glob.iglob(os.path.join(glob.escape(folder), "**", "*.gguf"), recursive=True):
            part, real = PART.search(path), os.path.realpath(path)
            if part and part[1] != "00001" or real in seen or "mmproj" in os.path.basename(path).lower():
                continue
            seen.add(real)
            with contextlib.suppress(OSError, ValueError):
                out.append(described(path))
            if len(out) >= 200:
                return out
    if not more:
        for name, path, eye in ollama():
            with contextlib.suppress(OSError, ValueError):
                out.append(described(path, name + " (Ollama)", eye))
    return out


class Wizard:
    def __init__(self, running=False, again=False):
        """`running`: inside the server of a computer that is set up already. `again`: another model has to be chosen."""
        self.again = again
        self.net, self.net_task = {}, None
        self.session, self.job, self.task, self.known, self.pc, self.trees, self.running = None, None, None, None, None, {}, running

    async def get(self, url):
        if not self.session:
            self.session = aiohttp.ClientSession(headers=AGENT, trust_env=True)
        for turn in range(3):
            try:
                async with self.session.get(url, timeout=aiohttp.ClientTimeout(total=40)) as r:
                    if r.status == 404 or r.status == 401 and url.startswith(HUB):
                        raise RuntimeError("There is no public page with that name.")
                    if r.status < 400:
                        return await r.text()
                    if r.status not in (429, 500, 502, 503, 504) or turn == 2:
                        raise RuntimeError(f"{urllib.parse.urlsplit(url).netloc} said no ({r.status}). Try again in a few minutes.")
            except (aiohttp.ClientError, asyncio.TimeoutError):
                if turn == 2:
                    raise RuntimeError(f"{urllib.parse.urlsplit(url).netloc} cannot be reached. Is this computer online?")
            await asyncio.sleep(2 + 4 * turn)

    async def json(self, url):
        return json.loads(await self.get(url))

    # The engine: llama.cpp, in the build for this graphics card

    async def engine(self):
        """{tag, files, archs}: what to download, and which kinds of models it can run. Its newest release sometimes has no files yet."""
        if not self.known:
            for release in await self.json(GIT + "ggml-org/llama.cpp/releases?per_page=15"):
                files = {a["name"]: a for a in release["assets"]}
                if any("bin-win-cpu-x64" in n for n in files):
                    break
            else:
                raise RuntimeError("The engine for the models could not be found. Try again later.")
            source = await self.get(f"https://raw.githubusercontent.com/ggml-org/llama.cpp/{release['tag_name']}/src/llama-arch.cpp")
            self.known = {"tag": release["tag_name"], "files": files, "archs": set(re.findall(r'\{\s*LLM_ARCH_\w+,\s*"([^"]+)"', source))}
        return self.known

    @staticmethod
    def pick_build(files, pc, prefix, runtime):
        """The files of the best build: for NVIDIA cards with its library, for others Vulkan, or only for the processor."""
        names = sorted(files)
        find = lambda *words: next((n for n in names if n.startswith(prefix) and all(w in n for w in words)), None)
        card = pc["cards"][0] if pc["cards"] else None
        ways = []
        if card and card["nvidia"]:
            main = find("win-cuda-12") or find("win-cuda12") or find("win-cuda")
            library = next((n for n in names if n.startswith(runtime) and "win" in n and "12" in n and "x64" in n), None)
            if main and library:
                ways.append([main, library])
        if card and (vulkan := find("win-vulkan-x64")):
            ways.append([vulkan])
        ways.append([find("win-cpu-x64")])
        return [[files[n] for n in way] for way in ways if all(way)]

    # Finding models

    async def tree(self, repo):
        """The files of a model page: {path: (size, sha256)}."""
        if repo not in self.trees:
            got = await self.json(f"{HUB}/api/models/{urllib.parse.quote(repo)}/tree/main?recursive=true")
            self.trees[repo] = {f["path"]: (f["size"], (f.get("lfs") or {}).get("oid")) for f in got if f["type"] == "file"}
        return self.trees[repo]

    @staticmethod
    def versions(files):
        """The sizes a model comes in: [(tag, [paths], bytes)]. And the smallest file that lets it see pictures."""
        groups, eyes = {}, []
        for path, (size, _) in files.items():
            if not path.lower().endswith(".gguf") or PIECE.search(path):
                continue
            if "mmproj" in path.lower():
                eyes.append((size, path))
            elif tag := QUANT.search(path.removesuffix(".gguf")):
                groups.setdefault((PART.sub("", path).removesuffix(".gguf"), tag[1].upper()), []).append(path)
        out = {}
        for (_, tag), paths in groups.items():
            part, size = PART.search(paths[0]), sum(files[p][0] for p in paths)
            if (not part or len(paths) == int(part[2])) and size > out.get(tag, ("", [], 0))[2]:
                out[tag] = (tag, sorted(paths), size)
        out = [v for v in out.values() if not any(bits(o[0]) <= bits(v[0]) and o[2] > 1.8 * v[2] for o in out.values())]  # small helpers of a model lie beside it under the same kind of name
        return out, min(eyes)[1] if eyes else None

    def rate(self, repo, about, files, pc, kind, free):
        """The best size of one model for this computer, or None."""
        if kind != "image" and 0 < ((about.get("gguf") or {}).get("context_length") or 0) < ROOM:
            return None
        sizes, eye = self.versions(files)
        best, name = None, repo.split("/")[-1]
        for tag, paths, size in sizes:
            if size > free - 8 * GB or size < 100 << 20:
                continue
            kept = bits(tag)
            whole, active = measures(name, size, (about.get("gguf") or {}).get("total") or 0, (about.get("gguf") or {}).get("architecture") or "")
            if SIZE.search(name) and size * 8 / (whole * 1e9) < 0.5 * kept:
                continue  # too small to be the whole model
            if not SIZE.search(name):
                whole = active = size * 8 / kept / 1e9
            runs = fit(size, whole, active, pc)
            if not runs:
                continue
            points = worth(name, whole, active, kept, runs, about.get("createdAt") or "", about.get("downloads") or 0, kind, bool(eye))
            if not best or points > best["points"]:
                shown = re.sub(r"(?i)[-_](i1[-_])?gguf$", "", name)
                best = {"id": f"{repo}:{tag}", "repo": repo, "name": shown, "normal": not FREE.search(name), "tag": tag, "size": size + (files[eye][0] if eye else 0), "paths": paths, "eye": eye, "whole": whole, "active": active,
                        "context": (about.get("gguf") or {}).get("context_length") or 0, "downloads": about.get("downloads") or 0, "made": (about.get("createdAt") or "")[:10], "points": points, **runs}
        return best

    async def search(self, kind, pc, folder=None):
        """The best abliterated models for this computer, best first."""
        known = await self.engine()
        ask = "&".join(["filter=gguf", "direction=-1", "expand[]=gguf", "expand[]=downloads", "expand[]=createdAt", "expand[]=gated"])
        terms = ["abliterated"] + (["abliterated coder"] if kind == "coding" else [])
        lists = await asyncio.gather(*(self.json(f"{HUB}/api/models?search={urllib.parse.quote(t)}&sort={s}&limit={n}&{ask}") for t in terms for s, n in (("downloads", 100), ("trendingScore", 60))))
        free, rough, seen = self.free(folder or STORE), [], set()
        for m in (m for l in lists for m in l):
            arch, name = (m.get("gguf") or {}).get("architecture"), m["id"].split("/")[-1]
            if m["id"] in seen or not FREE.search(name) or m.get("gated") or (m.get("downloads") or 0) < 1000 or arch and arch not in known["archs"] or NOT_CHAT.search(name):
                continue
            seen.add(m["id"])
            if not SIZE.search(name) and not (m.get("gguf") or {}).get("total"):
                continue
            whole, active = measures(name, 0, (m.get("gguf") or {}).get("total") or 0, arch or "")
            guess = whole * 1e9 * 0.55  # about four bits for each number
            runs = fit(guess, whole, active, pc) or fit(guess * 0.75, whole, active, pc)
            if runs:
                rough.append((worth(name, whole, active, 4, runs, m.get("createdAt"), m.get("downloads") or 0, kind, False), m))
        rough.sort(key=lambda r: -r[0])

        async def look(m):
            try:
                return self.rate(m["id"], m, await self.tree(m["id"]), pc, kind, free)
            except RuntimeError:
                return None
        rated = [r for r in await asyncio.gather(*(look(m) for _, m in rough[:24])) if r]
        families = {}
        for r in rated:
            if found := re.search(r"(?i)([a-z]+[\d.]*)-(\d+(?:\.\d+)?b)", r["name"].replace("_", "-")):
                families.setdefault(found[0].lower(), []).append(r)
        for group in families.values():  # one that is much smaller than its relatives had parts taken out, whatever its label says
            for r in group:
                share = r["size"] / max(o["size"] for o in group if bits(o["tag"]) <= bits(r["tag"]))
                if share < 0.7:
                    r["points"] -= 6 * (1 - share)
        rated.sort(key=lambda r: -r["points"])
        out, same = [], set()
        for r in rated:  # the same model is often there from several people
            base = re.sub(r"(?i)^huihui-|abliterated|uncensored|heretic|gguf|i1|ud|gsq|rco|chips|mtp|unsloth|v\d|[-_.]", "", QUANT.sub("", r["name"])).lower()
            if base not in same:
                same.add(base)
                out.append(r)
        if not out:
            raise RuntimeError("No model fits into the memory of this computer." if rough or seen else "The search found nothing. Try again later.")
        quick = next((r for r in out[1:] if r["speed"] >= 1.5 * out[0]["speed"]), None)
        return list({r["id"]: r for r in [*out[:3], *([quick] if quick else out[3:4])]}.values())

    async def given(self, words, kind, pc, folder=None):
        """A model the person names: a file or folder on this computer, or a page or name on Hugging Face (with :Q4_K_M for one size)."""
        words = words.strip().strip('"')
        if os.path.exists(words):
            archs = await self.archs()
            try:
                found = [described(words)] if os.path.isfile(words) else await asyncio.to_thread(here, words)
            except (ValueError, KeyError, IndexError):
                raise RuntimeError("That file is not a whole GGUF model. Choose the file of the model itself, not a part of it.")
            if not found:
                raise RuntimeError("There is no GGUF model in that folder.")
            return [self.checked(m, pc, archs) for m in found]
        if re.match(r"(?i)[a-z]:[\\/]|\\\\", words):
            raise RuntimeError("That file is not on this computer.")
        link = re.fullmatch(r"(?:https?://(?:www\.)?(?:huggingface\.co|hf\.co)/)?([\w.-]+/[\w.-]+?)(?:/(?:tree|blob|resolve)/[\w.-]+(?:/(.+?))?)?(?:\?.*)?(?::([\w-]+))?/?", words)
        if not link:
            raise RuntimeError("Give the address of a model on huggingface.co, its name such as owner/model, or a file on this computer.")
        known = await self.engine()
        about, files = await asyncio.gather(self.json(f"{HUB}/api/models/{link[1]}?expand[]=gguf&expand[]=downloads&expand[]=createdAt&expand[]=gated"), self.tree(link[1]))
        if about.get("gated"):
            raise RuntimeError("That model needs an account on Hugging Face. Download it there, then choose the file here.")
        sizes, _ = self.versions(files)
        if not sizes:
            raise RuntimeError("That page has no GGUF file. Look for one with GGUF in its name; many models have one.")
        arch = (about.get("gguf") or {}).get("architecture")
        if arch and arch not in known["archs"]:
            raise RuntimeError(f"The engine cannot run this kind of model ({arch}) yet.")
        if link[2] or link[3]:
            want = (link[2] or link[3]).lower()
            keep = {p for tag, paths, _ in sizes if tag.lower() == want or any(want in p.lower() for p in paths) for p in paths}
            files = {p: f for p, f in files.items() if p in keep or "mmproj" in p.lower()}
        best = self.rate(link[1], about, files, pc, kind, self.free(folder or STORE))
        if not best:
            raise RuntimeError("That model does not fit into the memory or onto the drive of this computer.")
        return [best]

    async def archs(self):
        """The kinds of models that the engine can run. None when that cannot be looked up now: a model on this computer needs no internet."""
        try:
            return (await self.engine())["archs"]
        except RuntimeError:
            return None

    @staticmethod
    def checked(m, pc, archs):
        runs = fit(m["size"], m["whole"], m["active"], pc)
        why = f"The engine cannot run this kind of model ({m['arch']})." if archs and m["arch"] not in archs else None if runs else "Too large for the memory of this computer."
        return {**m, **(runs or {"speed": 0, "how": "no"}), "why": why}

    async def mine(self, pc, everything=False, extra=None):
        archs, found = await asyncio.gather(self.archs(), asyncio.to_thread(*((everywhere, 100, extra) if everything else (here,))))
        return self.usable(found, pc, archs)

    def usable(self, found, pc, archs=None):
        return sorted((self.checked(m, pc, archs) for m in found if m["arch"] and not re.match(r"flux|sd\d|sdxl|wan|qwen_image|t5|lumina|hidream|ltx|clip|bert|.*(?:bert|embed)", m["arch"])), key=lambda m: (bool(m["why"]), m["normal"], -m["size"]))

    @staticmethod
    def images(pc):
        """What can draw on this computer, best first."""
        card = pc["cards"][0]["memory"] if pc["cards"] else 0
        out = [{"id": f"image:{q}", "name": name, "tag": q, "size": int(need * GB * 1.15) + 3 * GB, "how": "fast" if card >= need * GB * 1.3 else "good" if card >= 3.5 * GB else "slow", "made": ""}
               for name, q, _, need in IMAGE if card >= need * GB * 0.95 or q == "Q4_K_M" and pc["memory"] >= 12 * GB]
        return out[:3]

    @staticmethod
    def free(folder):
        while folder and not os.path.isdir(folder):
            folder = os.path.dirname(folder)
        return shutil.disk_usage(folder or "C:\\").free

    # Getting everything

    def state(self):
        j = self.job
        if not j:  # chosen and downloaded before, by a setup that did not get to its end
            return {"stage": "none"} if self.running or self.again or not load().get("kinds") else {"stage": "done", "what": "Everything is there", "done": 1, "total": 1}
        now = time.monotonic()
        j["seen"] = [s for s in j["seen"] if s[0] > now - 12] + [(now, j["done"])]
        (t0, d0), (t1, d1) = j["seen"][0], j["seen"][-1]
        rate = (d1 - d0) / (t1 - t0) if t1 - t0 > 1 else 0
        return {"stage": j["stage"], "what": j["what"], "done": j["done"], "total": j["total"], "rate": int(rate), "left": int((j["total"] - j["done"]) / rate) if rate > 1000 else None, "problem": j["problem"]}

    def busy(self):
        return any(t and not t.done() for t in (self.task, self.net_task))

    def start(self, chosen, folder, pc):
        """`chosen` is {kind: a model from the lists}. Runs on its own; `state` tells how far it is."""
        if self.task and not self.task.done():
            raise RuntimeError("It is downloading already.")
        folder = os.path.abspath(folder or STORE)
        self.job = {"stage": "getting", "what": "Looking at what is needed", "done": 0, "total": 0, "problem": None, "seen": []}
        self.task = asyncio.create_task(self.run(chosen, folder, pc))

    def stop(self):
        if self.task:
            self.task.cancel()
        with contextlib.suppress(OSError):
            os.remove(CHOSEN)

    async def run(self, chosen, folder, pc):
        j = self.job
        try:
            await self.everything(chosen, folder, pc)
            with contextlib.suppress(OSError):
                os.remove(CHOSEN)
            j.update(stage="done", what="Everything is there")
        except asyncio.CancelledError:
            j.update(stage="stopped", what="Stopped. What was downloaded is kept.")
        except (RuntimeError, OSError, ValueError, KeyError, zipfile.BadZipFile) as e:
            print("setup:", type(e).__name__, e, flush=True)
            j.update(stage="failed", problem=str(e) or type(e).__name__)

    async def everything(self, chosen, folder, pc):
        j, wanted, result = self.job, [], {}  # wanted: (address, where it goes, size, sha256, words)
        for kind, m in chosen.items():
            if kind == "image":
                if m.get("id", "").startswith("image:"):
                    files, result[kind] = await self.image_files(m["id"].split(":")[1], folder)
                    wanted += files
                continue
            if m.get("here"):
                m = described(m["file"], m.get("name"), m.get("mmproj"))  # looked at again: only a path comes from the page
                result[kind] = {k: m[k] for k in ("name", "file", "mmproj", "size", "context", "whole", "active")}
                continue
            files = await self.tree(m["repo"])
            place = os.path.join(folder, re.sub(r"[^\w.-]", "_", m["repo"].split("/")[-1]))
            for path in [*m["paths"], *([m["eye"]] if m.get("eye") else [])]:
                size, proof = files[path]
                to = os.path.join(place, os.path.basename(path))
                if to not in [w[1] for w in wanted]:
                    wanted.append((f"{HUB}/{m['repo']}/resolve/main/{urllib.parse.quote(path)}", to, size, proof, m["name"]))
            result[kind] = {"name": f"{m['name']} {m['tag']}", "file": os.path.join(place, os.path.basename(m["paths"][0])), "mmproj": os.path.join(place, os.path.basename(m["eye"])) if m.get("eye") else None,
                            "size": m["size"], "context": m["context"], "whole": m["whole"], "active": m["active"]}
        engines = []
        if set(result) & {"chat", "coding"} and not self.engine_path():
            engines.append((self.pick_build((await self.engine())["files"], pc, "llama-", "cudart-llama"), os.path.join(ROOT, "engines", "llama"), "llama-server.exe", "The engine for chats"))
        if "image" in result and not os.path.exists(os.path.join(ROOT, "sd-cuda", "sd-cli.exe")):
            release = await self.json(GIT + "leejet/stable-diffusion.cpp/releases/latest")
            engines.append((self.pick_build({a["name"]: a for a in release["assets"]}, pc, "sd-", "cudart-sd"), os.path.join(ROOT, "sd-cuda"), "sd-cli.exe", "The engine for pictures"))
        wanted = [w for w in wanted if not (os.path.exists(w[1]) and os.path.getsize(w[1]) == w[2])]
        j["total"] = sum(w[2] for w in wanted) + sum(a["size"] for ways, *_ in engines for a in ways[0])
        if sum(w[2] for w in wanted) > self.free(folder) - 4 * GB:
            raise RuntimeError("There is not enough free space on that drive. Choose smaller models or another folder.")
        for ways, place, program, words in engines:
            await self.unpack(ways, place, program, words)
        for address, to, size, proof, words in wanted:
            j["what"] = words
            await self.fetch(address, to, size, proof)
        for kind in set(result) & {"chat", "coding"}:  # not every page names its files clearly: a part of a model is noticed here and not when Onyx starts
            try:
                await asyncio.to_thread(described, result[kind]["file"])
            except ValueError:
                raise RuntimeError(f"{result[kind]['name']} is not a whole model. Choose another one.")
        j["what"] = "Writing it down"
        await asyncio.to_thread(self.write, result, pc)

    async def image_files(self, quant, folder):
        """FLUX.2 klein needs three files: the picture model, one that reads the words, and one that turns the result into pixels."""
        text = next(t for _, q, t, _ in IMAGE if q == quant)
        place, wanted, config = os.path.join(folder, "flux2-klein-4b"), [], {}
        for flag, repo, fits in (("--diffusion-model", FLUX, lambda p: p.lower().endswith(f"-{quant.lower()}.gguf")), ("--llm", TEXT, lambda p: p.lower().endswith(f"-{text.lower()}.gguf")),
                                 ("--vae", VAE, lambda p: p.lower().endswith("flux2-vae.safetensors"))):
            files = await self.tree(repo)
            path = next((p for p in files if fits(p)), None)
            if not path:
                raise RuntimeError("The picture model is not where it should be. Set up without pictures, or try again later.")
            config[flag] = os.path.join(place, os.path.basename(path))
            wanted.append((f"{HUB}/{repo}/resolve/main/{urllib.parse.quote(path)}", config[flag], *files[path], "The picture model"))
        return wanted, {"name": "FLUX.2 klein 4B", "files": config}

    async def fetch(self, address, to, size, proof):
        """Only keeps a file whose content is what its page says. One that arrives damaged is fetched once more."""
        base = self.job["done"]
        for turn in range(2):
            if await self.get_file(address, to, size, proof):
                return
            self.job["done"] = base
        raise RuntimeError(f"{os.path.basename(to)} arrived damaged twice. Something changes it on its way, often a virus scanner or a proxy. Try again, or choose another model.")

    async def get_file(self, address, to, size, proof):
        """Goes on where an earlier try ended. False when the content is not right."""
        j, part = self.job, to + ".part"
        os.makedirs(os.path.dirname(to), exist_ok=True)
        base, tries = j["done"], 0
        while True:
            have = os.path.getsize(part) if os.path.exists(part) else 0
            if have > size:
                os.remove(part)
                have = 0
            j["done"] = base + have
            if have == size:
                break
            try:
                async with self.session.get(address, headers={"Range": f"bytes={have}-"} if have else {}, timeout=aiohttp.ClientTimeout(total=None, sock_connect=30, sock_read=60)) as r:
                    if r.status not in (200, 206):
                        raise RuntimeError(f"The download was refused ({r.status}).")
                    if r.status == 200 and have:
                        have, j["done"] = 0, base
                    with open(part, "ab" if have else "wb") as f:
                        async for piece in r.content.iter_chunked(1 << 20):
                            await asyncio.to_thread(f.write, piece)
                            j["done"] += len(piece)
                            tries = 0
            except (aiohttp.ClientError, asyncio.TimeoutError):
                tries += 1
                if tries > 6:
                    raise RuntimeError("The connection keeps breaking. Press Try again; it goes on where it stopped.")
                await asyncio.sleep(min(30, 2 ** tries))
        if proof:
            what, j["what"] = j["what"], "Checking that the file is whole. That takes minutes when it is large"
            right = await asyncio.to_thread(digest, part) == proof
            j["what"] = what
            if not right:
                print("setup: damaged", os.path.basename(to), flush=True)
                os.remove(part)
                return False
        for turn in range(60):  # a virus scanner may still be reading a file that has just arrived
            try:
                os.replace(part, to)
                return True
            except PermissionError:
                if turn == 59:
                    raise RuntimeError(f"Another program keeps {os.path.basename(to)} open, often a virus scanner. Try again in a few minutes: it is downloaded already.")
                await asyncio.sleep(2)

    async def unpack(self, ways, place, program, words):
        """Tries the best build first and takes the next one when it does not run on this computer."""
        for n, way in enumerate(ways):
            self.job["what"], new = words, place + ".new"
            shutil.rmtree(new, ignore_errors=True)
            if n:
                self.job["total"] += sum(a["size"] for a in way)
            for a in way:
                file = os.path.join(place + ".zip", a["name"])
                await self.fetch(a["browser_download_url"], file, a["size"], (a.get("digest") or "").removeprefix("sha256:") or None)
                await asyncio.to_thread(self.unzip, file, new)
            shutil.rmtree(place + ".zip", ignore_errors=True)
            found = next(iter(glob.glob(os.path.join(glob.escape(new), "**", program), recursive=True)), None)
            if found and await asyncio.to_thread(self.runs, found):
                if os.path.isdir(place):
                    os.replace(place, f"{place}.old-{int(time.time())}")
                os.replace(os.path.dirname(found), place)
                shutil.rmtree(new, ignore_errors=True)
                return
        raise RuntimeError(f"{words} does not run on this computer.")

    @staticmethod
    def unzip(file, to):
        with zipfile.ZipFile(file) as z:
            for name in z.namelist():  # extractall keeps files inside `to` by itself; this refuses a file that tries
                if os.path.isabs(name) or ".." in name.replace("\\", "/").split("/"):
                    raise RuntimeError("The download holds a file that is not allowed.")
            z.extractall(to)
        inner = [e for e in os.listdir(to)]
        if len(inner) == 1 and os.path.isdir(os.path.join(to, inner[0])):  # some have one folder around everything
            for e in os.listdir(os.path.join(to, inner[0])):
                shutil.move(os.path.join(to, inner[0], e), to)

    @staticmethod
    def runs(program):
        try:
            return subprocess.run([program, "--version" if "llama" in program else "--help"], capture_output=True, timeout=60, creationflags=QUIET, cwd=os.path.dirname(program)).returncode in (0, 1)
        except (OSError, subprocess.SubprocessError):
            return False

    @staticmethod
    def engine_path():
        path = os.path.join(ROOT, "engines", "llama", "llama-server.exe")
        return path if os.path.exists(path) else None

    # Writing it down

    def write(self, result, pc):
        config = load()
        if os.path.exists(CONFIG):
            shutil.copyfile(CONFIG, CONFIG + ".before")
        models = config.setdefault("models", {})
        for kind in ("chat", "coding"):
            if m := result.get(kind):
                context = self.context(m, pc)
                models[kind] = {**m, "context": context, "match": os.path.basename(m["file"]), "launcher": self.launcher(kind, m, context)}
        if one := result.get("image"):
            config["image"] = one
        if "chat" in result or "coding" in result:
            # with one model, both kinds of chat use it; changing between them then takes no time
            one, byhand = models.get("coding") or models.get("chat"), os.path.join(ROOT, "server.cmd")
            for kind in ("chat", "coding"):
                if kind not in models:
                    models[kind] = {"name": "As it was", "launcher": byhand, "match": "", "context": profile.context()} if os.path.exists(byhand) else \
                        {**one, "launcher": self.launcher(kind, one, one["context"])}
            config["context"] = min(m["context"] for m in models.values() if m.get("context"))
            config["name"] = one["name"]
            profile.write(config, ROOT)
            if self.running or self.again:
                config["fresh"] = True  # switch.py goes back to the one before when it does not start
        config.pop("notice", None)
        config["kinds"] = sorted(set(config.get("kinds", [])) | set(result))
        save(config)

    # What the page asks

    def routes(self, folder):
        from aiohttp import web

        def file(name):
            async def serve(_):
                return web.FileResponse(os.path.join(folder, "setup", name))
            return serve

        async def ask(request):
            try:
                return web.json_response(await self.answer(await request.json()))
            except (RuntimeError, OSError, ValueError) as e:
                return web.json_response({"error": str(e) or "That did not work."}, status=400)
        return [web.get("/setup", file("setup.html")), web.get("/setup/setup.js", file("setup.js")), web.get("/setup/setup.css", file("setup.css")), web.post("/setup/ask", ask)]

    async def answer(self, msg):
        do, kind = msg.get("do"), msg.get("kind") if msg.get("kind") in KINDS else "chat"
        if not self.pc or do == "computer":
            self.pc = await asyncio.to_thread(computer)
        pc, folder = self.pc, str(msg.get("folder") or "") or None
        if folder and not (os.path.isabs(folder) and os.path.exists(os.path.splitdrive(folder)[0] + "\\")):
            raise RuntimeError("Give a whole folder path on this computer, such as D:\\models.")
        if do == "computer":
            config = load()
            return {**pc, "running": self.running, "now": {k: m["name"] for k, m in (config.get("models") or {}).items()}, "file": ((config.get("models") or {}).get("chat") or {}).get("file"), "notice": config.get("notice"), "back": self.running and os.path.exists(CONFIG), "job": self.state(), "unfinished": None if self.running else unfinished(), "again": self.again,
                    "pictures": await asyncio.to_thread(self.pictures)}
        if do == "find":
            return {"models": self.images(pc) if kind == "image" else await self.search(kind, pc, folder)}
        if do == "mine":
            return {"models": await self.mine(pc, msg.get("everywhere") is True)}
        if do == "choose":  # Windows' own window for choosing a file, on this computer
            program = os.path.join(os.path.dirname(sys.executable), "python.exe")
            asked = await asyncio.to_thread(subprocess.run, [program, "-c", CHOOSE], capture_output=True, text=True, encoding="utf-8", creationflags=QUIET)
            if asked.returncode:
                raise RuntimeError("The window for choosing a file did not open. Type the place of the file instead.")
            return {"models": await self.given(asked.stdout.strip(), kind, pc) if asked.stdout.strip() else []}
        if do == "given":
            return {"models": await self.given(str(msg.get("words", ""))[:500], kind, pc, folder)}
        if do == "start":
            picked = msg.get("chosen")
            if not isinstance(picked, dict) or not picked or set(picked) - set(KINDS) or not all(isinstance(m, dict) for m in picked.values()):
                raise RuntimeError("Choose a model first.")
            ready = await self.trusted(picked, pc, folder)
            self.start(ready, folder, pc)
            if not self.running:
                with open(CHOSEN, "w", encoding="utf-8") as f:
                    json.dump({"chosen": picked, "folder": folder}, f)
        elif do == "stop":
            self.stop()
        elif do == "back" and self.running:
            await asyncio.to_thread(self.back)
        elif do == "network":
            if msg.get("open") and not self.running and not (self.net_task and not self.net_task.done()):
                self.net = {"busy": "Looking for Tailscale"}
                self.net_task = asyncio.create_task(asyncio.to_thread(self.connect))
            return self.net if self.net.get("busy") or self.net.get("problem") and not msg.get("again") else await asyncio.to_thread(network)
        elif do == "startup":
            await asyncio.to_thread(startup, bool(msg.get("on")))
        return self.state()

    def connect(self):
        """Tailscale from nothing to an address. The person says yes to Windows, signs in, and allows the address; the rest happens here."""
        try:
            tailscale(lambda words: self.net.update(busy=words))
            self.net = {}
        except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as e:
            self.net = {**network(), "problem": str(e) or "That did not work."}

    async def trusted(self, picked, pc, folder):
        """Only names come from the page; sizes, files and proofs are looked up again."""
        out = {}
        for kind, m in picked.items():
            if m.get("here"):
                out[kind] = {"here": True, "file": str(m.get("file", "")), "name": str(m.get("name", ""))[:120], "mmproj": m.get("mmproj") if os.path.isfile(str(m.get("mmproj") or "")) else None}
            elif kind == "image":
                if m.get("id") not in [i["id"] for i in self.images(pc)]:
                    raise RuntimeError("That picture model is not in the list.")
                out[kind] = {"id": m["id"]}
            else:
                out[kind] = (await self.given(str(m.get("id", "")), kind, pc, folder))[0]
        return out

    @staticmethod
    def pictures():
        """Whether pictures are set up already."""
        with contextlib.suppress(Exception):
            import images
            return images.ready()
        return False

    @staticmethod
    def back():
        """To the setup before the last one."""
        if os.path.exists(CONFIG + ".before"):
            os.replace(CONFIG + ".before", CONFIG)
            for kind, m in (load().get("models") or {}).items():  # the files that start them hold the newer model
                if m.get("file"):
                    Wizard.launcher(kind, m, m["context"])
        elif os.path.exists(CONFIG):
            os.replace(CONFIG, CONFIG + ".undone")
        profile.back()

    @staticmethod
    def context(m, pc):
        """How much of a chat the model can keep in mind. More needs more memory."""
        left = pc["memory"] + (pc["cards"][0]["memory"] if pc["cards"] else 0) - m["size"] - 7 * GB
        # the model keeps its memory of the chat in 8 bits instead of 16 (switch.py), which holds twice as much in the same room
        most = 262144 if left > 14 * GB else 131072 if left > 6 * GB else 2 * ROOM
        return min(most, m["context"] or most)

    @staticmethod
    def set_context(size):
        """Gives every model the chat memory of this size at once, in the files that start it and in Codex's profile. Takes effect when the model starts again."""
        config = load()
        for kind, m in (config.get("models") or {}).items():
            if m.get("file"):
                m["context"] = size
                Wizard.launcher(kind, m, size)
        config["context"] = min(m["context"] for m in config["models"].values() if m.get("context"))
        profile.write(config, ROOT)
        save(config)
        return config["context"]

    @staticmethod
    def launcher(kind, m, context):
        """A small file that starts the model. The engine itself decides what goes onto the graphics card."""
        path, quoted = os.path.join(ROOT, f"model-{kind}.cmd"), lambda t: '"' + t.replace("%", "%%") + '"'
        eye = f" --mmproj {quoted(m['mmproj'])}" if m.get("mmproj") else ""
        fast = "" if cards() else f" -tb {os.cpu_count() or 4}"  # reading a long text uses every core when there is no graphics card
        lines = ["@echo off", f"title Onyx model - close this window to stop it", "chcp 65001 >nul", "rem Written by the setup of Onyx.",
                 f"{quoted(Wizard.engine_path() or os.path.join(ROOT, 'engines', 'llama', 'llama-server.exe'))} -m {quoted(m['file'])}{eye} --alias local-model --host 127.0.0.1 --port 8081"
                 f" -c {context} -np 1{fast} %ONYX_TRY% --jinja --log-file {quoted(os.path.join(ROOT, 'model.log'))}", ""]
        with open(path, "w", encoding="utf-8", newline="\r\n") as f:
            f.write("\n".join(lines))
        return path


def unfinished():
    """What the last setup was downloading when it was cut off."""
    try:
        with open(CHOSEN, encoding="utf-8") as f:
            last = json.load(f)
        return last if isinstance(last["chosen"], dict) and last["chosen"] else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


# Tailscale: a private network between the person's own devices. Onyx is never open to the internet.

SIGN_IN = re.compile(r"https://login\.tailscale\.com/[\w./?=&%-]+")


def tool():
    path = shutil.which("tailscale") or os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "Tailscale", "tailscale.exe")
    return path if os.path.exists(path) else None


def told(program):
    try:
        return json.loads(subprocess.run([program, "status", "--json"], capture_output=True, text=True, encoding="utf-8", timeout=20, creationflags=QUIET).stdout or "{}")
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def network():
    """Whether Tailscale is here, and the address under which the person's other devices reach Onyx."""
    program = tool()
    if not program:
        return {"here": False}
    said = told(program)
    name = ((said.get("Self") or {}).get("DNSName") or "").rstrip(".")
    if said.get("BackendState") != "Running" or not name:
        return {"here": True, "signedIn": False}
    return {"here": True, "signedIn": True, "open": name in load().get("hosts", []), "address": "https://" + name}


def asks(command, minutes, done=lambda: False):
    """Runs a command of Tailscale that may wait for the person, and shows them the page that it names."""
    p = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace", creationflags=QUIET)
    lines, shown, end = [], set(), time.monotonic() + minutes * 60
    reader = threading.Thread(target=lambda: lines.extend(iter(p.stdout.readline, "")), daemon=True)
    reader.start()
    try:
        while p.poll() is None and not done():
            for page in set(SIGN_IN.findall("".join(lines))) - shown:
                shown.add(page)
                webbrowser.open(page)
            if time.monotonic() > end:
                raise RuntimeError("Tailscale waited too long for you. Press the button to try again.")
            time.sleep(.5)
    finally:
        if p.poll() is None:
            p.kill()
    reader.join(3)
    if p.returncode and not done():
        raise RuntimeError("".join(lines).strip()[-300:] or "Tailscale said no.")


def tailscale(tell):
    if not tool():
        winget = shutil.which("winget")
        if not winget:
            raise RuntimeError("This computer cannot install it by itself. Get it from tailscale.com/download, then press the button again.")
        tell("Installing Tailscale. Say yes when Windows asks.")
        subprocess.run([winget, "install", "--id", "Tailscale.Tailscale", "--exact", "--source", "winget", "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity"],
                       stdin=subprocess.DEVNULL, capture_output=True, timeout=900, creationflags=QUIET)
        if not tool():
            raise RuntimeError("Tailscale was not installed. Press the button to try again, or get it from tailscale.com/download.")
    program = tool()
    tell("Waiting for Tailscale")
    for _ in range(30):  # right after the installation its service is not there yet
        if told(program).get("BackendState") not in (None, "", "NoState", "Starting"):
            break
        time.sleep(1)
    if not network().get("signedIn"):
        tell("Sign in to Tailscale on the page that opened in your browser")
        asks([program, "up"], 10, lambda: network().get("signedIn"))
        for _ in range(20):
            if network().get("signedIn"):
                break
            time.sleep(1)
    tell("Opening the private address. If Tailscale shows a page, allow it there")
    asks([program, "serve", "--bg", "8787"], 10)
    now = network()
    if not now.get("signedIn"):
        raise RuntimeError("Tailscale is not signed in yet. Press the button to try again.")
    config = load()
    config["hosts"] = sorted({*config.get("hosts", []), now["address"].removeprefix("https://")})
    save(config)


def startup(on):
    """Whether Onyx starts when the person signs in to Windows."""
    script = """$p = Join-Path ([Environment]::GetFolderPath('Startup')) 'Onyx.lnk'
if ($env:ONYX_ON -eq '1') { $s = (New-Object -ComObject WScript.Shell).CreateShortcut($p); $s.TargetPath = $env:ONYX_PROGRAM; $s.Arguments = '"' + $env:ONYX_FILE + '" --start'; $s.WorkingDirectory = Split-Path $env:ONYX_FILE; $s.Save() }
elseif (Test-Path $p) { Remove-Item $p }"""
    subprocess.run(["powershell", "-NoProfile", "-Command", script], check=False, timeout=30, creationflags=QUIET,
                   env={**os.environ, "ONYX_ON": "1" if on else "0", "ONYX_PROGRAM": os.path.join(ROOT, "tools-venv", "Scripts", "pythonw.exe"), "ONYX_FILE": os.path.join(ROOT, "switch.py")})


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while piece := f.read(1 << 22):
            h.update(piece)
    return h.hexdigest()
