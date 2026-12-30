"""One request of Codex on its way through the relay: the mode of the chat model, tools loaded on demand, and no going in circles.

codex_proxy.py makes a Turn for every request and reads the answer through Turn.lines(). When something in here fails, the request and
the answer pass through as they were.
"""
import json, re, threading, time, uuid

import modes, track

HELPERS_OFF = "Helpers are not used in Instant mode. Do it yourself, or answer with what you know."
NO_HELPERS = "Helpers are not used in a temporary chat. Do it yourself."
GO_ON = ("[note, not from the user] Your message above was interrupted in the middle. Continue it exactly where it breaks off, even inside a sentence. "
         "Do not repeat anything of it, do not greet and do not mention the interruption.")
ENDED = "\n\n(I had started to repeat myself, so I stopped here.)"
notices, lock = [], threading.Lock()  # small lines for the chat, collected by phone_app.py: (number, chat, text)


def notice(thread, text):
    with lock:
        notices.append((notices[-1][0] + 1 if notices else int(time.time() * 1000), thread, text))
        del notices[:-100]


def news(after):
    with lock:
        return [{"n": n, "threadId": t, "text": x} for n, t, x in notices if n > after]


def pack(kind, **more):
    return f"event: {kind}\ndata: {json.dumps({'type': kind, **more})}\n\n".encode()


def guess(body):
    """Tokens of a request the model never finished; close enough for the display and for compacting in time."""
    n = len(json.dumps(body.get("input"))) // 4 + len(json.dumps(body.get("tools") or [])) // 4 + len(body.get("instructions") or "") // 4
    return {"input_tokens": n, "input_tokens_details": {"cached_tokens": 0}, "output_tokens": 50, "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": n + 50}


def spoken(text, body):
    """A whole answer that says one text, without the model."""
    rid = uuid.uuid4().hex
    item = {"type": "message", "id": "msg_" + rid, "role": "assistant", "status": "completed", "content": [{"type": "output_text", "text": text, "annotations": []}]}
    answer = {"id": "resp_" + rid, "object": "response", "status": "completed", "output": [item], "usage": guess(body)}
    return [pack("response.created", response={**answer, "status": "in_progress", "output": [], "usage": None}),
            pack("response.output_item.added", output_index=0, item={**item, "status": "in_progress", "content": []}),
            pack("response.output_text.delta", output_index=0, content_index=0, item_id=item["id"], delta=text),
            pack("response.output_item.done", output_index=0, item=item), pack("response.completed", response=answer)]


WORK = re.compile(r"\b(add|build|change|clean|convert|create|debug|design|edit|finish|fix|implement|improve|install|integrate|make|move|optimi[sz]e|port|redesign|refactor|remove|rename|"
                  r"replace|rewrite|set up|speed up|test|update|upgrade|write)\b", re.I)


def plans(body):
    """A message that asks the coder for real work begins with the checklist that the user follows. Left to itself this model never made one."""
    items = body.get("input")
    if not isinstance(items, list) or not items or items[-1].get("role") != "user" or not any(t.get("name") == "update_plan" for t in body.get("tools") or []):
        return False
    if track.begins(items) != len(items) - 1:
        return False
    text = modes.text_of(items[-1])
    asked = {w.lower() for w in WORK.findall(text)}
    return len(asked) >= 3 or len(asked) >= 1 and len(text) > 160


NAMED = r"(?:sub-?\s?agents?|agents?|helpers?)\b(?!\s+(?:tab|tabs|card|cards|page|list|feature|features|class|function|api|file|files|button|view|panel|section|code|mode|system)\b)"
FEW = r"(?:(?:another|more|me|us|up|out|off|in|a|an|the|your|some|any|more|few|several|multiple|many|couple|of|both|all|separate|parallel|different|new|coding|research|\d+|one|two|three|four|five|six)\s+){0,5}"
ASKED = re.compile(r"\b(start|spawn|launch|use|using|run|send|kick|fire|spin|deploy|get|have|let|put|give|with|via|through|make|create|into|to)\s+" + FEW + NAMED, re.I)
NOT = re.compile(r"(\b(no|not|never|without|stop|instead of)\b|n['\u2019]?t\b)[^.!?\n]{0,24}$", re.I)
ABOUT = re.compile(r"\b(it|they|he|she|app|ai|model|which|that|users?)\s+(can|could|should|will|would|may|to)\s+(\w+\s+){0,2}$", re.I)
NUMBER = {"one": 1, "two": 2, "couple": 2, "both": 2, "three": 3, "four": 4, "five": 5, "six": 6}
MOST = 4         # sub-agents that are started because the user asked; there is one model for all of them
TICK, LATER = 3, 8  # tool calls until the checklist is brought up to date; later when the last time changed nothing
HELPING = "helper of another AI."  # in the instructions of every sub-agent


