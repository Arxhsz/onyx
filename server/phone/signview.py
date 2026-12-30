"""The sign-in window of the PC on another device: live pictures of an ordinary Edge window, and the taps and letters of the person who signs in there.

Nothing here is written down, and the AI gets nothing of it: not the pictures, not what is typed. Only the device that asked for the window sees it."""
import asyncio, contextlib, ctypes, hmac, io, re, secrets, time
from ctypes import wintypes as w

from aiohttp import web
from PIL import Image

LEFT = 600  # seconds without anybody looking, then the window closes
MOST = 5  # pictures a second
KEYS = {"Enter": (13, 28), "Backspace": (8, 14), "Tab": (9, 15), "Escape": (27, 1), "PageUp": (33, 73), "PageDown": (34, 81)}  # code, place on the keyboard
user, gdi = ctypes.WinDLL("user32"), ctypes.WinDLL("gdi32")
for f, takes, gives in (
        (user.SetThreadDpiAwarenessContext, [ctypes.c_void_p], ctypes.c_void_p), (user.GetWindowDC, [w.HWND], w.HDC), (user.ReleaseDC, [w.HWND, w.HDC], ctypes.c_int),
        (user.PrintWindow, [w.HWND, w.HDC, w.UINT], w.BOOL), (user.GetWindowRect, [w.HWND, ctypes.c_void_p], w.BOOL), (user.ScreenToClient, [w.HWND, ctypes.c_void_p], w.BOOL),
        (user.PostMessageW, [w.HWND, w.UINT, w.WPARAM, w.LPARAM], w.BOOL), (user.IsIconic, [w.HWND], w.BOOL), (user.ShowWindow, [w.HWND, ctypes.c_int], w.BOOL),
        (user.SetWindowPos, [w.HWND, w.HWND] + [ctypes.c_int] * 4 + [w.UINT], w.BOOL), (user.GetWindowThreadProcessId, [w.HWND, ctypes.c_void_p], w.DWORD), (user.IsWindowVisible, [w.HWND], w.BOOL),
        (user.GetClassNameW, [w.HWND, w.LPWSTR, ctypes.c_int], ctypes.c_int), (user.GetWindowTextW, [w.HWND, w.LPWSTR, ctypes.c_int], ctypes.c_int),
        (gdi.CreateCompatibleDC, [w.HDC], w.HDC), (gdi.CreateCompatibleBitmap, [w.HDC, ctypes.c_int, ctypes.c_int], w.HBITMAP), (gdi.SelectObject, [w.HDC, w.HGDIOBJ], w.HGDIOBJ),
        (gdi.GetDIBits, [w.HDC, w.HBITMAP, w.UINT, w.UINT, ctypes.c_void_p, ctypes.c_void_p, w.UINT], ctypes.c_int), (gdi.DeleteObject, [w.HGDIOBJ], w.BOOL), (gdi.DeleteDC, [w.HDC], w.BOOL)):
    f.argtypes, f.restype = takes, gives
EACH = ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)


def exact():
    """Real pixels on a screen with scaling; it counts for the thread that calls it."""
    user.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))


def windows(pid):
    """(handle, title, left, top, right, bottom) of the visible windows of this Edge, the frontmost first."""
    found = []

    def one(h, _):
        owner, kind = w.DWORD(), ctypes.create_unicode_buffer(64)
        user.GetWindowThreadProcessId(h, ctypes.byref(owner))
        if owner.value == pid and user.IsWindowVisible(h):
            user.GetClassNameW(h, kind, 64)
            r, title = w.RECT(), ctypes.create_unicode_buffer(300)
            user.GetWindowTextW(h, title, 300)
            user.GetWindowRect(h, ctypes.byref(r))
            if kind.value.startswith("Chrome_WidgetWin") and r.right - r.left > 8 and r.bottom - r.top > 8:
                found.append((h, title.value, r.left, r.top, r.right, r.bottom))
        return True
    user.EnumWindows(EACH(one), 0)
    return found


def drawn(h, width, height):
    screen = user.GetWindowDC(h)
    memory = gdi.CreateCompatibleDC(screen)
    bitmap = gdi.CreateCompatibleBitmap(screen, width, height)
    before = gdi.SelectObject(memory, bitmap)
    try:
        user.PrintWindow(h, memory, 2)  # also what lies behind other windows
        head, bits = (ctypes.c_int32 * 10)(40, width, -height, 1 | 32 << 16), ctypes.create_string_buffer(width * height * 4)
        gdi.GetDIBits(memory, bitmap, 0, height, bits, head, 0)
        return Image.frombuffer("RGB", (width, height), bits, "raw", "BGRX", 0, 1)
    finally:
        gdi.SelectObject(memory, before)
        gdi.DeleteObject(bitmap)
        gdi.DeleteDC(memory)
        user.ReleaseDC(h, screen)


def scene(pid):
    """The window in front with its menus, or None: [(handle, title, left, top, right, bottom), ...] with the window itself last."""
    found = windows(pid)
    at = next((n for n, one in enumerate(found) if one[1]), None)  # menus and lists have no title
    return None if at is None else found[:at + 1]


