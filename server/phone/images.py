"""Pictures made on this PC with FLUX.2 klein 4B: one at a time, with progress, previews and edits.

The graphics card holds either a chat model or this one, so the chat model is unloaded first and
comes back when a chat needs it or a few minutes after the last picture.
"""
import asyncio, json, os, re, secrets, subprocess, sys, time

import edits

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SD = os.path.join(ROOT, "sd-cuda", "sd-cli.exe")  # the build for the graphics card; the one in "sd" only uses the processor
MODEL = os.path.join(os.path.expanduser("~"), "models", "flux2-klein-4b")
FILES = {"--diffusion-model": "flux-2-klein-4b-Q6_K.gguf", "--llm": "Qwen3-4B-UD-Q4_K_XL.gguf", "--vae": "flux2-vae.safetensors"}
CHECKED = [os.path.join(MODEL, "checked.txt")]
try:  # what the setup page got; it checks every download itself
    with open(os.environ.get("ONYX_CONFIG") or os.path.join(ROOT, "onyx.json"), encoding="utf-8") as found:
        FILES, CHECKED = json.load(found)["image"]["files"], []  # whole paths, which os.path.join leaves as they are
except (OSError, ValueError, KeyError):
    pass
SHAPES = {"square": (1024, 1024), "portrait": (832, 1216), "landscape": (1216, 832)}
STEPS, KEEP = 4, 180  # seconds the chat model stays away after a picture, in case another follows


def use(files):
    """Another picture model, from the next picture on."""
    global FILES, CHECKED
    FILES, CHECKED = files, []


def ready():
    """checked.txt is written once the finished downloads match their published hashes."""
    return all(os.path.exists(os.path.join(MODEL, f)) for f in [SD, *FILES.values(), *CHECKED])


def place(x, y):
    """Where a comment sits, in words the model understands."""
    row = "top" if y < 1 / 3 else "bottom" if y > 2 / 3 else "middle"
    side = "left" if x < 1 / 3 else "right" if x > 2 / 3 else "center"
    return "in the center" if (row, side) == ("middle", "center") else f"at the {row} {side}"


