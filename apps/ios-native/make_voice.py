"""Draws the fonts behind the moving waves of the voice mode's Live Activity: OnyxVoiceListen, OnyxVoiceSpeak and OnyxVoiceThink.

Like the dots (make_dances.py) they are a running clock, which iOS keeps going by itself even while the app is paused. The seconds choose one of
four parts, the hundredths the picture in it: a movement of four seconds without a seam. Bars have round ends and grow from the middle.
Needs fonttools. python make_voice.py
"""
import math, os
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from make_dances import OUT, circle

EM, MIDDLE, BARS, STEP, THICK, LOOP = 1000, 300, 25, 160, 80, 4
WIDE, TAU = BARS * STEP, 2 * math.pi


def hill(i, wide):
    return math.exp(-((i - (BARS - 1) / 2) / wide) ** 2)


def listen(p, i):
    """Quiet: a slow swell that runs outwards from the middle."""
    away = abs(i - (BARS - 1) / 2)
    return .1 + .34 * hill(i, 8) * (.5 + .5 * math.sin(TAU * (3 * p - away / 9))) * (.75 + .25 * math.sin(TAU * p))


def speak(p, i):
    """Lively, like syllables."""
    beat = .7 + .3 * math.sin(TAU * 5 * p + 1.3 * math.sin(TAU * 2 * p))
    mixed = .5 + .22 * math.sin(TAU * 7 * p + i * 1.9) + .17 * math.sin(TAU * 4 * p - i * 1.1) + .11 * math.sin(TAU * 9 * p + i * 2.7)
    return .1 + .86 * hill(i, 9) * beat * max(.12, mixed)


def think(p, i):
    """Dots, over which two small waves run."""
    behind = ((2 * p - i / BARS) * 1 + .5) % 1 - .5
    return .08 + .42 * math.exp(-(behind * 7) ** 2)


def build(name, height):
    pictures = [f"f{s}_{n}" for s in range(LOOP) for n in range(100)]
    halves, seconds = [f"u{s}_{n}" for s in range(LOOP) for n in range(10)], [f"s{s}" for s in range(LOOP)]
    names = [".notdef", "space", "colon", "period", "comma"] + [f"d{n}" for n in range(10)] + seconds + halves + ["dot", "bar"] + pictures
    empty = TTGlyphPen(None).glyph()
    glyphs = {n: empty for n in names}
    pen = TTGlyphPen(None)
    circle(pen)
    glyphs["dot"] = pen.glyph()
    pen = TTGlyphPen(None)
    for n, at in enumerate(((-500, -500), (-500, 500), (500, 500), (500, -500))):
        pen.lineTo(at) if n else pen.moveTo(at)
    pen.closePath()
    glyphs["bar"] = pen.glyph()
    for s in range(LOOP):
        for n in range(100):
            pen, p = TTGlyphPen(glyphs), (s + n / 100) / LOOP
            for i in range(BARS):
                x, tall = round((i + .5) * STEP), max(THICK, min(.98, height(p, i)) * EM)
                straight, small = tall - THICK, THICK / EM
                for y in {round(MIDDLE - straight / 2), round(MIDDLE + straight / 2)}:
                    pen.addComponent("dot", (small, 0, 0, small, x, y))
                if straight > 2:
                    pen.addComponent("bar", (small, 0, 0, straight / EM, x, MIDDLE))
            glyphs[f"f{s}_{n}"] = pen.glyph()
    fb = FontBuilder(EM, isTTF=True)
    fb.setupGlyphOrder(names)
    fb.setupCharacterMap({32: "space", 0xA0: "space", 58: "colon", 46: "period", 44: "comma", **{48 + n: f"d{n}" for n in range(10)}})
    fb.setupGlyf(glyphs)
    outlines = fb.font["glyf"]
    for n in names:
        outlines[n].recalcBounds(outlines)
    fb.setupHorizontalMetrics({n: (WIDE if n in pictures else 0, getattr(outlines[n], "xMin", 0)) for n in names})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({"familyName": name, "styleName": "Regular", "uniqueFontIdentifier": name, "fullName": name, "psName": name, "version": "Version 1.0"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
    fb.setupPost()
    marks = ("period", "comma")
    rules = {
        "seconds": [f"sub d{v // 10} d{v % 10} {m} by s{v % LOOP};" for v in range(60) for m in marks] + [f"sub d{v} {m} by s{v % LOOP};" for v in range(10) for m in marks],
        "tenths": [f"sub s{s} d{n} by u{s}_{n};" for s in range(LOOP) for n in range(10)],
        "hundredths": [f"sub u{s}_{n // 10} d{n % 10} by f{s}_{n};" for s in range(LOOP) for n in range(100)],
        "coarse": [f"sub u{s}_{n} by f{s}_{n * 10};" for s in range(LOOP) for n in range(10)],  # a clock without hundredths
    }
    text = "".join(f"lookup {k} {{ {''.join(v)} }} {k};" for k, v in rules.items())
    use = "".join(f"lookup {k};" for k in rules)
    addOpenTypeFeaturesFromString(fb.font, f"languagesystem DFLT dflt; languagesystem latn dflt; {text} feature rlig {{ {use} }} rlig; feature liga {{ {use} }} liga;")
    fb.save(os.path.join(OUT, name + ".ttf"))


if __name__ == "__main__":
    for name, height in (("OnyxVoiceListen", listen), ("OnyxVoiceSpeak", speak), ("OnyxVoiceThink", think)):
        build(name, height)
