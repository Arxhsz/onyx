"""Draws the fonts behind the moving dots of the Live Activities.

iOS slows down an app that keeps updating its card, and stops it when the app is paused. A running clock is different: iOS itself
redraws it. So the dots are a clock that counts hundredths of a second, in a font whose rules read the clock:
- the seconds, together with the last digit of the minutes, choose one of the six dances: a new one every five seconds, in a mixed order
  that repeats after ten minutes. In its first and last moment a dance grows out of, and shrinks into, a small group of dots.
- the tenths and hundredths choose the picture of the dance: a hundred for each second, so it moves smoothly.
All other signs are empty and take no room, so the picture stays in place however long the clock gets.
The six fonts have the same dances in six different orders.
Needs fonttools. Run it after changing a dance: python make_dances.py
"""
import math, os, random
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "LiveActivity", "Fonts")
TAU, EM, MIDDLE = 2 * math.pi, 1000, 300


def ring(p, i):
    behind = (p - i / 8) % 1
    a = TAU * i / 8
    return math.cos(a) * .78, math.sin(a) * .78, .12 + .2 * (1 - behind) ** 1.6


def orbit(p, i):
    a = TAU * p + i * .55 + .35 * math.sin(TAU * p + i * .6)
    return math.cos(a) * .76, math.sin(a) * .76, .13 + .016 * i


def wave(p, i):
    s = TAU * (p - i / 8)
    return -.86 + i * .246, .5 * math.sin(s), .17 + .05 * math.cos(s)


def bloom(p, i):
    out = .5 - .5 * math.cos(TAU * p)
    a = TAU * i / 8 + TAU / 8 * p
    return (.2 + .6 * out) * math.cos(a), (.2 + .6 * out) * math.sin(a), .22 - .05 * out


def snake(p, i):
    s = TAU * (p - i * .062)
    return .84 * math.sin(s), .5 * math.sin(2 * s), .27 - .02 * i


def bounce(p, i):
    hop = abs(math.sin(math.pi * (p - i / 8)))
    return -.86 + i * .246, .45 - .9 * hop, .15 + .05 * hop


def circle(pen):
    """A circle of eight curves, the way TrueType wants it. Every dot is this one, made smaller."""
    r = EM / 2
    k = r / math.cos(math.pi / 8)
    at = lambda n, far: (round(far * math.cos(-TAU * n / 16)), round(far * math.sin(-TAU * n / 16)))
    pen.moveTo(at(0, r))
    for n in range(8):
        pen.qCurveTo(at(2 * n + 1, k), at(2 * n + 2, r))
    pen.closePath()


DANCES = (ring, orbit, wave, bloom, snake, bounce)
STAGES = "gms"  # grows, moves, shrinks: the first, the middle and the last second of the five
SLOTS = 12      # of five seconds in a minute


def order(number):
    """Which dance comes when, for ten minutes: never the same one twice in a row, also not from the last to the first."""
    dice, out = random.Random(number + 11), []
    while len(out) < 10 * SLOTS:
        turn = dice.sample(range(len(DANCES)), len(DANCES))
        if not (out and turn[0] == out[-1]) and not (len(out) + len(turn) == 10 * SLOTS and turn[-1] == out[0]):
            out += turn
    return out


def size(stage, p):
    """How far the dance has opened, p from 0 to 1 in its second."""
    x = min(1, p / .6) if stage == "g" else min(1, (1 - p) / .6) if stage == "s" else 1
    return .25 + .75 * x * x * (3 - 2 * x)


