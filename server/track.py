"""Notices when a model goes in circles, used by the relay (codex_proxy.py): first a hint to the model, then a plain stop.

Tool calls are judged from the request alone, so the same chat always gives the same hints and the model server's cache stays good.
Text is watched while it is being written. Inside code much more is allowed, because code repeats itself for good reasons.
"""
import json, re

HINT = "[Onyx]"  # how every hint begins
WAITING = {"write_stdin", "wait_agent", "wait", "get_goal", "screenshot", "view_screen", "browser_snapshot", "browser_wait_for", "sleep", "update_plan"}
STEER, WINDOW = 3, 6    # that many steps without anything new among the last few: a hint
STOP = 4                # that many more in a row after the hint: the end
AGAIN = re.compile(r"\b(times|repeat\w*|again and again|loop|over and over|\d+ ?x|mal|copies|rows|lines|list all|chorus|lyrics)\b", re.I)


def plain(output):
    if isinstance(output, list):
        output = "\n".join(p.get("text") or (p.get("image_url") or "")[-200:] for p in output if isinstance(p, dict))
    lines = [l.strip() for l in str(output or "").splitlines()]
    return "\n".join(l for l in lines if l and not re.match(r"(Wall time|Chunk ID|Original token count|Process running|Process exited|Output:)", l) and HINT not in l)[:6000]


def fault(text):
    """What kind of error this is, without the names in it; None if it is not an error."""
    if not re.search(r"\b(error|failed|failure|exception|denied|refused|not found|cannot|could not|unable|no such|rejected|timed out)\b", text[:1500], re.I):
        return None
    text = re.sub(r"([\"'`]).{0,200}?\1|[A-Za-z]:[\\/]\S+|/\S+|https?://\S+|\S+\.\w{1,5}\b|\d+", "·", text[:800])
    return re.sub(r"\W+", " ", text).strip().lower()[:300]


def begins(items):
    """Where the current request of the user begins."""
    for i in range(len(items) - 1, -1, -1):
        if items[i].get("type", "message") == "message" and items[i].get("role") == "user":
            text = json.dumps(items[i].get("content") or "")
            if not re.search(r'(<environment_context|<turn_aborted|<user_instructions|<subagent_notification|# AGENTS\.md|\[note from|\[goal|\[Onyx\])', text[:200]):
                return i
    return 0


def joined(items, i):
    """Whether this message came while the AI still worked on the one before it (see JOINED in phone/waiting.py): the note about it stands right before it."""
    return i > 0 and items[i - 1].get("type", "message") == "message" and "[Joined]" in json.dumps(items[i - 1].get("content") or "")[:200]


def same(call):
    try:
        args = json.loads(call.get("arguments") or "{}")
        if isinstance(args, dict):
            args.pop("justification", None)
            args.pop("yield_time_ms", None)
        args = json.dumps(args, sort_keys=True)
    except (ValueError, TypeError):
        args = str(call.get("arguments") or call.get("input"))
    return str(call.get("name")) + re.sub(r"\s+", " ", args).lower()


def steps(items):
    """(position of the output, call, output text, nothing new?) for each tool step since the user's last message."""
    start, calls, done, results, faults = begins(items), {}, [], set(), {}
    for i in range(start, len(items)):
        item = items[i]
        kind = str(item.get("type"))
        if kind.endswith("_call"):
            calls[item.get("call_id")] = item
        elif kind.endswith("_output") and item.get("call_id") in calls:
            call = calls[item["call_id"]]
            if str(call.get("name")).rsplit("__", 1)[-1] in WAITING:
                continue
            text, key = plain(item.get("output")), same(call)
            wrong = fault(text)
            stale = (key, text) in results or (wrong is not None and faults.get(wrong, 0) >= 2)
            results.add((key, text))
            if wrong is not None:
                faults[wrong] = faults.get(wrong, 0) + 1
            done.append((i, call, text, stale))
    return done


def add(item, words):
    out = item.get("output")
    words = f"\n\n{HINT} {words}"
    if isinstance(out, list):
        item["output"] = out + [{"type": "input_text", "text": words}]
    else:
        item["output"] = str(out or "") + words