def agents_asked(text):
    """How many sub-agents the user asks for in a message; 0 when they do not, or only talk about them."""
    for m in ASKED.finditer(text):
        before = text[max(0, m.start() - 60):m.start()]
        if NOT.search(before) or ABOUT.search(before) or m[1].lower() in ("with", "via", "through", "into", "to", "make", "create", "have", "get", "let", "put", "give") and not re.search(r"sub-?\s?agent", m[0], re.I):
            continue
        words = m[0].lower().split()
        count = next((NUMBER.get(w) or int(w) for w in words if w in NUMBER or w.isdigit()), 2 if words[-1].endswith("s") else 1)
        return max(1, min(count, MOST))
    return 0


def parts_of(text):
    """Whether a message holds several separate jobs, such as a list."""
    return len(re.findall(r"^\s*(?:\d+[.)]|[-*\u2022])\s+\S", text, re.M)) >= 3 or len(text) > 700 or len(re.findall(r"\b(?:and then|then also|and also|also|another thing|plus)\b", text, re.I)) >= 3


def guide(body, coding, may_start):
    """Keeps the checklist true while the work goes on, and starts the sub-agents that were asked for. Left to itself this model ticks everything off
    at the end. Judged from the request alone, like the hints of track.py. Returns the tool that has to be called now, or None."""
    items, names = body.get("input"), {modes.short(t["name"]): t["name"] for t in body.get("tools") or [] if t.get("name")}
    if not isinstance(items, list) or not items:
        return None
    start = last = track.begins(items)
    while track.joined(items, start):  # still the same work, and the same checklist
        start = track.begins(items[:start])
    text = modes.text_of(items[start])
    asks = lambda words: agents_asked(words) if may_start and "spawn_agent" in names else 0
    wanted = asks(text)
    calls, plan, since, limit, tried, started, told = {}, None, 0, TICK, 0, 0, False
    for i, item in enumerate(items[start + 1:], start + 1):
        kind = str(item.get("type"))
        if item.get("role") == "user" and track.joined(items, i) and (more := asks(modes.text_of(item))):
            wanted, tried = started + more, started
        if kind.endswith("_call"):
            calls[item.get("call_id")] = item
        if not kind.endswith("_output") or item.get("call_id") not in calls:
            continue
        call = calls[item["call_id"]]
        name = modes.short(str(call.get("name")))
        if name == "update_plan":
            try:
                new = [(str(s.get("step")), s.get("status")) for s in json.loads(call.get("arguments") or "{}")["plan"]]
            except (ValueError, KeyError, TypeError, AttributeError):
                new = plan
            limit = LATER if new == plan else TICK
            if plan is None and new and may_start and "spawn_agent" in names and not started:
                if wanted:
                    track.add(item, f"The user asked for sub-agents: start {wanted} now with spawn_agent, each for its own part of the work, and tell each one everything it needs.")
                elif parts_of(text):
                    track.add(item, "This task has several parts. If one of them stands alone (looking something up, reading many files, a separate piece of the program), "
                                    "give it to a sub-agent with spawn_agent now and go on with another part yourself.")
            plan, since = new, 0
            continue
        if name == "spawn_agent":
            tried += 1
            started += "agent_id" in json.dumps(item.get("output"))
        if name not in ("write_stdin", "wait"):
            since += 1
        if since == limit and "update_plan" in names:
            if plan is None and coding:
                track.add(item, "The user cannot see how far you are. Call update_plan now: three to seven short steps, those that are done as completed, the one you are on as in_progress.")
            elif plan and any(state != "completed" for _, state in plan):
                track.add(item, "Bring the checklist up to date now with update_plan: tick off only the steps that are really finished, and set the one you are on to in_progress.")
    if items[-1] is items[last]:
        if coding and plans(body):
            return names["update_plan"]
    elif not str(items[-1].get("type")).endswith("_output"):
        return None
    if started < wanted and tried < wanted + 2:
        return names["spawn_agent"]
    if since >= limit and "update_plan" in names and (coding if plan is None else any(state != "completed" for _, state in plan)):
        return names["update_plan"]
    return None


