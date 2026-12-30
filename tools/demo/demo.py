"""Onyx with made-up chats and no model, for trying the apps, testing them and taking pictures.

    pip install aiohttp && python tools/demo/demo.py [port]        the passcode is demo-pass"""
import asyncio, json, os, sys, time
from aiohttp import web, WSMsgType

HERE = os.path.dirname(os.path.abspath(__file__))
PAGE = os.environ.get("ONYX_PAGE") or os.path.join(HERE, "..", "..", "server", "phone")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8787
NOW = int(time.time())
WORK = "C:\\Demo"
TOKEN = "demo-session"


def said(n, words, answer, *between):
    items = [{"type": "userMessage", "id": f"u{n}", "content": [{"type": "text", "text": words}]}, *between,
             {"type": "agentMessage", "id": f"a{n}", "text": answer}]
    return {"id": f"turn{n}", "items": items, "status": "completed", "startedAt": NOW - 900, "completedAt": NOW - 880, "durationMs": 20000}


def sent(n, words, answer, *pictures):
    turn = said(n, words, answer)
    turn["items"][0]["content"] += [{"type": "localImage", "media": p, "width": 1500, "height": 1000} for p in pictures]
    return turn


def ran(n, command, out):
    return {"type": "commandExecution", "id": f"c{n}", "command": command, "cwd": WORK, "status": "completed", "exitCode": 0, "aggregatedOutput": out, "durationMs": 900, "commandActions": []}


SITE = """The page is ready. It has three parts:

1. **Opening times**, which change by themselves in winter
2. **The tea list**, with prices from `teas.json`
3. **A map** that loads only when somebody asks for it

```js
const open = hours[new Date().getDay()];
title.textContent = open ? `Open until ${open.end}` : 'Closed today';
```

I opened it in the browser at phone and desktop size, and both look right."""
CHATS = {
    "tea": ["Tea shop website", 60, "coding", [said(1, "Build a small website for a tea shop. Fast and simple, please.", SITE, ran(1, "npm test", "12 passed"))]],
    "lighthouse": ["Lighthouses on the coast", 3400, "chat", [sent(8, "Which of my three pictures is the best for a poster?", "**The second one.** The stripes stand out against the hills, and the empty sky leaves room for a title.", "evening", "morning", "night"), said(2, "Why do lighthouses have different patterns?", "So that a ship can tell **which** lighthouse it sees.\n\n- By day, the stripes and colours tell them apart\n- By night, each has its own rhythm of flashes\n\nSailors look the rhythm up on their chart and know where they are.")]],
    "trip": ["Three days in Lisbon", 8000, "chat", [said(3, "Plan three days in Lisbon without a car.", "| Day | Morning | Afternoon |\n|---|---|---|\n| 1 | Alfama on foot | Castle and the river |\n| 2 | Tram 28 | Belém |\n| 3 | Train to Sintra | Back for dinner |")]],
    "bread": ["Sourdough timing", 90000, "chat", [said(4, "When do I start the dough for bread at noon?", "Start it **the evening before**, at about eight.")]],
    "sort": ["Faster sorting in Rust", 100000, "coding", [said(5, "Make this sort faster.", "It now takes 40 ms instead of 310 ms.")]],
}
phones, tasks = set(), {}


def head(id):
    name, ago, _, turns = CHATS[id]
    first = turns[0]["items"][0]["content"][0]["text"] if turns else ""
    return {"id": id, "name": name, "preview": first, "cwd": WORK, "createdAt": NOW - ago, "updatedAt": NOW - ago,
            "status": {"type": "active" if id in tasks else "idle"}, "home": {"id": "pc", "name": "Home PC", "system": "windows", "online": True, "steer": True}}


def listed(search=""):
    ids = [i for i in CHATS if CHATS[i][3] and search.lower() in CHATS[i][0].lower()]
    return {"type": "threads", "threads": sorted((head(i) for i in ids), key=lambda t: -t["updatedAt"]), "busy": list(tasks), "waiting": [], "unread": [], "next": None, "since": {}, **({"search": search} if search else {})}


async def tell(message):
    for ws in list(phones):
        try:
            await ws.send_json(message)
        except (ConnectionError, RuntimeError):
            phones.discard(ws)


async def event(method, **params):
    await tell({"type": "event", "method": method, "params": params})


async def answer(id, words):
    n = str(time.time_ns())
    turn = said(n, words, "This is the demo, so there is no model behind it. In the real app, **your own PC** answers here.")
    try:
        await event("turn/started", threadId=id, turn={"id": turn["id"], "status": "inProgress", "items": []})
        await event("item/completed", threadId=id, turnId=turn["id"], item=turn["items"][0])
        await tell(listed())
        await asyncio.sleep(float(os.environ.get("ONYX_DEMO_WAIT", 3)))
        await event("item/started", threadId=id, turnId=turn["id"], item={**turn["items"][1], "text": ""})
        for word in turn["items"][1]["text"].split(" "):
            await event("item/agentMessage/delta", threadId=id, turnId=turn["id"], itemId=turn["items"][1]["id"], delta=word + " ")
            await asyncio.sleep(0.05)
        await event("item/completed", threadId=id, turnId=turn["id"], item=turn["items"][1])
    except asyncio.CancelledError:
        turn["items"].pop()
    CHATS[id][3].append(turn)
    CHATS[id][1] = NOW - int(time.time())
    tasks.pop(id, None)
    await event("turn/completed", threadId=id, turn={"id": turn["id"], "status": "completed", "items": []})
    await tell(listed())


