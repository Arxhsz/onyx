"""New versions of Onyx: asks the public page on GitHub now and then, and installs one when the person says so. Only for an Onyx that the installer put
here: version.txt says which one it is."""
import asyncio, hashlib, os, re, shutil, subprocess, tempfile, time, zipfile
import aiohttp

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PAGE, FILE = "https://api.github.com/repositories/1517484369/releases/latest", "Onyx-Windows.zip"
AGENT = {"User-Agent": "onyx"}
state = {"looked": 0.0, "new": None, "share": None, "problem": None}


def here():
    try:
        with open(os.path.join(ROOT, "version.txt"), encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return None


def number(version):
    found = re.fullmatch(r"v?(\d+)\.(\d+)\.(\d+)", str(version).strip())
    return tuple(map(int, found.groups())) if found else None


def newer(said, than):
    """The release in GitHub's answer, when it is newer and says what its file must be."""
    there, mine = number(said.get("tag_name")), number(than)
    if not there or not mine or there <= mine or said.get("draft") or said.get("prerelease"):
        return None
    file = next((a for a in said.get("assets", []) if a["name"] == FILE), None)
    proof = re.fullmatch(r"sha256:([0-9a-f]{64})", (file or {}).get("digest") or "")
    if not proof or not file["browser_download_url"].startswith("https://github.com/"):
        return None
    return {"version": ".".join(map(str, there)), "address": file["browser_download_url"], "size": file["size"], "proof": proof[1]}


async def look(now=False):
    if here() and (now or time.time() - state["looked"] > 6 * 3600):
        state["looked"] = time.time()
        try:
            async with aiohttp.ClientSession(headers=AGENT, trust_env=True) as web, web.get(PAGE, timeout=aiohttp.ClientTimeout(total=20)) as r:
                if r.status == 200:
                    state["new"] = newer(await r.json(), here())
        except (aiohttp.ClientError, asyncio.TimeoutError, ValueError):
            pass  # the next look is soon enough
    return {"here": here(), "new": state["new"] and state["new"]["version"], "share": state["share"], "problem": state["problem"]}


async def fetch(release, to):
    total, have = hashlib.sha256(), 0
    async with aiohttp.ClientSession(headers=AGENT, trust_env=True) as web, web.get(release["address"], timeout=aiohttp.ClientTimeout(total=3600, sock_read=60)) as r:
        if r.status != 200:
            raise RuntimeError("GitHub does not answer. Try again later.")
        with open(to, "wb") as f:
            async for piece in r.content.iter_chunked(1 << 16):
                have += len(piece)
                if have > release["size"]:
                    break
                total.update(piece)
                f.write(piece)
                state["share"] = min(0.99, have / max(1, release["size"]))
    if have != release["size"] or total.hexdigest() != release["proof"]:
        raise RuntimeError("The download arrived damaged and was thrown away. Try again.")


def unpack(file, to):
    with zipfile.ZipFile(file) as z:
        z.extractall(to)  # keeps every file inside `to`
    if not os.path.isfile(os.path.join(to, "window.ps1")):
        raise RuntimeError("The download is not complete. Try again.")


async def install(ready):
    """Downloads, checks and unpacks it, opens the installer's window on the PC, and then calls `ready`, which lets Onyx end when its chats are done."""
    release = state["new"]
    if not release or state["share"] is not None:
        return
    state.update(share=0.0, problem=None)
    folder = os.path.join(tempfile.gettempdir(), "onyx-" + release["version"])
    try:
        await asyncio.to_thread(shutil.rmtree, folder, True)
        os.makedirs(folder)
        file = os.path.join(folder, FILE)
        await fetch(release, file)
        await asyncio.to_thread(unpack, file, folder)
        os.remove(file)
        subprocess.Popen(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", os.path.join(folder, "window.ps1"), "-Update"], cwd=folder, creationflags=subprocess.CREATE_NEW_CONSOLE)
        state["share"] = 1.0
        ready()
    except (aiohttp.ClientError, asyncio.TimeoutError, OSError, RuntimeError, zipfile.BadZipFile) as e:
        state.update(share=None, problem=str(e) or "The download did not work. Try again.")