class Seam:
    """Where a message goes on after an interruption. This model sometimes begins again with sentences that are already there; those are taken out."""

    def __init__(self, text):
        self.text, self.end = text, text.rstrip()
        self.said, self.over = "", not text.strip()

    def feed(self, delta):
        """What may be shown of the new text now."""
        if self.over:
            return delta
        self.said += delta
        new = self.said.lstrip()
        if not new:
            return ""
        at = self.end.find(new)
        if at >= 0:  # so far all of it has been said before
            return ""
        at = self.end.find(new[:12])
        while at >= 0 and len(new) > 12:
            old = self.end[at:]
            if len(old) >= 12 and new.startswith(old) and new[len(old):].strip():  # it has caught up, and what follows is new
                self.over, rest, gap = True, new[len(old):], self.text[len(self.end):]
                return rest[len(gap):] if gap and rest.startswith(gap) else rest.lstrip() if gap else rest
            if len(old) >= 12 and new.rstrip() == old:
                return ""
            at = self.end.find(new[:12], at + 1)
        return self.all()

    def all(self):
        """No repetition: everything that was held back."""
        self.over, said = True, self.said
        if self.text[-1:].isspace():
            return said.lstrip()
        return " " + said if said[:1].isalnum() else said

    def rest(self):
        """The message is over. A last piece that was only a repetition is left out."""
        return "" if self.over or len(self.said.strip()) >= 12 else self.all()