def whole(id):
    return {"type": "thread", "thread": {**head(id), "turns": CHATS[id][3]}, "busy": id in tasks, "usage": {
        "total": {"totalTokens": 5200, "inputTokens": 4800, "cachedInputTokens": 4000, "outputTokens": 400, "reasoningOutputTokens": 0},
        "last": {"totalTokens": 5200, "inputTokens": 4800, "cachedInputTokens": 4000, "outputTokens": 400, "reasoningOutputTokens": 0}, "modelContextWindow": 65536}, "mode": "safe" if CHATS[id][2] == "coding" else None, "think": "quick"}


def model(kind):
    return {"type": "model", "current": kind, "available": {"coding": "Coding", "chat": "Chat"}, "switching": None}


async def socket(request):
    if request.cookies.get("session") != TOKEN:
        raise web.HTTPUnauthorized()
    ws = web.WebSocketResponse()
    await ws.prepare(request)
    phones.add(ws)
    kind = "chat"
    for message in ({"type": "settings", "defaultModel": "last", "rights": {}, "voice": "female", "think": "quick"}, {"type": "browsing", "chats": []}, {"type": "queued", "threadId": "", "items": []},
                    {"type": "openAsks", "keys": []}, {"type": "devices", "devices": [
                        {"id": "pc", "name": "Home PC", "system": "windows", "online": True, "home": True, "steer": True, "control": "off", "you": False},
                        {"id": "mac", "name": "MacBook", "system": "mac", "online": True, "home": True, "steer": True, "control": "off", "you": False}]},
                    {"type": "pins", "chats": ["tea"], "folders": [], "files": []}, {"type": "projects", "usual": WORK, "projects": []},
                    model(kind)):
        await ws.send_json(message)
    async for raw in ws:
        if raw.type != WSMsgType.TEXT:
            break
        msg = json.loads(raw.data)
        op, id = msg.get("op"), msg.get("threadId")
        if op == "list":
            await ws.send_json(listed(msg.get("search") or ""))
        elif op == "open" and id in CHATS:
            if CHATS[id][2] != kind:
                kind = CHATS[id][2]
                await ws.send_json(model(kind))
            await ws.send_json(whole(id))
        elif op == "new" or op == "open":
            id = f"new{time.time_ns()}"
            CHATS[id] = ["New chat", 0, msg.get("mode") or kind, []]
            await ws.send_json(whole(id))
        elif op == "send" and id in CHATS and id not in tasks:
            if not CHATS[id][3]:
                CHATS[id][0] = str(msg.get("text"))[:40] or "New chat"
            tasks[id] = asyncio.create_task(answer(id, str(msg.get("text"))))
        elif op in ("stop", "interrupt") and id in tasks:
            tasks[id].cancel()
        elif op == "model":
            kind = msg.get("model") or msg.get("to") or kind
            await ws.send_json(model(kind))
    phones.discard(ws)
    return ws


async def status(request):
    return web.json_response({"loggedIn": request.cookies.get("session") == TOKEN, "needsSetup": False, "power": "on"})


async def login(request):
    if (await request.json()).get("passcode") != "demo-pass":
        return web.json_response({"error": "Wrong passcode."}, status=403)
    reply = web.json_response({"ok": True})
    reply.set_cookie("session", TOKEN, max_age=86400, httponly=True, samesite="Strict")
    return reply


async def file(request):
    name = request.match_info["name"] or "index.html"
    path = os.path.join(PAGE, os.path.basename(name))
    if os.path.splitext(name)[1] not in (".html", ".js", ".css", ".png", ".wav", ".webmanifest") or not os.path.isfile(path):
        raise web.HTTPNotFound()
    return web.FileResponse(path, headers={"Cache-Control": "no-cache"})


async def media(request):
    path = os.path.join(HERE, "pictures", os.path.basename(request.match_info["name"]) + ".jpg")
    if not os.path.isfile(path):
        raise web.HTTPNotFound()
    return web.FileResponse(path)


async def upload(request):
    await request.read()
    return web.json_response({"name": "evening"})


async def transcribe(request):
    size = len(await request.read())
    return web.json_response({"text": "hello from the microphone" if size > 500 else ""})


app = web.Application(client_max_size=1 << 28)
app.add_routes([web.get("/ws", socket), web.get("/status", status), web.post("/login", login), web.post("/transcribe", transcribe), web.post("/upload", upload), web.get("/media/{name}", media), web.get("/{name:[^/]*}", file)])
if __name__ == "__main__":
    print(f"http://127.0.0.1:{PORT}  passcode: demo-pass", flush=True)
    web.run_app(app, host="127.0.0.1", port=PORT, print=None)
