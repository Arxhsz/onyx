"""Shows what the AI made, a page, drawing or document, in the browser that all devices share.

The files come from a small server of their own under a made-up name that only this browser knows. So a page the AI wrote is a stranger to Onyx: it cannot
read its sign-in or talk to it. It also has no way to the internet until the user allows that, or a page could carry a chat's files away.
"""
import asyncio, contextlib, html, json, mimetypes, os, re, secrets

from aiohttp import web

HOST = "preview.onyx"
KINDS = {"html": ".html", "htm": ".html", "svg": ".svg", "xml": ".svg", "md": ".md", "markdown": ".md", "css": ".css", "javascript": ".js", "js": ".js"}
MOST = 50_000_000
PAGE = """<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width"><title>{title}</title><style>
body{{font:17px/1.6 system-ui;max-width:46rem;margin:2.5rem auto;padding:0 1.25rem;color:#1b1b1b;background:#fff}}pre{{background:#f4f4f4;padding:1rem;overflow:auto;border-radius:8px}}
code{{font:.9em ui-monospace,Consolas,monospace}}table{{border-collapse:collapse}}td,th{{border:1px solid #ddd;padding:.4rem .7rem;text-align:left}}img{{max-width:100%}}blockquote{{border-left:3px solid #ccc;margin-left:0;padding-left:1rem;color:#555}}
</style>{body}"""


def markdown(text):
    """Enough Markdown for reports and notes. All text is escaped first, so a document cannot bring its own page code."""
    def line(t):
        t = html.escape(t, quote=True)
        t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
        t = re.sub(r"!\[([^\]]*)\]\(([^)\s]+)\)", lambda m: f'<img alt="{m[1]}" src="{m[2]}">' if not re.match(r"\s*(javascript|vbscript):", m[2], re.I) else m[1], t)
        t = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+|#[^)\s]*|[\w./-]+)\)", r'<a href="\2">\1</a>', t)
        t = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", t)
        return re.sub(r"(?<![\w*])\*([^*\n]+)\*(?!\w)", r"<i>\1</i>", t)
    out, lines, at = [], text.replace("\r\n", "\n").split("\n"), 0
    while at < len(lines):
        t = lines[at]
        if m := re.match(r"\s*(```+|~~~+)", t):
            end = next((k for k in range(at + 1, len(lines)) if lines[k].strip().startswith(m[1])), len(lines))
            out.append("<pre><code>" + html.escape("\n".join(lines[at + 1:end])) + "</code></pre>")
            at = end + 1
        elif m := re.match(r"(#{1,6})\s+(.*)", t):
            out.append(f"<h{len(m[1])}>{line(m[2])}</h{len(m[1])}>")
            at += 1
        elif "|" in t and at + 1 < len(lines) and re.fullmatch(r"\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*", lines[at + 1]):
            cells = lambda x: [line(c.strip()) for c in x.strip().strip("|").split("|")]
            out.append("<table><tr>" + "".join(f"<th>{c}</th>" for c in cells(t)) + "</tr>")
            at += 2
            while at < len(lines) and "|" in lines[at]:
                out.append("<tr>" + "".join(f"<td>{c}</td>" for c in cells(lines[at])) + "</tr>")
                at += 1
            out.append("</table>")
        elif m := re.match(r"\s*([-*+]|\d+[.)])\s+", t):
            tag = "ol" if m[1][0].isdigit() else "ul"
            start = ' start="%d"' % int(m[1][:-1]) if tag == "ol" else ""
            out.append(f"<{tag}{start}>")
            while at < len(lines) and (m := re.match(r"\s*([-*+]|\d+[.)])\s+(.*)", lines[at])) and m[1][0].isdigit() == (tag == "ol"):
                out.append(f"<li>{line(m[2])}</li>")
                at += 1
            out.append(f"</{tag}>")
        elif t.startswith(">"):
            out.append(f"<blockquote>{line(t.lstrip('> '))}</blockquote>")
            at += 1
        elif re.fullmatch(r"\s*([-*_])(\s*\1){2,}\s*", t):
            out.append("<hr>")
            at += 1
        elif t.strip():
            part = [t]
            at += 1
            while at < len(lines) and lines[at].strip() and not re.match(r"\s*(#{1,6}\s|[-*+]\s|\d+[.)]\s|>|```|~~~)", lines[at]) and "|" not in lines[at]:
                part.append(lines[at])
                at += 1
            out.append("<p>" + "<br>".join(map(line, part)) + "</p>")
        else:
            at += 1
    return "\n".join(out)


