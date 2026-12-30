"""A small stand-in for the PC with made-up chats, for testing the widgets. Standard library only.

python3 stub_pc.py [port, default 8899]      GET /set/<busy|idle|picture|ask|out|old|off> changes what it says; GET /log shows what it was asked.
"""
import asyncio, base64, hashlib, json, struct, sys, time

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8899
mode, log, stopped, born = "busy", [], set(), time.time()


def chats():
    return [("a", "Weather site"), ("c", "Clean up photos"), ("d", "Trip ideas for spring"), ("e", "Fix the login page"), ("f", "Tax questions")]


def summary():
    now, busy = time.time(), mode in ("busy", "ask")
    running = [{"threadId": "a", "title": "Weather site", "doing": "Running npm test", "startedAt": born - 240, "percent": None, "minutesLeft": None}] if busy else []
    if mode in ("busy", "picture"):
        running.append({"threadId": "image:b", "title": "Fox poster", "doing": "Drawing", "startedAt": born - 60, "percent": 62, "minutesLeft": 1})
    return {"model": "Coding", "online": True, "running": [r for r in running if r["threadId"] not in stopped],
            "waiting": [{"threadId": "c", "title": "Clean up photos", "headline": "Wants to run a command"}] if busy else [],
            "recent": [{"threadId": i, "title": t, "at": now - 3000 * (n + 1)} for n, (i, t) in enumerate(chats())],
            "context": {"threadId": "a", "used": 74000, "window": 196608, "compactsAt": 176000}, "idea": "Plan a weekend trip"}


def frame(message):
    data = json.dumps(message).encode()
    size = len(data)
    return bytes([0x81]) + (bytes([size]) if size < 126 else b"\x7e" + struct.pack(">H", size) if size < 65536 else b"\x7f" + struct.pack(">Q", size)) + data


async def frames(reader):
    while True:
        first, second = await reader.readexactly(2)
        size = second & 127
        if size == 126: size = struct.unpack(">H", await reader.readexactly(2))[0]
        elif size == 127: size = struct.unpack(">Q", await reader.readexactly(8))[0]
        mask = await reader.readexactly(4) if second & 128 else b"\0\0\0\0"
        data = bytes(b ^ mask[n % 4] for n, b in enumerate(await reader.readexactly(size)))
        yield first & 15, data


def thread(i, title):
    return {"type": "thread", "thread": {"id": i, "name": title, "cwd": "C:\\Work", "turns": []}, "busy": False}


async def socket(reader, writer, key):
    accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
    writer.write(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n".encode())
    say = lambda message: writer.write(frame(message))
    say({"type": "model", "current": "chat", "available": {"chat": "Chat", "codex": "Coding"}, "switching": None})
    async for kind, data in frames(reader):
        if kind == 8: return
        if kind == 9: writer.write(bytes([0x8A, len(data)]) + data); continue
        if kind != 1: continue
        msg = json.loads(data)
        op = msg.get("op")
        log.append(msg)
        if op == "list":
            say({"type": "threads", "threads": [{"id": i, "name": t, "cwd": "C:\\Work", "updatedAt": time.time()} for i, t in chats()],
                 "busy": [r["threadId"] for r in summary()["running"] if not r["threadId"].startswith("image:")], "waiting": [], "unread": []})
        elif op == "images": say({"type": "images", "ready": True, "pictures": [], "jobs": [{"id": "b", "prompt": "Fox poster"}] if "image:b" in [r["threadId"] for r in summary()["running"]] else []})
        elif op == "new": say(thread("new" + str(len(log)), "New chat"))
        elif op == "open": say(thread(msg["threadId"], dict(chats()).get(msg["threadId"], "Chat")))
        elif op == "stop": stopped.add(msg["threadId"])
        elif op == "imagineStop": stopped.add("image:" + str(msg["id"]))
        elif op == "send":
            event = lambda method, **p: say({"type": "event", "method": method, "params": {"threadId": msg["threadId"], **p}})
            event("turn/started")
            await asyncio.sleep(1)
            event("item/completed", item={"id": "r1", "type": "agentMessage", "text": "The answer is **42**."})
            event("turn/completed", turn={"status": "completed"})
        await writer.drain()


async def serve(reader, writer):
    global mode
    try:
        head = (await reader.readuntil(b"\r\n\r\n")).decode().split("\r\n")
        path = head[0].split(" ")[1]
        headers = {k.lower(): v for k, v in (line.split(": ", 1) for line in head[1:] if ": " in line)}
        signed = "session=stub-token" in headers.get("cookie", "") and mode != "out"
        await reader.readexactly(int(headers.get("content-length", 0)))
        if mode == "off" and not path.startswith(("/set/", "/log")): return
        code, body, extra = 200, {}, ""
        if path == "/ws" and signed: return await socket(reader, writer, headers["sec-websocket-key"])
        if path == "/status": body = {"loggedIn": signed, "needsSetup": False}
        elif path == "/login": extra = "Set-Cookie: session=stub-token; Path=/\r\n"
        elif path.startswith("/set/"): mode = path[5:]; stopped.clear(); body = {"mode": mode}
        elif path == "/log": body = log
        elif not signed: code = 401
        elif path == "/summary" and mode != "old": body = summary(); log.append({"op": "summary"})
        else: code = 404
        data = json.dumps(body).encode()
        writer.write(f"HTTP/1.1 {code} OK\r\nContent-Type: application/json\r\nContent-Length: {len(data)}\r\n{extra}Connection: close\r\n\r\n".encode() + data)
        await writer.drain()
    except (asyncio.IncompleteReadError, ConnectionError):
        pass
    finally:
        writer.close()


async def main():
    async with await asyncio.start_server(serve, "127.0.0.1", PORT) as server:
        await server.serve_forever()

asyncio.run(main())
