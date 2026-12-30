"""Draws the Onyx icon: a white ring split by one diagonal cut, like a faceted stone, on black."""
import os
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
N = 4096  # drawn large, then reduced for smooth edges
c = N / 2
mark = Image.new("L", (N, N), 0)
d = ImageDraw.Draw(mark)
d.regular_polygon((c, c, N * 0.315), 8, rotation=22.5, fill=255)
d.regular_polygon((c, c, N * 0.165), 8, rotation=22.5, fill=0)
gap, reach = N * 0.026, N
d.polygon([(c - reach - gap, c + reach - gap), (c - reach + gap, c + reach + gap),
           (c + reach + gap, c - reach + gap), (c + reach - gap, c - reach - gap)], fill=0)
shade = Image.new("L", (N, N), 255)
s = ImageDraw.Draw(shade)
s.polygon([(0, N), (N, 0), (N, N)], fill=150)  # the lower half is darker, as a second facet
white = Image.composite(shade, Image.new("L", (N, N), 0), mark)
icon = Image.merge("RGB", (white,) * 3).resize((1024, 1024), Image.LANCZOS)
icon.save(os.path.join(HERE, "HomeAgent", "Assets.xcassets", "OnyxIcon.appiconset", "icon.png"))
icon.resize((512, 512), Image.LANCZOS).save(os.path.join(HERE, "..", "phone-next", "icon.png"))
