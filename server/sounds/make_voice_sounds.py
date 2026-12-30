"""Makes the two sounds of the microphone: "listen" when it opens, "heard" when it closes. The alerts are low, plain taps; these are higher
and glassy, with a breath of air, so nobody takes one for the other. 48 kHz 16-bit mono WAV."""
import math, os, random, struct, wave

RATE, HERE = 48000, os.path.dirname(os.path.abspath(__file__))
E5, B5, FS6 = 659.26, 987.77, 1479.98
# total seconds, [(start, pitch, loudness, ring time)], how the air moves (from, to)
CUES = {"onyx-listen": (.34, [(0, E5, .75, .045), (.062, B5, 1.0, .075), (.075, FS6, .16, .06)], (.25, 1)),
        "onyx-heard": (.28, [(0, B5, .8, .04), (.055, E5, .85, .07)], (1, .2))}

for name, (length, notes, air) in CUES.items():
    n, noise, low, high = int(length * RATE), random.Random(7), 0.0, 0.0
    out = [0.0] * n
    for start, pitch, loud, ring in notes:
        for i in range(int(start * RATE), n):
            t = i / RATE - start
            rise = .5 - .5 * math.cos(math.pi * min(1, t / .007))
            glass = math.sin(math.tau * pitch * t + .9 * math.exp(-t / .018) * math.sin(math.tau * pitch * 2.76 * t))  # the ring of a glass fades first
            out[i] += loud * rise * math.exp(-t / ring) * glass
    for i in range(n):
        x, t = noise.uniform(-1, 1), i / n
        cut = .10 + .22 * (air[0] + (air[1] - air[0]) * t)
        low += cut * (x - low); high += .05 * (low - high)
        out[i] += .11 * math.sin(math.pi * min(1, t * 1.6)) ** 2 * (low - high)
    fade = int(.03 * RATE)
    for i in range(fade):
        out[-1 - i] *= i / fade
    top = max(map(abs, out))
    with wave.open(os.path.join(HERE, name + ".wav"), "wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(RATE)
        f.writeframes(b"".join(struct.pack("<h", int(v / top * .32 * 32767)) for v in out))
    print(name, length, "s; ends", round(out[-1], 4))
