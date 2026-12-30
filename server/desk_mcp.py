"""Local MCP server for Codex: documents, screen, speech and pictures. Heavy work runs only when called."""
import base64, ctypes, io, json, os, subprocess, sys, tempfile, time

ROOT, HOME = os.path.dirname(os.path.abspath(__file__)), os.path.expanduser("~")
WHISPER = os.path.join(HOME, "models", "faster-whisper-small")
WHISPER = WHISPER if os.path.isdir(WHISPER) else "small"  # then it is fetched on the first use
SD_EXE = os.path.join(ROOT, "sd", "sd-cli.exe")
SD_MODEL = os.path.join(HOME, "models", "sd-turbo", "sd_turbo-f16-q8_0.gguf")
PICTURES = os.path.join(HOME, "codex-workspace", "images")
LIMIT = 20000  # Codex cuts tool output at 24000 bytes
NO_WINDOW = subprocess.CREATE_NO_WINDOW


def text(s):
    return {"type": "text", "text": s}


def picture(img, width=1600):
    img = img.convert("RGB")
    img.thumbnail((width, width))
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return {"type": "image", "mimeType": "image/png", "data": base64.b64encode(buf.getvalue()).decode()}


def extract(path):
    ext = os.path.splitext(path)[1].lower()
    if ext == ".pdf":
        from pypdf import PdfReader
        return "\n".join(f"--- page {i} ---\n{p.extract_text() or '(no text: ask for this page number to see it)'}"
                         for i, p in enumerate(PdfReader(path).pages, 1))
    if ext == ".docx":
        import docx
        d = docx.Document(path)
        rows = [" | ".join(c.text for c in r.cells) for t in d.tables for r in t.rows]
        return "\n".join([p.text for p in d.paragraphs] + rows)
    if ext in (".xlsx", ".xlsm"):
        import openpyxl
        out = []
        for ws in openpyxl.load_workbook(path, read_only=True, data_only=True):
            out.append(f"--- sheet {ws.title} ---")
            out += [" | ".join("" if v is None else str(v) for v in r) for r in ws.iter_rows(values_only=True)]
        return "\n".join(out)
    if ext == ".pptx":
        from pptx import Presentation
        out = []
        for i, slide in enumerate(Presentation(path).slides, 1):
            out.append(f"--- slide {i} ---")
            out += [s.text_frame.text for s in slide.shapes if s.has_text_frame]
            out += [" | ".join(c.text for c in r.cells) for s in slide.shapes if s.has_table for r in s.table.rows]
        return "\n".join(out)
    raise ValueError("Supported: pdf, docx, xlsx, xlsm, pptx. Read other text files with a shell command.")


def local_file(path):
    # These tools run outside the sandbox without asking, so never let them reach a URL or a network share
    full = os.path.realpath(path) if not path.startswith(("\\\\", "//")) and "://" not in path else ""
    if full[1:3] != ":\\" or ctypes.windll.kernel32.GetDriveTypeW(full[:3]) == 4 or not os.path.isfile(full):
        raise ValueError("Give the path of an existing file on a local drive.")
    return full


def read_document(path, offset=0, page=0):
    path = local_file(path)
    if page:
        import pypdfium2
        return [picture(pypdfium2.PdfDocument(path)[int(page) - 1].render(scale=2).to_pil())]
    body, offset = extract(path), int(offset)
    part = body[offset:offset + LIMIT]
    if offset + LIMIT < len(body):
        part += f"\n\n[more: call again with offset={offset + LIMIT}, total {len(body)}]"
    return [text(part or "(empty)")]


def view_screen():
    from PIL import ImageGrab
    return [picture(ImageGrab.grab())]


def transcribe_audio(path):
    path = local_file(path)
    # A separate process so the speech model's memory is freed afterwards
    run =subprocess.run([sys.executable, __file__, "--transcribe", path], capture_output=True, timeout=900,
                         encoding="utf-8", env={**os.environ, "PYTHONIOENCODING": "utf-8"}, creationflags=NO_WINDOW)
    if run.returncode:
        raise RuntimeError(run.stderr[-1500:])
    return [text(run.stdout.strip() or "(no speech heard)")]


def watch_video(source, start=None, end=None):
    import video
    return video.watch(source, local_file, start, end)