def picture(pid):
    exact()
    parts = scene(pid)
    if not parts:
        return None
    h, title, left, top, right, bottom = parts[-1]
    if user.IsIconic(h):
        user.ShowWindow(h, 4)  # shown again without taking the keyboard away from anybody
        return None
    whole = drawn(h, right - left, bottom - top)
    for m, _, x, y, x2, y2 in reversed(parts[:-1]):
        whole.paste(drawn(m, x2 - x, y2 - y), (x - left, y - top))
    out = io.BytesIO()
    whole.save(out, "JPEG", quality=82)
    return out.getvalue()


def act(pid, msg):
    """One tap, turn of the wheel, key or piece of text, for the window in front."""
    exact()
    parts = scene(pid)
    if not parts:
        return
    kind, main = msg.get("kind"), parts[-1]
    if kind in ("tap", "wheel"):
        share = lambda k: min(max(float(msg.get(k) or 0), 0), 1)
        x, y = int(main[2] + share("x") * (main[4] - main[2] - 1)), int(main[3] + share("y") * (main[5] - main[3] - 1))
        h = next((p[0] for p in parts if p[2] <= x < p[4] and p[3] <= y < p[5]), main[0])
        spot = w.POINT(x, y)
        user.ScreenToClient(h, ctypes.byref(spot))
        inside, outside = (spot.y & 0xFFFF) << 16 | spot.x & 0xFFFF, (y & 0xFFFF) << 16 | x & 0xFFFF
        user.SetWindowPos(main[0], -1, 0, 0, 0, 0, 0x13)  # in front, or the wheel turns in whatever covers it; without taking the keyboard
        user.PostMessageW(h, 0x200, 0, inside)
        if kind == "tap":
            user.PostMessageW(h, 0x201, 1, inside)
            time.sleep(.04)
            user.PostMessageW(h, 0x202, 0, inside)
        else:
            turn = int(min(max(float(msg.get("dy") or 0), -2400), 2400))
            user.PostMessageW(h, 0x20A, (-turn & 0xFFFF) << 16, outside)
    elif kind == "key" and msg.get("key") in KEYS:
        key, place = KEYS[msg["key"]]
        user.PostMessageW(main[0], 0x100, key, 1 | place << 16)
        user.PostMessageW(main[0], 0x101, key, 1 | place << 16 | 3 << 30)
    elif kind == "text":
        letters = re.sub(r"[\x00-\x1f\x7f]", "", str(msg.get("text") or ""))[:2000].encode("utf-16-le")
        for n in range(0, len(letters), 2):
            user.PostMessageW(main[0], 0x102, int.from_bytes(letters[n:n + 2], "little"), 1)
            time.sleep(.004)


def shut(pid):
    exact()
    for one in windows(pid):
        user.PostMessageW(one[0], 0x10, 0, 0)


class View:
    """Who sees the sign-in window. There is one window, so there is one viewer."""

    def __init__(self, signins):
        self.signins, self.phone, self.key, self.seen, self.last, self.number, self.acting = signins, None, "", 0.0, b"", 0, asyncio.Lock()

    @property
    def process(self):
        return self.signins.browser.window_open

    async def show(self, phone):
        """This device sees the window from now on, and nobody else."""
        if self.phone and self.phone is not phone:
            await self.tell(False)
        self.phone, self.key, self.seen = phone, secrets.token_urlsafe(24), time.monotonic()
        await self.tell(True)

    async def tell(self, on):
        if self.phone and not self.phone.closed:
            with contextlib.suppress(ConnectionError, RuntimeError):
                await self.phone.send_json({"type": "signinView", "open": on, **({"key": self.key} if on else {})})

    async def ended(self):
        await self.tell(False)
        self.phone, self.key, self.last = None, "", b""

    async def handle(self, phone, msg):
        if not self.process or phone is not self.phone:
            return
        self.seen = time.monotonic()
        if msg.get("op") == "signinInput":
            async with self.acting:  # in the order they were made
                await asyncio.to_thread(act, self.process.pid, msg)
        else:
            await self.close()

    async def close(self):
        """Closed like by hand, so that Edge keeps the sign-in. A page that asks back does not hold it open."""
        process = self.process
        for wait in (3, 5):
            if process and process.poll() is None:
                await asyncio.to_thread(shut, process.pid)
                with contextlib.suppress(asyncio.TimeoutError):
                    await asyncio.wait_for(asyncio.to_thread(process.wait, wait), wait + 1)
                    return
        if process and process.poll() is None:
            process.terminate()

    async def watch(self, process):
        """The device went away and did not come back."""
        while process.poll() is None:
            await asyncio.sleep(5)
            if self.phone and time.monotonic() - self.seen > LEFT:
                return await self.close()

    async def frame(self, request):
        if not self.signins.browser.app.logged_in(request):
            raise web.HTTPUnauthorized()
        key, process = request.headers.get("X-Key", ""), self.process
        if not self.key or not process or not hmac.compare_digest(key.encode(), self.key.encode()):
            raise web.HTTPNotFound()
        after = int(request.query["after"]) if request.query.get("after", "").isdigit() else 0
        end = time.monotonic() + 20
        while time.monotonic() < end and process.poll() is None and key == self.key:
            self.seen = began = time.monotonic()
            new = await asyncio.to_thread(picture, process.pid)
            if new and new != self.last:
                self.last, self.number = new, self.number + 1
            if self.last and self.number != after:
                return web.Response(body=self.last, content_type="image/jpeg", headers={"X-Frame": str(self.number), "Cache-Control": "no-store"})
            await asyncio.sleep(max(.02, 1 / MOST - (time.monotonic() - began)))
        return web.Response(status=204)
