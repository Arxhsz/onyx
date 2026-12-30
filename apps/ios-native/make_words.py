"""Draws the fonts behind the working words of the Live Activities: OnyxWords0-2, OnyxLight, OnyxPage0-1 and OnyxLast0-2.

Like the dots (make_dances.py) they are a running clock, which iOS keeps going by itself even while the app is paused. Read as a clock:
- OnyxWords: every five seconds another word. The old one slides up and out, then the new one comes in from below. The three fonts have the
  same words in three orders, each of ten minutes.
- OnyxLight: a slanted bar that passes from left to right every two seconds. The card uses it as a mask over a brighter copy of the words.
- OnyxPage and OnyxLast: masks over a page of three lines. Page 0 has the first two seconds, page 1 the next two, page 2 the two after. In its time the first
  line of a page is open at once and the other two open from left to right. Before that a page is hidden; afterwards OnyxPage hides it again and OnyxLast
  leaves it open.
The letters are Geist SemiBold by Vercel (SIL Open Font License, see LiveActivity/Geist-LICENSE.txt). The Reserved Font Name is not used.
Needs fonttools. python make_words.py <Geist-SemiBold.ttf>
"""
import os, random, sys
from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.basePen import DecomposingPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont
from make_dances import OUT

WORDS = """Pondering Simmering Tinkering Untangling Percolating Sketching Rummaging Polishing Brewing Weaving Musing Puzzling Cooking Scheming
Noodling Whittling Marinating Conjuring Juggling Foraging Doodling Distilling Kneading Humming Wandering Stitching Crunching Orbiting Hatching
Sifting Plotting Drifting Mulling Zigzagging Decoding Dreaming""".split()
EM, WIDE, LINE = 1000, 8000, 1200      # every picture is as wide as the longest word, so that nothing moves sideways
SLOTS, MINUTES = 12, 10                # words in a minute, and minutes until the order starts again
STEPS = 50                             # pictures of a word on its way in, and as many on its way out


def order(number):
    dice, out = random.Random(number + 5), []
    while len(out) < SLOTS * MINUTES:
        turn = dice.sample(range(len(WORDS)), len(WORDS))
        if not out or turn[0] != out[-1]:
            out += turn
    out = out[:SLOTS * MINUTES]
    if out[-1] == out[0]:
        out[-1] = (out[0] + 1) % len(WORDS)
    return out


def save(family, glyphs, pictures, rules, wide=WIDE):
    """`glyphs`: drawings by name. `rules`: (name, substitutions), used in this order."""
    digits = [f"d{n}" for n in range(10)]
    names = [".notdef", "space", "colon", "period", "comma"] + digits + list(glyphs)
    empty = TTGlyphPen(None).glyph()
    fb = FontBuilder(EM, isTTF=True)
    fb.setupGlyphOrder(names)
    fb.setupCharacterMap({32: "space", 0xA0: "space", 58: "colon", 46: "period", 44: "comma", **{48 + n: d for n, d in enumerate(digits)}})
    fb.setupGlyf({name: glyphs.get(name, empty) for name in names})
    outlines = fb.font["glyf"]
    for name in names:
        outlines[name].recalcBounds(outlines)
    fb.setupHorizontalMetrics({name: (wide if name in pictures else 0, getattr(outlines[name], "xMin", 0)) for name in names})
    fb.setupHorizontalHeader(ascent=950, descent=-250)
    fb.setupNameTable({"familyName": family, "styleName": "Regular", "uniqueFontIdentifier": family, "fullName": family, "psName": family, "version": "Version 1.0"})
    fb.setupOS2(sTypoAscender=950, sTypoDescender=-250, usWinAscent=950, usWinDescent=250)
    fb.setupPost()
    text = "".join(f"lookup {name} useExtension {{ {' '.join(lines)} }} {name};\n" for name, lines in rules)
    use = " ".join(f"lookup {name};" for name, _ in rules)
    addOpenTypeFeaturesFromString(fb.font, f"languagesystem DFLT dflt; languagesystem latn dflt; {text} feature rlig {{ {use} }} rlig; feature liga {{ {use} }} liga;")
    fb.save(os.path.join(OUT, family + ".ttf"))