def record_microphone(seconds=10):
    import sounddevice, wave
    seconds = min(max(int(seconds), 1), 120)
    audio = sounddevice.rec(seconds * 16000, samplerate=16000, channels=1, dtype="int16")
    sounddevice.wait()
    fd, path = tempfile.mkstemp(".wav")
    os.close(fd)
    try:
        with wave.open(path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(16000)
            w.writeframes(audio.tobytes())
        return transcribe_audio(path)
    finally:
        os.remove(path)


def speak(text_to_say):
    script = ("Add-Type -AssemblyName System.Speech; [Console]::InputEncoding=[Text.Encoding]::UTF8; "
              "(New-Object System.Speech.Synthesis.SpeechSynthesizer).Speak([Console]::In.ReadToEnd())")
    subprocess.run(["powershell", "-NoProfile", "-Command", script], input=text_to_say[:2000].encode("utf-8"),
                   check=True, timeout=300, creationflags=NO_WINDOW)
    return [text("Spoken.")]


def generate_image(prompt, steps=2):
    from PIL import Image
    if not (os.path.exists(SD_EXE) and os.path.exists(SD_MODEL)):
        raise RuntimeError("This computer has no small picture model. Pictures can be made in the Images mode, when a picture model was chosen in the setup.")
    os.makedirs(PICTURES, exist_ok=True)
    out = os.path.join(PICTURES, time.strftime("image-%Y%m%d-%H%M%S.png"))
    run = subprocess.run([SD_EXE, "-m", SD_MODEL, "-p", prompt, "-o", out, "-W", "512", "-H", "512",
                          "--steps", str(min(max(int(steps), 1), 8)), "--cfg-scale", "1", "-s", "-1"],
                         capture_output=True, timeout=1200, creationflags=NO_WINDOW)
    if run.returncode or not os.path.exists(out):
        raise RuntimeError((run.stdout + run.stderr).decode("utf-8", "replace")[-1500:])
    return [text(f"Saved to {out}"), picture(Image.open(out), 512)]


def tool(fn, description, required=(), **props):
    return fn, {"name": fn.__name__, "description": description,
                "inputSchema": {"type": "object", "properties": props, "required": list(required)}}


S, N = {"type": "string"}, {"type": "integer"}
TOOLS = {spec["name"]: (fn, spec) for fn, spec in [
    tool(read_document, "Read a PDF, Word, Excel or PowerPoint file. For a scanned PDF page, pass page to see it as a picture.",
         ["path"], path=S, offset=N, page=N),
    tool(view_screen, "Take a screenshot of the user's main screen."),
    tool(transcribe_audio, "Turn a speech audio or video file into text.", ["path"], path=S),
    tool(watch_video, "Watch a video file on this PC or any link to a video or a page with one (YouTube, TikTok, news sites...): pictures of it with their times, and what is said. "
         "Look closer at a part with start and end, such as 1:30.", ["source"], source=S, start=S, end=S),
    tool(record_microphone, "Record the user's microphone for some seconds and return what was said.", seconds=N),
    tool(speak, "Read text aloud through the speakers.", ["text_to_say"], text_to_say=S),
    tool(generate_image, "Make a 512x512 picture from an English description. Saves a PNG. Takes a while.",
         ["prompt"], prompt=S, steps=N),
]}


def main():
    out, sys.stdout = sys.stdout.buffer, sys.stderr  # stray prints must not corrupt the protocol
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except OSError:
        pass
    for line in sys.stdin.buffer:
        msg = json.loads(line)
        if "id" not in msg:
            continue
        method, params = msg.get("method"), msg.get("params") or {}
        if method == "initialize":
            result = {"protocolVersion": params.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                      "serverInfo": {"name": "desk", "version": "1"}}
        elif method == "tools/list":
            result = {"tools": [spec for _, spec in TOOLS.values()]}
        elif method == "tools/call":
            try:
                result = {"content": TOOLS[params["name"]][0](**params.get("arguments") or {})}
            except Exception as e:
                result = {"content": [text(f"{type(e).__name__}: {e}")], "isError": True}
        else:
            result = {}
        out.write(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}).encode() + b"\n")
        out.flush()


if __name__ == "__main__":
    if sys.argv[1:2] == ["--transcribe"]:
        from faster_whisper import WhisperModel
        segments, _ = WhisperModel(WHISPER, device="cpu", compute_type="int8").transcribe(sys.argv[2], vad_filter=True)
        print(" ".join(s.text.strip() for s in segments))
    else:
        main()
