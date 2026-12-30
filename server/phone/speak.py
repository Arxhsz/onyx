"""The voice of the voice mode: Kokoro (82M, Apache 2.0) on the processor of this PC. One sentence in, one WAV file out.
The model is only in memory while somebody talks. Without its two files in ~/models/kokoro this says no, and every device speaks with its own voice."""
import asyncio, io, os, re, threading, time, wave
from concurrent.futures import ThreadPoolExecutor
from aiohttp import web

FOLDER = os.path.expanduser("~/models/kokoro")
VOICES = os.path.join(FOLDER, "voices-v1.0.bin")
RATE, REST = 24000, 600  # samples a second; seconds without a word until the memory is given back
worker = ThreadPoolExecutor(1, "speak")  # one sentence after the other: two at once would only slow each other and the chat model
engine, used = None, 0.0
PEOPLE = {"female": "af_heart", "male": "am_michael"}
chosen = lambda: "female"  # phone_app.py says what was picked in the settings


def model():
    """The best of the model's files that is here."""
    for name in ("kokoro-v1.0.onnx", "kokoro-v1.0.fp16.onnx", "kokoro-v1.0.int8.onnx"):
        path = os.path.join(FOLDER, name)
        if os.path.exists(path) and os.path.exists(VOICES):
            return path


def load():
    global engine
    if engine is None:
        import onnxruntime
        from kokoro_onnx import Kokoro
        options = onnxruntime.SessionOptions()
        options.intra_op_num_threads = 4
        options.add_session_config_entry("session.intra_op.allow_spinning", "0")  # waits without using the processor
        engine = Kokoro.from_session(onnxruntime.InferenceSession(model(), options, providers=["CPUExecutionProvider"]), VOICES)
        threading.Thread(target=rest, daemon=True).start()
    return engine


def rest():
    global engine
    while time.time() - used < REST:
        time.sleep(30)
    engine = None


def readable(text):
    """What a person would say: without signs that would be read out or stumbled over."""
    text = re.sub(r"[\U0001F000-\U0001FFFF\u2600-\u27BF\uFE0F\u200D]", "", text)
    text = re.sub(r"\s*[\u2013\u2014]\s*", ", ", text)
    text = re.sub(r"(?m)^\s*(?:[-\u2022]|\d+[.)])\s+", "", text)
    return re.sub(r"\s+", " ", text).strip()


def make(text):
    global used
    import numpy
    used = time.time()
    sound, rate = load().create(text, voice=PEOPLE.get(chosen(), "af_heart"), speed=1.0, lang="en-us")
    used = time.time()
    # a short breath after each sentence
    sound = numpy.concatenate([numpy.clip(sound, -1, 1), numpy.zeros(int(rate * 0.12), sound.dtype)])
    out = io.BytesIO()
    with wave.open(out, "wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate)
        f.writeframes((sound * 32767).astype("<i2").tobytes())
    return out.getvalue()


def warm():
    """Loads the model while you are still talking, so that the first answer does not wait for it."""
    if model():
        make("Hi.")


async def say(request):
    if not model():
        raise web.HTTPServiceUnavailable(text="no voice model")
    text = readable(str((await request.json()).get("text", ""))[:1500])
    if not text:
        if engine is None:
            await asyncio.get_running_loop().run_in_executor(worker, warm)
        raise web.HTTPNoContent()
    sound = await asyncio.get_running_loop().run_in_executor(worker, make, text)
    return web.Response(body=sound, content_type="audio/wav")
