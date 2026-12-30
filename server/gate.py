"""Whose turn it is on the model. It answers one request at a time, so up to CHATS chats take turns and more than that wait until one of them is
through. The chat that has had the least goes first, so that one with many sub-agents cannot push the others aside. A long prompt
is read in pieces (engines/polystrata/turns.py), and between them others may go first. (The engine's own way to answer several at once, --batch, stood still as soon as one chat was read while another
was answered.) A chat that the user put first goes before the others. A chat can also be paused by its user: it gives the model to others and goes on later where it was."""
import itertools, threading, time

CHATS = 3       # chats that take turns
LATELY = 300    # seconds of work that count when it is decided whose turn it is
STAYS = 15      # seconds that a chat can come back into the turns at once, after it ran a command
TURN = 30       # seconds of reading after which any other chat may go first; a much shorter request may at once
WRITING = 45    # seconds of writing after which another chat may go first


SMALL = "onyx-small"  # the name under which Onyx itself asks something short, such as a title


class Gate:
    def __init__(self, most=1):
        self.most, self.change, self.numbers = most, threading.Condition(), itertools.count()
        self.inside, self.waiting = {}, {}  # number -> {"thread", "size", "since", "turns"}
        self.belongs, self.paused, self.worked = {}, set(), []  # sub-agent -> its chat; chats; (chat, seconds, when)
        self.first = set()  # chats that the user put first: they go in before all others and give way to none of them
        self.letters = 3.8  # of a request for each token; learned from every answer
        self.round = {}  # the chats that take turns -> when they were last seen

    def chat(self, thread):
        return self.belongs.get(thread, thread)

    def is_paused(self, thread):
        return bool(thread) and self.chat(thread) in self.paused

    def pause(self, chat, on):
        with self.change:
            (self.paused.add if on else self.paused.discard)(chat)
            self.change.notify_all()

    def put_first(self, chats):
        with self.change:
            self.first = set(chats)
            self.change.notify_all()

    def is_first(self, thread):
        return self.chat(thread) in self.first

    def family(self, helpers):
        with self.change:
            self.belongs = dict(helpers)
            self.change.notify_all()

    def had(self, chat, now):
        """Seconds of the model that a chat has had lately."""
        self.worked = [w for w in self.worked if now - w[2] < LATELY]
        return sum(w[1] for w in self.worked if w[0] == chat) + sum(now - j["since"] for j in self.inside.values() if self.chat(j["thread"]) == chat)

    def ready(self, now):
        """The waiting requests of the chats that take turns. The caller holds the lock."""
        here = {self.chat(j["thread"]) for j in [*self.inside.values(), *self.waiting.values()]} - self.paused
        self.round = {c: now if c in here else seen for c, seen in self.round.items() if c in here or c not in self.paused and now - seen < STAYS}
        for job in self.waiting.values():
            chat = self.chat(job["thread"])
            if chat in here and chat not in self.round and (chat in self.first or chat == SMALL or len(here & self.round.keys()) < CHATS):
                self.round[chat] = now
        return {n: j for n, j in self.waiting.items() if self.chat(j["thread"]) in self.round and not self.is_paused(j["thread"])}

    def next(self):
        """The number of the request that goes in next. The caller holds the lock."""
        now = time.monotonic()
        ready = self.ready(now)
        if not ready or len(self.inside) >= self.most:
            return None
        return min(ready, key=lambda n: (not self.is_first(ready[n]["thread"]), self.had(self.chat(ready[n]["thread"]), now), n))

    def give_way(self, number, writing):
        """Whether the request inside should let another chat go first now, or is paused. Every time it did, its next turn is longer, so that
        two long chats do not only change places."""
        with self.change:
            job, now = self.inside.get(number), time.monotonic()
            if not job:
                return False
            if self.is_paused(job["thread"]):
                return True
            others = [j for j in self.ready(now).values() if self.chat(j["thread"]) != self.chat(job["thread"])]
            if self.is_first(job["thread"]):
                others = [j for j in others if self.is_first(j["thread"])]
            elif any(self.is_first(j["thread"]) for j in others):
                return True
            lasted, longer = now - job["since"], 1 + job["turns"]
            if writing:
                others = [j for j in others if j["thread"] != SMALL]  # not worth breaking into an answer
                return bool(others) and lasted > WRITING * longer
            return any(j["size"] * 2 < job["size"] or lasted > TURN * longer for j in others)

    def swap(self, number, gone=lambda: False):
        """Lets others go first, and comes back under the same number. False when the one who asked went away."""
        job = self.leave(number)
        return bool(job) and self.enter(job["thread"], job["size"], gone, turns=job["turns"] + 1, number=number, part=job.get("part")) is not None

    def enter(self, thread, size=0, gone=lambda: False, wait=1.0, turns=0, number=None, part=None):
        """Waits for the model and returns a number; None when the one who asked went away. Between looks it calls gone()."""
        number = next(self.numbers) if number is None else number
        with self.change:
            self.waiting[number] = {"thread": thread, "size": size, "since": time.monotonic(), "turns": turns, "part": part}
            try:
                while self.next() != number:
                    self.change.wait(wait)
                    self.change.release()  # gone() may take a moment, or write to a slow line
                    try:
                        left = gone()
                    finally:
                        self.change.acquire()
                    if left:
                        return None
                self.inside[number] = {**self.waiting[number], "since": time.monotonic()}
                return number
            finally:
                del self.waiting[number]
                self.change.notify_all()

    def leave(self, number):
        with self.change:
            job = self.inside.pop(number, None)
            if job:
                now = time.monotonic()
                self.worked.append((self.chat(job["thread"]), now - job["since"], now))
            self.change.notify_all()
            return job

    def state(self, slots=()):
        """For every chat what its request does: waiting, or how far it is read. `slots` is what the model server says about itself."""
        with self.change:
            inside = {j["thread"]: j for j in self.inside.values()}
            out = {j["thread"]: {"threadId": j["thread"], "waits": True} for j in self.waiting.values()
                   if not self.is_paused(j["thread"]) and j["thread"] not in inside}
        slot = next((s for s in slots if s.get("is_processing")), None)
        if len(inside) == 1 and slot:
            (thread, job), (asked, new) = next(iter(inside.items())), (slot.get("n_prompt_tokens") or 0, slot.get("prefill_total") or 0)
            read, whole = job["part"] or (0, 0)
            if "phase" not in slot:  # llama-server only says how much it has read, not how much there is
                whole = int(job["size"] / self.letters)
                if whole > 1500 and not (slot.get("next_token") or [{}])[0].get("n_decoded"):
                    out[thread] = {"threadId": thread, "percent": min(99, 100 * asked // whole)}
            if slot.get("phase") == "prefilling" and (new > 3000 or whole > asked or read):
                out[thread] = {"threadId": thread, "percent": min(99, 100 * max(read, asked - new + (slot.get("prefill_done") or 0)) // max(1, whole, asked))}
        out.pop(SMALL, None)
        return list(out.values())