def words(number, source):
    letters, width, cmap, shapes = source.getGlyphSet(), source["hmtx"], source.getBestCmap(), {}
    for w, word in enumerate(WORDS):
        pen, at = TTGlyphPen(None), 0
        for sign in word + "\u2026":
            glyph = cmap[ord(sign)]
            flat = Moved(pen, letters, at)
            letters[glyph].draw(flat)
            at += width[glyph][0]
        assert at < WIDE, word
        shapes[f"w{w}"] = pen.glyph()
    glyphs, pictures = dict(shapes), []

    def picture(name, w, up):
        pen = TTGlyphPen(glyphs)
        pen.addComponent(f"w{w}", (1, 0, 0, 1, 0, round(up)))
        glyphs[name] = pen.glyph()
        pictures.append(name)
    for w in range(len(WORDS)):
        picture(f"p{w}m", w, 0)
        for n in range(STEPS):
            x = (n + 1) / STEPS
            picture(f"p{w}g{n}", w, -LINE * (1 - x) ** 3)        # comes in fast and settles
            picture(f"p{w}s{n}", w, LINE * (n / STEPS) ** 3)     # leaves slowly and speeds up
    stages = "gms"
    slots, turns = [f"s{k}{s}" for k in range(SLOTS) for s in stages], [f"t{w}{s}" for w in range(len(WORDS)) for s in stages]
    tens = [f"u{w}{s}{n}" for w in range(len(WORDS)) for s in "gs" for n in range(10)]
    empty = TTGlyphPen(None).glyph()
    glyphs.update({name: empty for name in slots + turns + tens})
    stage = lambda second: "g" if second % 5 == 0 else "s" if second % 5 == 4 else "m"
    chosen, marks, everyone = order(number), ("period", "comma"), range(len(WORDS))

    def moment(w, s, n):
        """The picture n hundredths into the first or the last second: in during its first half, out during the last half."""
        if s == "g":
            return f"p{w}g{n}" if n < STEPS else f"p{w}m"
        return f"p{w}s{n - (100 - STEPS)}" if n >= 100 - STEPS else f"p{w}m"
    save(f"OnyxWords{number}", glyphs, set(pictures), [
        ("seconds", [f"sub d{v // 10} d{v % 10} {m} by s{v // 5}{stage(v)};" for v in range(60) for m in marks]
         + [f"sub d{v} {m} by s{v // 5}{stage(v)};" for v in range(10) for m in marks]),
        ("minutes", [f"sub d{m} colon s{k}{s} by t{chosen[m * SLOTS + k]}{s};" for m in range(MINUTES) for k in range(SLOTS) for s in stages]),
        ("alone", [f"sub s{k}{s} by t{chosen[k]}{s};" for k in range(SLOTS) for s in stages]),
        ("tenths", [f"sub t{w}{s} d{n} by u{w}{s}{n};" for w in everyone for s in "gs" for n in range(10)]),
        ("hundredths", [f"sub u{w}{s}{n // 10} d{n % 10} by {moment(w, s, n)};" for w in everyone for s in "gs" for n in range(100)]),
        ("coarse", [f"sub u{w}{s}{n} by {moment(w, s, n * 10)};" for w in everyone for s in "gs" for n in range(10)]),
        # nothing moves in the middle, and the digits that are left over there take no room
        ("still", [f"sub t{w}m by p{w}m;" for w in everyone]),
    ])


class Moved(DecomposingPen):
    """Draws a letter further to the right, with its parts resolved."""
    skipMissingComponents = False

    def __init__(self, pen, letters, right):
        super().__init__(letters)
        self.pen, self.right = pen, right

    def shift(self, points):
        return [None if p is None else (round(p[0] + self.right), round(p[1])) for p in points]

    def moveTo(self, p): self.pen.moveTo(self.shift([p])[0])
    def lineTo(self, p): self.pen.lineTo(self.shift([p])[0])
    def qCurveTo(self, *points): self.pen.qCurveTo(*self.shift(points))
    def closePath(self): self.pen.closePath()
    def endPath(self): self.pen.endPath()