class Turn:
    def __init__(self, body, thread, upstream, flatten, compacting):
        """Changes the request where needed. flatten(body) is the relay's own step; its result is kept in self.names.
        self.answer holds a finished answer when the model should not be asked at all."""
        self.body, self.thread, self.think, self.answer, self.tools, self.skills = body, thread, None, None, [], ""
        self.watch, self.asked = not compacting, ""
        whole = json.dumps(body)
        self.temporary = modes.TEMPORARY in whole
        self.names = None

        def once(b):
            self.names = flatten(b)
        try:
            if isinstance(body.get("input"), list) and modes.kind(upstream) == "chat":
                self.skills = next((p["text"] for i in body["input"][:8] if i.get("role") == "developer" and isinstance(i.get("content"), list)
                                    for p in i["content"] if (p.get("text") or "").lstrip().startswith("<skills_instructions>")), "")
                self.think = modes.prepare(body, thread, once)
                self.tools = body.pop("full_tools")
                if compacting:
                    modes.settings(body, "quick")
            elif body.get("tools") and isinstance(body.get("input"), list) and not compacting and modes.light():
                modes.prepare_coding(body, thread, once)
                self.tools = body.pop("full_tools")
            else:
                once(body)
            if self.watch and isinstance(body.get("input"), list):
                items = body["input"]
                self.asked = modes.text_of(items[track.begins(items)]) if items else ""
                text = track.check_steps(body, self.think)
                if text:
                    self.answer = spoken(text, body)
                    notice(thread, "Stopped, because it was going in circles")
                elif items and track.HINT in json.dumps(items[-1]) and "nothing new" in json.dumps(items[-1]):
                    notice(thread, "Going in circles, trying another way")
                if not text and not HELPING in str(body.get("instructions")):
                    now = guide(body, self.think is None, self.think != "instant" and not self.temporary)
                    if now:
                        body["tool_choice"] = {"type": "function", "name": now}
        except Exception as e:  # nothing here is worth losing a request for
            print("flow:", type(e).__name__, e, flush=True)
            body.clear()
            body.update(json.loads(whole))
            self.think, self.answer, self.watch = None, None, False
            self.names = flatten(body)

    def hidden(self, name):
        return name == modes.MORE or ((self.think == "instant" or self.temporary) and modes.short(name) in modes.AGENTS)

    def reply(self, item):
        """The result of a call that is answered here."""
        if item.get("name") != modes.MORE:
            return NO_HELPERS if self.temporary else HELPERS_OFF
        try:
            group = json.loads(item.get("arguments") or "{}").get("group")
        except (ValueError, AttributeError):
            group = None
        if group not in modes.GROUPS:
            return "There is no such group. Take one of: " + ", ".join(modes.GROUPS)
        before = {t["name"] for t in self.body["tools"]}
        have = modes.load(self.thread, group)
        if group == "skills":
            return self.skills or "There are no skills."
        self.body["tools"] = modes.slim_tools(self.tools, self.think, have) if self.think else modes.coding_tools(self.tools, have)
        new = [t["name"] for t in self.body["tools"] if t["name"] not in before]
        return "Loaded: " + ", ".join(new) if new else "Nothing more is there."

    def lines(self, up, ask, paused=lambda: False, others=lambda: False, rest=lambda: None):
        """The answer, line by line. ask(body) sends another request and gives its answer. When the user has paused the chat, or others have waited
        long for the model, the writing is interrupted; rest() returns when it goes on."""
        self.paused, self.others, self.rest, self.asked_at = paused, others, rest, 0
        if not self.watch:
            yield from up
            return
        self.up = up
        try:
            for part in self.work(ask):
                yield from part.splitlines(keepends=True)
        finally:
            self.up.close()  # also when Codex went away: the model stops writing then

    def hold(self, now, watch, places):
        """What is being written, when it has to be interrupted now. A tool call is always written to its end, and for others it only stops between
        paragraphs. While nothing is written yet, the model server itself lets others go first (turns.py)."""
        at, item = now
        joined = places.get(at)
        text = joined["text"] + joined["more"] if joined else watch[at].text
        if self.paused():
            self.asked_at = self.asked_at or time.monotonic()
            if item["type"] == "message" and text and text[-1] not in " \n.,;:!?" and time.monotonic() - self.asked_at < 2:
                return None  # not in the middle of a word, if the end of one comes soon
        elif not (item["type"] == "message" and text.endswith("\n") and text.count("```") % 2 == 0 and self.others()):
            return None
        return ("message", text, joined["id"], joined["at"]) if joined else (item["type"], text, item.get("id"), at)

    def work(self, ask):
        items, usage, rounds, cuts, open_item, response, shift, begun, pauses = [], None, 0, 0, None, {}, 0, False, 0
        while True:
            hidden, calls, watch, cut, places, visible, head, now, held = {}, [], {}, None, {}, False, b"", None, None
            for line in self.up:
                held = now and self.hold(now, watch, places)
                if held:
                    break
                if not line.startswith(b"data: {"):
                    if line.startswith(b"event:"):
                        head = line
                    elif line.strip():
                        yield line
                    continue
                e = json.loads(line[6:])
                kind, at, item = e.get("type", ""), e.get("output_index", 0), e.get("item") or {}
                if kind in ("response.created", "response.in_progress"):
                    if begun and rounds:
                        continue
                    begun = True
                if kind == "response.output_item.added":
                    if item.get("type") == "function_call" and self.hidden(str(item.get("name"))):
                        hidden[at] = item
                        continue
                    if item.get("type") in ("message", "reasoning", "function_call"):
                        watch[at] = track.Text(self.asked)
                        if item["type"] == "function_call":
                            watch[at].in_code = lambda: True
                        else:
                            now = (at, item)
                    if open_item and item.get("type") == "message":
                        open_item["seam"] = Seam(open_item["text"])
                        places[at] = open_item  # goes on in the message that was cut
                        continue
                    if open_item and item.get("type") == "function_call":
                        yield self.close(open_item, open_item["text"], items)
                        open_item = None
                if at in hidden:
                    if kind == "response.output_item.done":
                        calls.append(item)
                    continue
                joined = places.get(at)
                if joined:
                    if kind == "response.output_text.delta":
                        delta = joined["seam"].feed(e.get("delta") or "")
                        if not delta:
                            continue
                        joined["more"] += delta
                        n = watch[at].feed(delta)
                        yield pack(kind, output_index=joined["at"], content_index=0, item_id=joined["id"], delta=delta)
                        if n is not None:
                            cut = ("message", joined["text"] + joined["more"][:n], joined["id"], joined["at"])
                            break
                    elif kind == "response.output_item.done":
                        if last := joined["seam"].rest():
                            joined["more"] += last
                            yield pack("response.output_text.delta", output_index=joined["at"], content_index=0, item_id=joined["id"], delta=last)
                        yield self.close(joined, joined["text"] + joined["more"], items)
                        open_item = None
                        now = None
                    if kind != "response.completed":
                        continue
                if "output_index" in e and shift:
                    e["output_index"] = at + shift
                if kind.endswith(".delta") and at in watch:
                    n = watch[at].feed(e.get("delta") or "")
                    if n is not None:
                        what = "message" if "output_text" in kind else "reasoning" if "reasoning" in kind else "call"
                        cut = (what, watch[at].text[:n], e.get("item_id"), at + shift)
                        break
                if kind == "response.output_item.done":
                    now = None
                    items.append(item)
                    visible = visible or item.get("type") == "function_call"
                if kind == "response.completed":
                    response = e.get("response") or {}
                    usage = response.get("usage") or usage
                    if calls and not visible and rounds - pauses < 5:
                        break
                    if open_item:
                        yield self.close(open_item, open_item["text"], items)
                    if rounds or calls:
                        response["output"] = items
                    yield pack(kind, response=response)
                    return
                yield (head or b"event: " + kind.encode() + b"\n") + b"data: " + json.dumps(e).encode() + b"\n\n"
            else:
                if not calls:  # the answer ended without its end; Codex tries again by itself
                    return
            self.up.close()
            rounds += 1
            before_shift, shift = shift, len(items) + 1
            more = []
            if held:
                what, text, name, at = held
                pauses += 1
                self.rest()
                self.asked_at = 0
                sent = items
                if what == "message":
                    if at not in places and not any(p["id"] == name for p in places.values()):
                        at += before_shift
                    open_item = {"id": name, "text": text, "more": "", "at": at}
                    if text.strip():
                        sent = [i for i in items if i.get("type") != "message"]
                        more = [{"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]},
                                {"type": "message", "role": "user", "content": [{"type": "input_text", "text": GO_ON}]}]
                        self.body["thinking_budget_tokens"] = 100  # it has thought already; without any thinking the whole chat would be read again
                else:
                    done = {"type": "reasoning", "id": name, "summary": [], "content": [{"type": "reasoning_text", "text": text}], "encrypted_content": ""}
                    yield pack("response.output_item.done", output_index=at + before_shift, item=done)
                    items.append(done)
                    shift = len(items) + 1
            elif cut:
                cuts += 1
                what, text, name, at = cut
                text = text.rstrip()
                print("flow: cut a repeating", what, "after", len(text), "characters", flush=True)
                self.body["chat_template_kwargs"] = {**(self.body.get("chat_template_kwargs") or {}), "enable_thinking": False}
                self.body["reasoning"] = {"effort": "none"}
                self.body.pop("thinking_budget_tokens", None)
                if what == "message":
                    open_item = {"id": name, "text": text, "more": "", "at": at}
                elif what == "reasoning":
                    done = {"type": "reasoning", "id": name, "summary": [], "content": [{"type": "reasoning_text", "text": text}], "encrypted_content": ""}
                    yield pack("response.output_item.done", output_index=at, item=done)
                    items.append(done)
                if cuts >= 2 or rounds - pauses > 5:
                    if not open_item:
                        open_item = {"id": "msg_" + uuid.uuid4().hex, "text": "", "more": "", "at": shift}
                    yield self.close(open_item, open_item["text"] + ENDED, items)
                    yield pack("response.completed", response={"id": response.get("id") or "resp_" + uuid.uuid4().hex, "object": "response",
                                                               "status": "completed", "output": items, "usage": usage or guess(self.body)})
                    notice(self.thread, "Stopped, because it was repeating itself")
                    return
                notice(self.thread, "It was repeating itself, trying again")
                if what == "message":
                    more.append({"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]})
                more.append({"type": "message", "role": "user", "content": [{"type": "input_text", "text": f"{track.HINT} You began to repeat yourself and were "
                             "stopped. Do not say again what you already said. Finish with only what is still missing, in a few words"
                             + (", then use a tool if you need one." if what != "call" else ". Do not write that long repeating content again.")}]})
                sent = items if what != "message" else [i for i in items if i.get("type") != "message"]
            else:
                sent = items
                for call in calls:
                    more += [{k: call.get(k) for k in ("type", "id", "call_id", "name", "arguments")},
                             {"type": "function_call_output", "call_id": call.get("call_id"), "output": self.reply(call)}]
            before = self.body["input"]
            self.body["input"] = before + [i for i in sent if i not in before] + more
            up = self.up = ask(self.body)
            if (getattr(up, "status", None) or getattr(up, "code", 0)) != 200:
                if not open_item:
                    open_item = {"id": "msg_" + uuid.uuid4().hex, "text": "The model could not go on.", "more": "", "at": shift}
                yield self.close(open_item, open_item["text"], items)
                yield pack("response.completed", response={"id": "resp_" + uuid.uuid4().hex, "object": "response", "status": "completed",
                                                           "output": items, "usage": usage or guess(self.body)})
                return

    @staticmethod
    def close(item, text, items):
        done = {"type": "message", "id": item["id"], "role": "assistant", "status": "completed", "content": [{"type": "output_text", "text": text, "annotations": []}]}
        items.append(done)
        return pack("response.output_item.done", output_index=item["at"], item=done)
