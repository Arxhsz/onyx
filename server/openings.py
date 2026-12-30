"""Lets the model read the beginning that every new chat shares before the first message arrives.

Reading those 3,000 to 6,000 tokens takes 25 to 40 seconds on this PC, and that was nearly all of the wait for a first answer. The model
server keeps what it has read, so a chat that begins the same way starts in half a second. Kept on disk is only that beginning (tools, rules,
the user's own settings), never a message.
"""
import http.client, json, os, sys, threading, urllib.parse

import modes, track

sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), "phone"))
import private

HELLO = {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "Hi"}]}


class Openings:
    def __init__(self, upstream, path):
        self.upstream, self.path, self.lock, self.going, self.line = upstream, path, threading.Lock(), None, None
        self.model = None
        self.both = False  # whether the other kind of chat was read ahead too
        try:
            with open(path, encoding="utf-8") as f:
                self.kept = json.load(f)
        except (OSError, ValueError):
            self.kept = {}

    @staticmethod
    def key(kind, think):
        return f"{kind}-{think or 'any'}"

    def keep(self, body, think):
        """Called with the finished request of every message; only the first one of a chat shows the beginning."""
        items = body.get("input")
        if not body.get("tools") or not isinstance(items, list) or not items or any(i.get("type", "message") != "message" or i.get("role") == "assistant" for i in items):
            return
        said = json.dumps(items) + (body.get("instructions") or "")
        if "on the user's Mac" in said or modes.TEMPORARY in said:  # another computer's chat, or one with a line of its own
            return
        at = track.begins(items)
        if at != len(items) - 1 or sum(i.get("role") == "user" for i in items) > 2:
            return
        same = {k: v for k, v in body.items() if k not in ("previous_response_id", "prompt_cache_key", "client_metadata", "tool_choice")}
        key, same["input"] = self.key(modes.kind(self.upstream), think), items[:at]
        with self.lock:
            if self.kept.get(key) == same:
                return
            self.kept[key] = same
            private.write(self.path, json.dumps(self.kept, ensure_ascii=False))

    def ready(self, think):
        """Starts reading for the model that is loaded, unless it works on something."""
        modes.seen["at"] = 0  # another model may have been loaded this second
        kind = modes.kind(self.upstream)
        if modes.seen.get("path") != self.model:  # it remembers nothing of what the one before has read
            self.model, self.both = modes.seen.get("path"), False
        body = self.kept.get(self.key(kind, think if kind == "chat" else None))
        other = self.kept.get(self.key("coding" if kind == "chat" else "chat", think if kind != "chat" else None)) if modes.light() and not self.both and modes.shared(self.upstream) else None
        with self.lock:
            if not body or self.going or self.busy():
                return False
            where = urllib.parse.urlsplit(self.upstream)
            self.going = http.client.HTTPConnection(where.hostname, where.port, timeout=300)
        threading.Thread(target=self.read, args=(self.going, body, other), daemon=True).start()
        return True

    def busy(self):
        try:
            c = http.client.HTTPConnection(urllib.parse.urlsplit(self.upstream).netloc, timeout=3)
            c.request("GET", "/slots")
            return any(s.get("is_processing") for s in json.load(c.getresponse()))
        except (OSError, ValueError, AttributeError, http.client.HTTPException):
            return True

    def slots(self):
        try:
            c = http.client.HTTPConnection(urllib.parse.urlsplit(self.upstream).netloc, timeout=3)
            c.request("GET", "/slots")
            return json.load(c.getresponse())
        except (OSError, ValueError, http.client.HTTPException):
            return []

    def slot(self):
        """What the model server is doing: tokens of the whole prompt, how many of them it knew, how many it has read since. None when it does not read."""
        try:
            c = http.client.HTTPConnection(urllib.parse.urlsplit(self.upstream).netloc, timeout=3)
            c.request("GET", "/slots")
            slot = next((s for s in json.load(c.getresponse()) if s.get("is_processing")), None)
            if not slot or slot.get("queued_requests") or slot.get("phase") != "prefilling" or not slot.get("prefill_total"):
                return None
            whole = slot.get("n_prompt_tokens") or 0
            return whole, max(0, whole - slot["prefill_total"]), slot.get("prefill_done") or 0
        except (OSError, ValueError, AttributeError, http.client.HTTPException):
            return None

    def reading(self, chat):
        """How far the model is with reading `chat` before its first word. Empty when that is short, or done."""
        try:
            c = http.client.HTTPConnection(urllib.parse.urlsplit(self.upstream).netloc, timeout=3)
            c.request("GET", "/slots")
            slot = next((s for s in json.load(c.getresponse()) if s.get("is_processing")), None)
            if not slot or not chat or self.going or (slot.get("next_token") or [{}])[0].get("n_decoded"):
                return {}
            if "prefill_total" in slot:  # PolyStrata
                if slot.get("phase") != "prefilling":
                    return {}
                whole, read = slot.get("n_prompt_tokens") or 0, slot.get("prefill_done") or 0
                known = max(0, whole - (slot["prefill_total"] or 0))
            else:
                whole, known, read = (slot.get(k) or 0 for k in ("n_prompt_tokens", "n_prompt_tokens_cache", "n_prompt_tokens_processed"))
            return {"threadId": chat, "percent": min(99, 100 * (known + read) // whole)} if whole - known > 3000 else {}
        except (OSError, ValueError, AttributeError, http.client.HTTPException):
            return {}

    def read(self, connection, body, other=None):
        done = False
        try:
            connection.connect()
            self.line = connection.sock  # http.client lets go of it once the answer begins
            connection.request("POST", "/v1/responses", json.dumps({**body, "input": body["input"] + [HELLO], "stream": True, "max_output_tokens": 1}),
                               {"Content-Type": "application/json"})
            connection.getresponse().read()
            done = self.going is connection
        except (OSError, ValueError, AttributeError, http.client.HTTPException):
            pass  # a message came first, or the server went away
        finally:
            with self.lock:
                if self.going is connection:
                    self.going = None
            connection.close()
        if done and other and not self.busy():  # the engine keeps both in memory: changing between chat and coding then takes no time
            with self.lock:
                if self.going:
                    return
                where, self.both = urllib.parse.urlsplit(self.upstream), True
                self.going = connection = http.client.HTTPConnection(where.hostname, where.port, timeout=300)
            self.read(connection, other)

    def finish(self, body):
        """The model's answer to a small request of our own, or None when it is busy or a real message came first."""
        where = urllib.parse.urlsplit(self.upstream)
        with self.lock:
            if self.going or self.busy():
                return None
            self.going = connection = http.client.HTTPConnection(where.hostname, where.port, timeout=300)
        try:
            connection.connect()
            self.line = connection.sock
            connection.request("POST", "/v1/responses", json.dumps(body), {"Content-Type": "application/json"})
            reply = connection.getresponse()
            return json.loads(reply.read()) if reply.status == 200 else None
        except (OSError, ValueError, AttributeError, http.client.HTTPException):
            return None
        finally:
            with self.lock:
                if self.going is connection:
                    self.going = None
            connection.close()

    def stop(self):
        """A real message goes first. The model server keeps what was read until now."""
        with self.lock:
            connection, line, self.going, self.line = self.going, self.line, None, None
        if connection and line:
            try:
                line.shutdown(2)
            except OSError:
                pass
