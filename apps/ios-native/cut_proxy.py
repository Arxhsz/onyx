"""Test only, on the Mac: passes port 8797 on to 8796 and cuts everything while /tmp/homeagent-cut exists."""
import asyncio, json, os

CUT = "/tmp/homeagent-cut"
live = set()


async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except OSError:
        pass
    writer.close()


async def handle(reader, writer):
    if os.path.exists(CUT):
        return writer.close()
    try:
        far_reader, far_writer = await asyncio.open_connection("127.0.0.1", 8796)
    except OSError:
        return writer.close()
    live.update((writer, far_writer))
    await asyncio.gather(pipe(reader, far_writer), pipe(far_reader, writer))
    live.difference_update((writer, far_writer))


CONTEXT = json.dumps({"window": 131072, "used": 61240, "compactsAt": 110000, "parts": [
    {"id": "system", "name": "Instructions", "tokens": 6210}, {"id": "tools", "name": "Tools", "tokens": 14800},
    {"id": "files", "name": "Project notes", "tokens": 90}, {"id": "user", "name": "Your messages", "tokens": 4100},
    {"id": "replies", "name": "Replies", "tokens": 11840}, {"id": "results", "name": "Tool results", "tokens": 21400},
    {"id": "novel", "name": "Something new", "tokens": 2800}, {"id": "images", "name": "Pictures", "tokens": 0}]}).encode()


async def context(reader, writer):  # stands in for GET /context
    await reader.readuntil(b"\r\n\r\n")
    writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: %d\r\n\r\n" % len(CONTEXT) + CONTEXT)
    await writer.drain()
    writer.close()


async def main():
    await asyncio.start_server(context, "localhost", 8798)
    await asyncio.start_server(handle, "localhost", 8797)
    while True:
        await asyncio.sleep(0.2)
        if os.path.exists(CUT):
            for w in list(live):
                w.transport.abort()


asyncio.run(main())