def build(number):
    pictures = [f"f{d}{s}{n}" for d in range(len(DANCES)) for s in STAGES for n in range(100)]
    halves = [f"u{d}{s}{n}" for d in range(len(DANCES)) for s in STAGES for n in range(10)]
    slots, chosen = [f"s{k}{s}" for k in range(SLOTS) for s in STAGES], [f"t{d}{s}" for d in range(len(DANCES)) for s in STAGES]
    names = [".notdef", "space", "colon", "period", "comma"] + [f"d{n}" for n in range(10)] + slots + chosen + halves + ["dot"] + pictures
    empty, glyphs = TTGlyphPen(None).glyph(), {}
    for name in names:
        glyphs[name] = empty
    pen = TTGlyphPen(None)
    circle(pen)
    glyphs["dot"] = pen.glyph()
    for d, dance in enumerate(DANCES):
        for s in STAGES:
            for n in range(100):
                pen, far = TTGlyphPen(glyphs), size(s, n / 100)
                for i in range(8):
                    x, y, wide = dance(n / 100, i)
                    small = wide * (.55 + .45 * far) * .92
                    pen.addComponent("dot", (small, 0, 0, small, round(EM / 2 + x * far * EM * .46), round(MIDDLE - y * far * EM * .46)))
                glyphs[f"f{d}{s}{n}"] = pen.glyph()
    fb = FontBuilder(EM, isTTF=True)
    fb.setupGlyphOrder(names)
    fb.setupCharacterMap({32: "space", 0xA0: "space", 58: "colon", 46: "period", 44: "comma", **{48 + n: f"d{n}" for n in range(10)}})
    fb.setupGlyf(glyphs)
    outlines = fb.font["glyf"]
    for name in names:
        outlines[name].recalcBounds(outlines)
    # the second number is where the picture begins; with 0 there iOS pushes each one to the left edge, and the dance jumps about
    fb.setupHorizontalMetrics({name: (EM if name in pictures else 0, getattr(outlines[name], "xMin", 0)) for name in names})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    family = f"OnyxDance{number}"
    fb.setupNameTable({"familyName": family, "styleName": "Regular", "uniqueFontIdentifier": family, "fullName": family, "psName": family, "version": "Version 1.0"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
    fb.setupPost()
    stage = lambda second: STAGES[0 if second % 5 == 0 else 2 if second % 5 == 4 else 1]
    dances = order(number)
    # "23." -> which five seconds; "7:" before it -> which dance; the tenth after it -> which picture
    seconds = "".join(f"sub d{v // 10} d{v % 10} {mark} by s{v // 5}{stage(v)};" for v in range(60) for mark in ("period", "comma"))
    seconds += "".join(f"sub d{v} {mark} by s{v // 5}{stage(v)};" for v in range(10) for mark in ("period", "comma"))
    minutes = "".join(f"sub d{m} colon s{k}{s} by t{dances[m * SLOTS + k]}{s};" for m in range(10) for k in range(SLOTS) for s in STAGES)
    alone = "".join(f"sub s{k}{s} by t{dances[k]}{s};" for k in range(SLOTS) for s in STAGES)  # a clock without minutes
    tenths = "".join(f"sub t{d}{s} d{n} by u{d}{s}{n};" for d in range(len(DANCES)) for s in STAGES for n in range(10))
    hundredths = "".join(f"sub u{d}{s}{n // 10} d{n % 10} by f{d}{s}{n};" for d in range(len(DANCES)) for s in STAGES for n in range(100))
    coarse = "".join(f"sub u{d}{s}{n} by f{d}{s}{n * 10};" for d in range(len(DANCES)) for s in STAGES for n in range(10))  # a clock without hundredths
    rules = "".join(f"lookup {name} {{ {text} }} {name};" for name, text in (("seconds", seconds), ("minutes", minutes), ("alone", alone), ("tenths", tenths), ("hundredths", hundredths), ("coarse", coarse)))
    use = "lookup seconds; lookup minutes; lookup alone; lookup tenths; lookup hundredths; lookup coarse;"
    addOpenTypeFeaturesFromString(fb.font, f"languagesystem DFLT dflt; languagesystem latn dflt; {rules} feature rlig {{ {use} }} rlig; feature liga {{ {use} }} liga;")
    fb.save(os.path.join(OUT, family + ".ttf"))


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    for number in range(6):
        build(number)
