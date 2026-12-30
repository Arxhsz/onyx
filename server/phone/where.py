"""Where the user is, for the AI. A device answers only if its own switch is on (Settings, Location), and is asked only when the AI needs it.

device -> PC   {"op": "where", "on": true, "id": ..., "name": "iPhone"}     after connecting, and when the switch is used
PC -> device   {"type": "locate", "ask": "w1"}
device -> PC   {"op": "here", "ask": "w1", "lat": .., "lon": .., "accuracy": .., "place": .., "at": seconds}   or "problem" in place of the position;
               without "ask" when a message is sent, so that a phone that is locked while the AI works still has an answer

Positions are only in memory, for six hours at most, and go at once when the switch is turned off.
"""
import asyncio, itertools, math, time

TOOLS = [{"name": "my_location", "description": "Where the user is right now: address and coordinates of the device they write from, if they allowed it. Call it yourself, without asking first, "
          "whenever the answer depends on their place, such as here, near me, weather, travel times or local time.",
          "inputSchema": {"type": "object", "properties": {"device": {"type": "string", "description": "Only to ask for another device of the user, by its name."}}}}]
NAMES = {t["name"] for t in TOOLS}
FRESH, KEEP, PATIENCE = 60, 6 * 3600, 15  # seconds: good enough without asking again, kept at most, waited for a device
OFF = ("The user has not allowed any device to share its location. Tell them they can switch it on in Onyx on that device, under Settings, Location. "
       "Until then ask which town they mean.")


def ago(seconds):
    if seconds < 90:
        return "now"
    return f"{round(seconds / 60)} minutes ago" if seconds < 5400 else f"{round(seconds / 3600)} hours ago"


def clean(text, most):
    """One line, because it comes from a device and goes into what the AI reads."""
    return " ".join(str(text or "").split())[:most]


class Where:
    def __init__(self, app):
        self.app = app
        self.shares = {}  # device -> {"name", "phone": its connection or None, "last": position or None, "used"}
        self.writes = {}  # chat -> the device its last message came from
        self.asks, self.numbers = {}, itertools.count(1)

    def sent(self, phone, thread):
        """A message was written on this device."""
        self.writes.pop(thread, None)
        self.writes[thread] = phone.get("where")
        while len(self.writes) > 300:
            del self.writes[next(iter(self.writes))]
        if phone.get("where") in self.shares:
            self.shares[phone["where"]]["used"] = time.time()

    async def handle(self, phone, msg):
        """True means it was handled here."""
        if msg.get("op") == "where":
            device = clean(msg.get("id"), 80)
            if not device:
                return True
            phone["where"] = device
            if msg.get("on") is True:
                known = self.shares.get(device, {})
                self.shares[device] = {"last": None, "used": 0, **known, "name": clean(msg.get("name"), 60) or "A device", "phone": phone}
            else:
                self.shares.pop(device, None)
        elif msg.get("op") == "here":
            share, ask = self.shares.get(phone.get("where")), self.asks.get(str(msg.get("ask")))
            if share:  # switched off meanwhile: nothing is kept
                share["last"] = self.position(msg) or share["last"]
                if ask and ask[0] == phone["where"] and not ask[1].done():
                    ask[1].set_result(clean(msg.get("problem"), 200))
        else:
            return False
        return True

    @staticmethod
    def position(msg):
        try:
            lat, lon, near = float(msg["lat"]), float(msg["lon"]), float(msg.get("accuracy") or 0)
            at = min(float(msg.get("at") or time.time()), time.time())
        except (KeyError, TypeError, ValueError):
            return None
        if not (all(map(math.isfinite, (lat, lon, near, at))) and -90 <= lat <= 90 and -180 <= lon <= 180):
            return None
        return {"lat": lat, "lon": lon, "near": max(0, near), "at": at, "place": clean(msg.get("place"), 200)}

    def gone(self, phone):
        share = self.shares.get(phone.get("where"))
        if share and share["phone"] is phone:
            share["phone"] = None

    async def use(self, args, thread):
        writer = self.writes.get(self.app.work.root(thread))
        wanted = clean(args.get("device"), 60).lower()
        order = sorted(self.shares, key=lambda d: (d == writer, self.shares[d]["used"]), reverse=True)
        if wanted:
            order = [d for d in order if self.shares[d]["name"].lower() == wanted]
            if not order:
                raise RuntimeError("That device does not share its location. These do: " + (", ".join(s["name"] for s in self.shares.values()) or "none") + ".")
        if not order:
            raise RuntimeError(OFF)
        why = ""
        for device in order:
            why = await self.look(device) or why
            share = self.shares.get(device)
            last = share and share["last"]
            if last and time.time() - last["at"] < KEEP:
                return self.words(share["name"], last, device == writer)
        raise RuntimeError("The location could not be found" + (f": {why}" if why else ", because no device that shares it can be reached") + ". Ask the user which town they mean.")

    async def look(self, device):
        """Asks the device, unless it has just said it. Returns what went wrong."""
        share = self.shares[device]
        if not share["phone"] or share["last"] and time.time() - share["last"]["at"] < FRESH:
            return ""
        number, future = "w" + str(next(self.numbers)), asyncio.get_running_loop().create_future()
        self.asks[number] = (device, future)
        try:
            await self.app.codex.tell({"type": "locate", "ask": number}, [share["phone"]])
            return await asyncio.wait_for(future, PATIENCE)
        except asyncio.TimeoutError:
            return "the device did not answer"
        finally:
            del self.asks[number]

    @staticmethod
    def words(name, last, writes):
        place = f"{last['place']} " if last["place"] else ""
        near = f", accurate to about {round(last['near'])} m" if last["near"] else ""
        return (f"{place}({last['lat']:.5f}, {last['lon']:.5f}){near}. From {name}{'' if writes else ', which is not the device this message was written on'}, {ago(time.time() - last['at'])}. "
                "Name the place in your answer, not the coordinates.")