def light():
    glyphs, pictures, slant = {}, [], 260
    for n in range(200):
        pen, x = TTGlyphPen(None), -1800 + 9200 * n / 200
        for start, wide in ((0, 60), (150, 110), (330, 700), (1100, 110), (1280, 60)):  # thin lines at both sides make its edges soft
            left, right = max(0, x + start), min(WIDE, x + start + wide)
            if right > left:
                pen.moveTo((round(left), -300)); pen.lineTo((round(left + slant), 1000)); pen.lineTo((round(right + slant), 1000)); pen.lineTo((round(right), -300))
                pen.closePath()
        glyphs[f"b{n}"] = pen.glyph()
        pictures.append(f"b{n}")
    empty = TTGlyphPen(None).glyph()
    glyphs.update({name: empty for name in ["e0", "e1"] + [f"h{o}{n}" for o in range(2) for n in range(10)]})
    marks = ("period", "comma")
    save("OnyxLight", glyphs, set(pictures), [
        ("seconds", [f"sub d{n} {m} by e{n % 2};" for n in range(10) for m in marks]),
        ("tenths", [f"sub e{o} d{n} by h{o}{n};" for o in range(2) for n in range(10)]),
        ("hundredths", [f"sub h{o}{n // 10} d{n % 10} by b{o * 100 + n};" for o in range(2) for n in range(100)]),
        ("coarse", [f"sub h{o}{n} by b{o * 100 + n * 10};" for o in range(2) for n in range(10)]),
    ])


def typed(page, stays):
    """Seconds 2 * page to 2 * page + 2 write the page."""
    wide, reach, row, glyphs = 13000, 10500, 400, {}

    def box(pen, left, right, top, bottom):
        pen.moveTo((round(left), bottom)); pen.lineTo((round(left), top)); pen.lineTo((round(right), top)); pen.lineTo((round(right), bottom)); pen.closePath()
    for n in range(200):
        pen, now, x = TTGlyphPen(None), n // 100, reach * (n % 100) / 100
        box(pen, 0, wide, 950, 950 - row * (1 + now))
        top = 950 - row * (1 + now)
        if x:
            box(pen, 0, x, top, top - row)
        for ahead, much in ((40, 40),):  # a thin line softens the edge
            box(pen, x + ahead, x + ahead + much, top, top - row)
        glyphs[f"b{n}"] = pen.glyph()
    pen = TTGlyphPen(None); box(pen, 0, wide, 950, -250); glyphs["full"] = pen.glyph(); glyphs["none"] = TTGlyphPen(None).glyph()
    after = "full" if stays else "none"
    pictures, empty = set(glyphs), TTGlyphPen(None).glyph()
    glyphs.update({name: empty for name in ["e0", "e1"] + [f"h{o}{n}" for o in range(2) for n in range(10)]})
    marks, moment = ("period", "comma"), lambda second: "none" if second < 2 * page else f"e{second - 2 * page}" if second < 2 * page + 2 else after
    save(f"Onyx{'Last' if stays else 'Page'}{page}", glyphs, pictures, [
        ("seconds", [f"sub d{v // 10} d{v % 10} {m} by {moment(v)};" for v in range(60) for m in marks] + [f"sub d{v} {m} by {moment(v)};" for v in range(10) for m in marks]),
        ("minutes", [f"sub {lead} colon {s} by {after};" for s in ("e0", "e1", "full", "none") for lead in
                     [f"d{t} d{m}" for t in range(1, 6) for m in range(10)] + [f"d{m}" for m in range(1, 10)]]),
        ("tenths", [f"sub e{o} d{n} by h{o}{n};" for o in range(2) for n in range(10)]),
        ("hundredths", [f"sub h{o}{n // 10} d{n % 10} by b{o * 100 + n};" for o in range(2) for n in range(100)]),
        ("coarse", [f"sub h{o}{n} by b{o * 100 + n * 10};" for o in range(2) for n in range(10)]),
    ], wide)


if __name__ == "__main__":
    source = TTFont(sys.argv[1])
    for number in range(3):
        words(number, source)
    light()
    for page in range(3):
        typed(page, True)
        if page < 2:
            typed(page, False)