def sheet(pictures):
    """Several example pictures side by side as one. The model enlarges every picture it gets, so three alone would take minutes longer."""
    if len(pictures) == 1:
        return pictures[0]
    high, gap = 640, 24
    row = []
    for picture in pictures:
        wide = max(1, round(picture.width * high / picture.height))
        picture = picture.resize((wide, high), edits.Image.LANCZOS)
        if wide > 900:  # a very wide one is shown smaller, never cut
            picture = picture.resize((900, round(high * 900 / wide)), edits.Image.LANCZOS)
        row.append(picture)
    whole = edits.Image.new("RGB", (sum(p.width for p in row) + gap * (len(row) + 1), high), "white")
    x = gap
    for picture in row:
        whole.paste(picture, (x, (high - picture.height) // 2))
        x += picture.width + gap
    return whole


def with_examples(prompt, seen, number):
    """The request with what was found on the web. The example pictures are image `number`, side by side in the order of `seen`."""
    shown = [t for t in seen if t["picture"]]
    notes = [f"{t['query']}: {t['looks']}" for t in seen]
    if len(shown) == 1:
        notes.append(f"Image {number} shows what {shown[0]['query']} looks like")
    elif shown:
        notes.append(f"Image {number} is a sheet with {len(shown)} separate example photos, from left to right: " + ", ".join(t["query"] for t in shown))
    if shown:
        notes.append("The examples only show what these things look like. Do not copy their backgrounds or layout" +
                     (", and put everything together into one single scene, not side by side" if len(shown) > 1 else ""))
    return ". ".join(t.strip().rstrip(".") for t in [prompt, *notes] if t.strip()) + "."


def edit_prompt(prompt, marks):
    changes = [f"{place(m['x'], m['y'])} of the image, {m['text']}" for m in marks]
    wanted = ". ".join(filter(None, ["; ".join(changes), prompt]))
    return f"Edit this image: {wanted}. Keep everything else exactly the same."


class Studio:
    def __init__(self, folder, uploads, tell, busy, unload, reload, look=None):
        self.folder, self.uploads = folder, uploads
        self.tell, self.busy, self.unload, self.reload = tell, busy, unload, reload
        self.look = look  # finds out on the web what something looks like; see lookup.py
        self.queue, self.job, self.proc, self.worker, self.away = [], None, None, None, False
        self.index = os.path.join(folder, "pictures.json")
        try:
            with open(self.index, encoding="utf-8") as f:
                saved = json.load(f)
        except (FileNotFoundError, ValueError):
            saved = {}
        self.pictures, self.times = saved.get("pictures", []), saved.get("times", {})

    def save(self):
        os.makedirs(self.folder, exist_ok=True)
        with open(self.index + ".new", "w", encoding="utf-8") as f:
            json.dump({"pictures": self.pictures, "times": self.times}, f)
        os.replace(self.index + ".new", self.index)

    def file(self, name):
        """A picture or preview by id; ids are checked so no other file can be asked for."""
        if not re.fullmatch(r"[0-9a-f]{12}(-preview|-source)?", name):
            return None
        path = os.path.join(self.folder, name + ".png")
        return path if os.path.isfile(path) else None

    def state(self):
        jobs = ([self.job] if self.job else []) + self.queue
        known = {p["id"] for p in self.pictures}

        def shown(p):  # "from" is the picture that was sent along or changed
            own = self.file(p["id"] + "-source")
            return {**p, "from": p["id"] + "-source" if own else p["parent"] if p.get("parent") in known else None}
        return {"type": "images", "ready": ready(), "pictures": [shown(p) for p in self.pictures[-200:]],
                "jobs": [shown({k: j[k] for k in ("id", "prompt", "parent", "marks", "width", "height", "percent", "stage", "preview", "looked")})
                         for j in jobs]}

    async def add(self, msg, item=None):
        """item is a picture from the library to start from; its path comes from this server, never from a device."""
        if not ready():
            raise RuntimeError("The image model is not on this PC yet.")
        if len(self.queue) >= 5:
            raise RuntimeError("Five pictures are already waiting.")
        prompt = str(msg.get("prompt", "")).strip()[:2000]
        marks = [{"x": min(1.0, max(0.0, float(m["x"]))), "y": min(1.0, max(0.0, float(m["y"]))), "text": str(m["text"]).strip()[:300]}
                 for m in msg.get("marks", [])[:12] if str(m.get("text", "")).strip()]
        parent, source = msg.get("parent"), None
        width, height = SHAPES.get(msg.get("shape"), SHAPES["square"])
        if parent:
            old = next((p for p in self.pictures if p["id"] == parent), None)
            if not old:
                raise RuntimeError("That picture is gone.")
            source = self.file(parent)
        elif item or msg.get("source"):
            source = item["path"] if item else os.path.join(self.uploads, os.path.basename(str(msg["source"])))
            if not os.path.isfile(source):
                raise RuntimeError("That picture did not arrive. Add it again.")
        name = secrets.token_hex(6)
        if source:
            start = await asyncio.to_thread(edits.upright, source)
            width, height = edits.size_for(start.size)
        if not prompt and not marks:
            raise RuntimeError("Describe the picture first.")
        if source and not parent:  # what was sent stays visible beside the request
            await asyncio.to_thread(self.keep, start, name)
        self.queue.append({"id": name, "prompt": prompt, "parent": parent, "marks": marks, "source": source,
                           "width": width, "height": height, "percent": 0, "stage": "Waiting", "preview": 0, "looked": None,
                           "added": time.time()})
        await self.tell(self.state())
        if not self.worker or self.worker.done():
            self.worker = asyncio.create_task(self.work())

    def keep(self, picture, name):
        os.makedirs(self.folder, exist_ok=True)
        small = picture.convert("RGB")
        small.thumbnail((900, 900))
        small.save(os.path.join(self.folder, name + "-source.png"))

    def forget(self, name):
        """The sent picture of a request that came to nothing."""
        path = self.file(name + "-source")
        if path and not any(p["id"] == name for p in self.pictures):
            os.remove(path)

    async def cancel(self, name):
        if any(j["id"] == name for j in self.queue):
            self.forget(name)
        self.queue = [j for j in self.queue if j["id"] != name]
        if self.job and self.job["id"] == name:
            self.job["stopped"] = True
            if self.proc and self.proc.returncode is None:
                self.proc.kill()
        await self.tell(self.state())

    async def remove(self, name):
        """Leaves the app, but the file is kept in a 'removed' folder on the PC."""
        path = self.file(name)
        self.pictures = [p for p in self.pictures if p["id"] != name]
        if path:
            os.makedirs(os.path.join(self.folder, "removed"), exist_ok=True)
            os.replace(path, os.path.join(self.folder, "removed", name + ".png"))
            if source := self.file(name + "-source"):
                os.replace(source, os.path.join(self.folder, "removed", name + "-source.png"))
        self.save()
        await self.tell(self.state())

    async def work(self):
        while True:
            while self.queue:
                self.job = self.queue.pop(0)
                try:
                    await self.make(self.job)
                except Exception as e:  # shown on the phone; the next picture still gets its turn
                    if not self.job.get("stopped"):
                        await self.tell({"type": "imageFailed", "id": self.job["id"], "message": str(e) or type(e).__name__})
                finally:
                    preview = self.file(self.job["id"] + "-preview")
                    if preview:
                        os.remove(preview)
                    self.forget(self.job["id"])
                    self.job = None
                await self.tell(self.state())
            for _ in range(KEEP):
                if self.queue or not self.away:
                    break
                await asyncio.sleep(1)
            if not self.queue:
                await self.bring_back()
                if not self.queue:
                    return

    async def bring_back(self):
        if self.away:
            self.away = False
            await self.reload()

    async def update(self, job, percent, stage):
        percent = max(job["percent"], min(99, int(percent)))
        if (percent, stage) != (job["percent"], job["stage"]):
            job.update(percent=percent, stage=stage)
            await self.tell({"type": "imageJob", "id": job["id"], "percent": percent, "stage": stage, "preview": job["preview"]})

    async def wait(self, job):
        while self.busy() and not job.get("stopped"):
            await self.update(job, 0, "Waiting for your chat to finish")
            await asyncio.sleep(1)

    async def look_up(self, job):
        """What the request means, from the web. Needs the chat model, so a change right after another picture goes without."""
        if not self.look or not job["prompt"] or (self.away and job["source"]):
            return []
        await self.update(job, 0, "Reading your request")
        try:
            await self.bring_back()

            async def tell(names):
                job["looked"] = ", ".join(names)
                await self.update(job, 0, "Looking up " + job["looked"][:60])
                await self.tell(self.state())
            seen = await self.look(job["prompt"], tell)
        except Exception as e:  # then it is drawn from the words alone
            print("picture lookup failed:", type(e).__name__, str(e)[:200], flush=True)
            seen = []
        job["looked"] = ", ".join(t["query"] for t in seen) or None
        return seen

    async def make(self, job):
        await self.wait(job)
        if job.get("stopped"):
            return
        seen = await self.look_up(job)
        await self.wait(job)
        if job.get("stopped"):
            return
        await self.update(job, 1, "Getting ready")
        if not self.away:
            self.away = True
            await self.unload()
        if job.get("stopped"):
            return
        os.makedirs(self.folder, exist_ok=True)
        out, preview = (os.path.join(self.folder, job["id"] + end + ".png") for end in ("", "-preview"))
        sample, shown = None, [t["picture"] for t in seen if t["picture"]]
        if shown:
            sample = os.path.join(self.folder, job["id"] + "-sample.png")
            await asyncio.to_thread(lambda: sheet(shown).save(sample))
        if job["source"]:
            prompt = edit_prompt(job["prompt"], job["marks"])
            if seen:
                prompt = with_examples(prompt.replace("Edit this image:", "Edit image 1:", 1), seen, 2) + \
                    " Unless asked to remove or replace something, every person, animal and object of image 1 stays visible in its place, and new things go into free space beside them."
        else:
            prompt = with_examples(("Create a new picture: " if sample else "") + job["prompt"], seen, 1) if seen else job["prompt"]
        command = [SD, "-p", prompt, "-o", out, "-W", str(job["width"]), "-H", str(job["height"]), "--steps", str(STEPS),
                   "--cfg-scale", "1", "--sampling-method", "euler", "-s", str(secrets.randbelow(2**31)), "--attn-type", "diffusion=flash",
                   "--offload-to-cpu", "--preview", "proj", "--preview-path", preview, "--preview-interval", "1"]
        for flag, name in FILES.items():
            command += [flag, os.path.join(MODEL, name)]
        before = start = None
        if job["source"]:
            before, start = await asyncio.to_thread(edits.upright, job["source"]), os.path.join(self.folder, job["id"] + "-start.png")
            await asyncio.to_thread(before.save, start)
            command += ["-r", start]
        if sample:
            command += ["-r", sample]
        extra = bool(sample) + bool(job["source"])
        kind = "new" if not extra else "edit" if extra == 1 else f"edit{extra}"
        job["kind"] = kind
        expect = self.times.get(kind, {"start": 25, "step": 17 + 33 * extra, "end": 13})  # seconds, learned from earlier pictures
        began = time.time()
        self.proc = await asyncio.create_subprocess_exec(*command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                                         creationflags=subprocess.CREATE_NO_WINDOW)
        steps, marks, log = 0, [began], ""

        async def read():
            nonlocal steps, log
            while data := await self.proc.stdout.read(4096):
                log = (log + data.decode("utf-8", "replace"))[-6000:]
                # "| 2/4 - 21.3s/it"; loading bars count tensors, so only totals equal to the step count matter
                for done in re.findall(rf"\|\s*(\d+)/{STEPS}\s+-", log):
                    if int(done) > steps:
                        steps = int(done)
                        marks.append(time.time())

        reader = asyncio.create_task(read())
        full = expect["start"] + STEPS * expect["step"] + expect["end"]
        try:
            while not reader.done():
                await asyncio.wait([reader], timeout=0.5)
                since = time.time() - marks[-1]
                if steps == 0:  # loading and reading the prompt, then the first step
                    span, base = expect["start"] + expect["step"], 0
                elif steps < STEPS:
                    span, base = expect["step"], expect["start"] + steps * expect["step"]
                else:
                    span, base = expect["end"], expect["start"] + STEPS * expect["step"]
                if os.path.exists(preview) and steps > job["preview"]:
                    job["preview"] = steps
                share = base + span * min(0.97, since / max(span, 1))
                await self.update(job, 1 + 98 * share / full,
                                  "Finishing" if steps == STEPS else "Drawing" if since > expect["start"] or steps else "Getting ready")
            await self.proc.wait()
        finally:
            if self.proc.returncode is None:
                self.proc.kill()
            for path in (start, sample):
                if path and os.path.exists(path):
                    os.remove(path)
        if job.get("stopped"):
            if os.path.exists(out):
                os.remove(out)
            return
        if self.proc.returncode or not os.path.exists(out):
            print("picture failed:", log[-2000:])
            raise RuntimeError("The picture could not be made. " + next((x.strip() for x in reversed(log.splitlines()) if "[E]" in x), "")[-160:])
        if len(marks) == STEPS + 1:
            step = (marks[-1] - marks[1]) / (STEPS - 1)
            self.times[kind] = {"start": max(1, marks[1] - began - step), "step": step, "end": max(1, time.time() - marks[-1])}
        if before:  # only what changed goes onto the original
            def finish():
                with edits.Image.open(out) as im:
                    picture, share = edits.merge(before, im, job["marks"])
                picture.save(out)
                return picture.size, share
            try:
                (job["width"], job["height"]), share = await asyncio.to_thread(finish)
                print("picture edit: changed", round(share * 100), "%", flush=True)
            except (OSError, ValueError, ArithmeticError) as e:  # the model's own version is still a good answer
                print("picture edit kept whole:", type(e).__name__, e, flush=True)
        self.pictures.append({"id": job["id"], "prompt": job["prompt"], "parent": job["parent"], "marks": job["marks"], "looked": job["looked"],
                              "width": job["width"], "height": job["height"], "created": time.time(),
                              "seconds": round(time.time() - began)})
        self.save()
        await self.tell({"type": "imageDone", "id": job["id"]})