def check_steps(body, think=None):
    """Adds hints to the request. Returns the text to stop with, or None."""
    items = body.get("input")
    if not isinstance(items, list):
        return None
    done, hinted, row, looked = steps(items), False, 0, 0
    for n, (i, call, text, stale) in enumerate(done):
        recent = sum(d[3] for d in done[max(0, n - WINDOW + 1):n + 1])
        row = row + 1 if stale and hinted else 0
        if stale and (recent >= STEER or hinted):
            hinted = True
            add(items[i], "This brought nothing new: you have already done it or had this same error. Do not try it again in another form. "
                          "Go a really different way, use what you already know, or tell the user plainly what does not work.")
        if think == "instant" and str(call.get("name")).rsplit("__", 1)[-1] in ("web_search", "web_fetch"):
            looked += 1
            if looked >= 2:
                add(items[i], "That is enough looking up for a quick answer. Answer now with what you have.")
    return farewell(done) if row >= STOP else None


def farewell(done):
    tried = {}
    for _, call, text, _ in done:
        name = str(call.get("name")).rsplit("__", 1)[-1]
        try:
            args = json.loads(call.get("arguments") or "{}")
            what = next((str(args[k]) for k in ("cmd", "command", "query", "url", "path") if args.get(k)), "")
        except (ValueError, AttributeError, TypeError):
            what = ""
        key = (f"`{what[:120]}`" if what else name.replace("_", " "))
        count, _ = tried.get(key, (0, ""))
        tried[key] = count + 1, next((l for l in text.splitlines() if l), "no output")[:160]
    rows = [f"- {k}" + (f" ({n} times)" if n > 1 else "") + f": {last}" for k, (n, last) in list(tried.items())[-6:]]
    return ("I was going in circles, so I stopped. What I tried last:\n\n" + "\n".join(rows)
            + "\n\nIt will not get further this way. Tell me how you want to go on, or give me a detail I may have wrong.")


class Text:
    """Watches one text while it is written."""

    def __init__(self, asked=""):
        self.text, self.checked = "", 0
        self.room = 10 if AGAIN.search(asked[-2000:]) else 1  # the user may have asked for repetition

    def feed(self, delta):
        """The length of the good part once the text only repeats itself, else None."""
        self.text += delta
        if len(self.text) - self.checked < 48:
            return None
        self.checked = len(self.text)
        return self.tail() or self.sentences()

    def in_code(self):
        return self.text.count("```") % 2 == 1

    def tail(self):
        """The end is one piece again and again."""
        t = self.text[-12000:]
        base, end = len(self.text) - len(t), len(t)
        code = self.in_code()
        probe = t[-16:]
        at = t.rfind(probe, 0, end - 1)
        for _ in range(8):  # the last places where the same end occurred give the possible lengths of the piece
            if at < 0:
                return None
            size = end - (at + len(probe))
            if size > 1500:
                return None
            piece, count = t[-size:], 1
            while end - (count + 1) * size >= 0 and t[end - (count + 1) * size:end - count * size] == piece:
                count += 1
            letters = sum(c.isalpha() for c in piece)
            dull = code or "|" in piece or letters < 3 or letters * 3 < size  # code, tables, rulers
            most, times = (4500, 40) if dull else (160, 4) if size >= 12 else (240, 20)
            if count * size >= most * self.room and count >= times * self.room:
                return base + end - (count - 1) * size
            at = t.rfind(probe, 0, at + len(probe) - 1)
        return None

    def sentences(self):
        """The same sentence keeps coming back with something else in between."""
        if self.in_code():
            return None
        start = max(0, len(self.text) - 5000)
        prose = re.sub(r"```.*?(```|$)", lambda m: " " * len(m[0]), self.text[start:], flags=re.S)
        places = {}
        for m in re.finditer(r"[^.!?\n]{30,}[.!?\n]", prose):
            if "|" in m[0]:
                continue
            key = re.sub(r"[\W\d_]+", " ", m[0]).strip().lower()
            if len(key) >= 25:
                places.setdefault(key, []).append(m.start())
        for spots in places.values():
            if len(spots) >= 5 * self.room and len(prose) - spots[-1] < 1200:
                return start + spots[1]
        return None
