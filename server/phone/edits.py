"""Puts only the changed part of an edited picture back onto the original.

The picture model draws the whole picture again, at about one megapixel, so small things shift everywhere. Here the parts that really changed are
found and laid over the original in its own size. Everything else keeps the original's pixels.
"""
from collections import deque

import numpy as np
from PIL import Image, ImageFilter, ImageOps

BLOCK, WHOLE, LONGEST = 16, 0.6, 4096  # WHOLE: above this share it is a new style or light, and the whole edit is wanted


def upright(path):
    """The picture as people see it: turned the right way, without transparency."""
    with Image.open(path) as im:
        im = ImageOps.exif_transpose(im)
        if im.mode in ("RGBA", "LA", "P"):
            im = im.convert("RGBA")
            im = Image.alpha_composite(Image.new("RGBA", im.size, "white"), im)
        im = im.convert("RGB")
    im.thumbnail((LONGEST, LONGEST), Image.LANCZOS)
    return im


def size_for(size):
    """What the model draws for a picture of this size: about one megapixel, sides it can handle."""
    scale = (1024 * 1024 / (size[0] * size[1])) ** 0.5
    return tuple(max(256, min(1536, round(s * scale / 16) * 16)) for s in size)


def soft(a, radius):
    im = Image.fromarray(a.round().astype(np.uint8)).filter(ImageFilter.BoxBlur(radius))
    return np.asarray(im, dtype=np.float32)


def shift_of(a, b, most=10):
    """How many pixels b was moved against a (phase correlation), or nothing when that is not clear."""
    ga, gb = (np.hypot(*np.gradient(x.mean(axis=2))) for x in (a, b))
    f = np.fft.rfft2(ga - ga.mean()) * np.conj(np.fft.rfft2(gb - gb.mean()))
    peak = np.fft.irfft2(f / (np.abs(f) + 1e-6), s=ga.shape)
    y, x = np.unravel_index(int(np.argmax(peak)), peak.shape)
    y, x = (int(v - n) if v > n // 2 else int(v) for v, n in ((y, ga.shape[0]), (x, ga.shape[1])))
    return (y, x) if abs(y) <= most and abs(x) <= most else (0, 0)


def matched(a, b):
    """b with the colors of a, judged by the half of the picture that differs least."""
    diff = np.abs(a - b).mean(axis=2)
    same = diff <= np.median(diff)
    out = np.empty_like(b)
    for c in range(3):
        x, y = b[..., c][same], a[..., c][same]
        gain = float(np.clip(((x - x.mean()) * (y - y.mean())).mean() / (x.var() + 1e-3), 0.8, 1.25)) if x.var() > 20 else 1.0
        out[..., c] = (b[..., c] - x.mean()) * gain + y.mean()
    return np.clip(out, 0, 255)


def groups(on):
    """The connected groups of blocks in a small yes/no grid."""
    seen, found = np.zeros_like(on), []
    for start in zip(*np.nonzero(on)):
        if seen[start]:
            continue
        seen[start], group, line = True, [], deque([start])
        while line:
            y, x = line.popleft()
            group.append((y, x))
            for p in ((y + dy, x + dx) for dy in (-1, 0, 1) for dx in (-1, 0, 1)):
                if 0 <= p[0] < on.shape[0] and 0 <= p[1] < on.shape[1] and on[p] and not seen[p]:
                    seen[p] = True
                    line.append(p)
        found.append(group)
    return found


def changed(a, b, marks=()):
    """A soft mask (0 to 1) of what differs between two pictures of the same size, or None when it is nearly everything."""
    d = np.abs(soft(a, 3) - soft(b, 3)).max(axis=2)
    h, w = d.shape[0] // BLOCK, d.shape[1] // BLOCK
    blocks = d[:h * BLOCK, :w * BLOCK].reshape(h, BLOCK, w, BLOCK).mean(axis=(1, 3))
    limit = max(9.0, 3.0 * float(np.median(blocks)))
    on = blocks > limit
    if on.mean() > WHOLE or float(np.median(blocks)) > 22:
        return None
    # a few blocks that hardly differ are the model's own noise; a small thing that was really changed differs a lot
    keep = [g for g in groups(on) if max(blocks[p] for p in g) > 2 * limit or (len(g) > 5 and max(blocks[p] for p in g) > 1.5 * limit)]
    if marks and keep:
        reach = 0.12 * (h * h + w * w) ** 0.5
        near = [g for g in keep if any(min((y - m["y"] * h) ** 2 + (x - m["x"] * w) ** 2 for y, x in g) ** 0.5 <= reach for m in marks)]
        keep = near or keep
    grid = np.zeros((h, w), dtype=bool)
    for g in keep:
        ys, xs = zip(*g)
        grid[ys, xs] = True
    outside = np.zeros_like(grid)  # holes inside a changed thing belong to it
    for g in groups(~grid):
        if any(y in (0, h - 1) or x in (0, w - 1) for y, x in g):
            ys, xs = zip(*g)
            outside[ys, xs] = True
    grid = ~outside
    mask = Image.fromarray((grid * 255).astype(np.uint8)).resize((w * BLOCK, h * BLOCK), Image.NEAREST).resize((d.shape[1], d.shape[0]), Image.NEAREST)
    mask = mask.filter(ImageFilter.MaxFilter(2 * BLOCK + 1)).filter(ImageFilter.GaussianBlur(BLOCK * 0.45))
    return np.asarray(mask, dtype=np.float32) / 255


def merge(original, edited, marks=()):
    """(picture, share that changed). `original` is a PIL picture in its own size, `edited` the model's version of it."""
    small = edited.convert("RGB")
    a = np.asarray(original.resize(small.size, Image.LANCZOS), dtype=np.float32)
    b = np.asarray(small, dtype=np.float32)
    dy, dx = shift_of(a, b)
    if dy or dx:
        b = np.roll(b, (dy, dx), axis=(0, 1))
        for axis, by in ((0, dy), (1, dx)):  # what came in from the other side is not part of the picture
            if by:
                edge = [slice(None)] * 3
                edge[axis] = slice(0, by) if by > 0 else slice(by, None)
                b[tuple(edge)] = a[tuple(edge)]
    fitted = matched(a, b)
    mask = changed(a, fitted, marks)
    if mask is None or not mask.any():
        return small, 1.0
    top = Image.fromarray(fitted.round().astype(np.uint8)).resize(original.size, Image.LANCZOS)
    cover = Image.fromarray((mask * 255).round().astype(np.uint8)).resize(original.size, Image.BICUBIC)
    return Image.composite(top, original, cover), float((mask > 0.5).mean())
