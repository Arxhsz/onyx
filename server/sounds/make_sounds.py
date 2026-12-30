"""Makes Onyx's alert sounds: short, low, muted tones, 48 kHz 16-bit mono WAV. Run again after changing a tune."""
import math, os, struct, wave

RATE = 48000
HERE = os.path.dirname(os.path.abspath(__file__))

# name: total seconds, [(start, first pitch, last pitch, loudness, ring time)]
TUNES = {
    "onyx-approval": (0.62, [(0, 293.66, 293.66, .8, .07), (.15, 440.00, 440.00, 1.0, .14)]),  # two taps, a fifth up
    "onyx-question": (0.55, [(0, 369.99, 415.30, 1.0, .15)]),  # one tone that leans upward
    "onyx-complete": (0.70, [(0, 293.66, 293.66, .7, .20), (.05, 440.00, 440.00, .7, .18)]),  # one soft open fifth
    "onyx-error": (0.80, [(0, 440.00, 440.00, .9, .13), (.17, 329.63, 329.63, 1.0, .19)]),  # two clean tones, a fourth down; small speakers can play this pitch loudly
}
LEVEL = {"onyx-error": .9}  # louder than the others, only by its level: pressing it together made it crunch

for name, (length, notes) in TUNES.items():
    out = [0.0] * int(length * RATE)
    for start, first, last, loud, ring in notes:
        begin, phase = int(start * RATE), 0.0
        for i in range(begin, len(out)):
            t = (i - begin) / RATE
            phase += math.tau * (last + (first - last) * math.exp(-t / .05)) / RATE
            attack = .5 - .5 * math.cos(math.pi * min(1, t / .012))  # no click, no bell
            low = 0 if name == "onyx-error" else .25  # half the pitch makes the soft ones warm, a loud one rough
            body = math.sin(phase) + .10 * math.exp(-t / .03) * math.sin(2 * phase) + low * math.exp(-t / ring) * math.sin(phase / 2)
            out[i] += loud * attack * math.exp(-t / ring) * body
    fade = int(.05 * RATE)
    for i in range(fade):
        out[-1 - i] *= i / fade
    top = max(map(abs, out))
    with wave.open(os.path.join(HERE, name + ".wav"), "wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(RATE)
        f.writeframes(b"".join(struct.pack("<h", int(v / top * LEVEL.get(name, .5) * 32767)) for v in out))
    print(name, f"{length:.2f} s, starts {out[0]:.3f}, ends {out[-1]:.3f}")