class Preview:
    def __init__(self, app, browser):
        self.app, self.browser = app, browser
        self.shown = {}  # word in the address -> what it shows
        self.port, self.runner, self.soon = 0, None, {}

    async def start(self):
        if self.runner:
            return
        site = web.Application()
        site.router.add_get("/{word}/{file:.*}", self.serve)
        self.runner = web.AppRunner(site, access_log=None)
        await self.runner.setup()
        place = web.TCPSite(self.runner, "127.0.0.1", 0)
        await place.start()
        self.port = place._server.sockets[0].getsockname()[1]

    def rules(self, net):
        outside = " https:" if net else ""
        return (f"default-src 'self' data: blob:{outside}; script-src 'self' 'unsafe-inline' 'unsafe-eval' data: blob:{outside}; style-src 'self' 'unsafe-inline' data:{outside}; "
                f"connect-src 'self' data: blob:{outside}; frame-ancestors 'none'; form-action 'self'; base-uri 'self'; webrtc 'block'")

    async def serve(self, request):
        shown, file = self.shown.get(request.match_info["word"]), request.match_info["file"]
        if request.host != HOST or not shown:
            raise web.HTTPNotFound()
        head = {"Content-Security-Policy": self.rules(shown["net"]), "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                "X-DNS-Prefetch-Control": "off"}
        if "code" in shown:
            if file != shown["file"]:
                raise web.HTTPNotFound()
            raw = shown["code"].encode()
        else:
            path = self.inside(shown["root"], file)
            if not path or shown.get("only") and os.path.normcase(path) != os.path.normcase(os.path.realpath(os.path.join(shown["root"], shown["file"]))):
                raise web.HTTPNotFound()
            raw = await asyncio.to_thread(lambda: open(path, "rb").read())
        end = os.path.splitext(file)[1].lower()
        if end == ".md":
            return web.Response(text=PAGE.format(title=html.escape(os.path.basename(file)), body=markdown(raw.decode("utf-8", "replace"))), content_type="text/html", headers=head)
        kind = {".js": "text/javascript", ".mjs": "text/javascript", ".svg": "image/svg+xml", ".css": "text/css", ".json": "application/json", ".wasm": "application/wasm"}.get(end) \
            or mimetypes.guess_type(file)[0] or "application/octet-stream"
        if kind == "application/pdf":
            head.pop("Content-Security-Policy")  # Edge's own viewer does not open under it
        return web.Response(body=raw, headers={**head, "Content-Type": kind + ("; charset=utf-8" if kind.startswith("text/") or kind.endswith(("json", "xml")) else "")})

    @staticmethod
    def inside(root, file):
        """A real file of this folder. Secrets and git's own files stay out even there."""
        path, base = os.path.realpath(os.path.join(root, file)), os.path.realpath(root)
        if not os.path.normcase(path).startswith(os.path.normcase(base).rstrip(os.sep) + os.sep) or any(p.startswith(".") for p in os.path.relpath(path, base).split(os.sep)):
            return None
        return path if os.path.isfile(path) and os.path.getsize(path) <= MOST else None

    async def handle(self, phone, msg):
        op, thread = msg.get("op"), msg.get("threadId")
        if op == "previewNet":
            for word, s in self.shown.items():
                if s["thread"] == thread:
                    s["net"] = msg.get("on") is True
            await self.reload(thread)
            return True
        if op != "preview":
            return False
        if not thread or phone.get("thread") != thread:
            raise RuntimeError("Open the chat first.")
        if msg.get("code"):
            end = KINDS.get(str(msg.get("lang") or "").lower(), ".html")
            code = str(msg["code"])[:2_000_000]
            if end == ".html" and code.lstrip().startswith("<svg"):
                end = ".svg"
            if end == ".js":
                code, end = f"<!doctype html><meta charset=utf-8><title>Preview</title><body><script type=module>{code}</script>", ".html"
            elif end == ".css":
                code, end = f"<!doctype html><meta charset=utf-8><title>Preview</title><style>{code}</style><h1>Heading</h1><p>Some text with a <a href=#>link</a>.</p><button>Button</button>", ".html"
            shown = {"thread": thread, "code": code, "file": "preview" + end, "net": False}
        else:
            if thread in self.app.link.chats:
                raise RuntimeError("This file is on another computer. Only files of chats on the PC can be previewed.")
            name = str(msg.get("file") or "").removeprefix("file:///").strip()
            root = self.app.codex.cwds.get(thread) or self.app.WORKSPACE
            path = os.path.realpath(os.path.join(root, name))
            wide = self.app.broad(root)
            if not self.inside(root, os.path.relpath(path, os.path.realpath(root)) if os.path.splitdrive(path)[0].lower() == os.path.splitdrive(os.path.realpath(root))[0].lower() else ".."):
                raise RuntimeError("That file is not in this chat's folder.")
            shown = {"thread": thread, "root": os.path.realpath(root), "file": os.path.relpath(path, os.path.realpath(root)).replace("\\", "/"), "net": False, "only": wide}
        await self.start()
        word = next((w for w, s in self.shown.items() if {**s, "net": False} == shown), None) or secrets.token_urlsafe(18)
        self.shown[word] = shown
        while len(self.shown) > 60:
            self.shown.pop(next(iter(self.shown)))
        self.browser.names[HOST] = self.port
        if self.browser.proxy:
            self.browser.proxy.known[HOST] = self.port
        from urllib.parse import quote
        await self.browser.steer(phone, thread, {"do": "open", "url": f"http://{HOST}/{word}/{quote(shown['file'])}"})
        await self.app.codex.tell({"type": "preview", "threadId": thread, "file": shown["file"], "net": shown["net"]}, [phone])
        return True

    def open_in(self, thread):
        tab = self.browser.tabs.get(thread)
        return tab if tab and tab.page and tab.url.startswith(f"http://{HOST}/") else None

    async def reload(self, thread):
        tab = self.open_in(thread)
        if tab:
            with contextlib.suppress(RuntimeError):
                await self.browser.pipe.call("Page.reload", {"ignoreCache": True}, tab.page["session"])

    def observe(self, method, params):
        """The open preview follows what the AI changes."""
        thread = params.get("threadId")
        if method == "turn/completed" or method == "item/completed" and (params.get("item") or {}).get("type") in ("fileChange", "commandExecution"):
            if self.open_in(thread) and (thread not in self.soon or self.soon[thread].done()):
                async def later():
                    await asyncio.sleep(.6)
                    await self.reload(thread)
                self.soon[thread] = asyncio.create_task(later())
