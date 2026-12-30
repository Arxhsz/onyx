"""Writes files for the coder's tool edit_file (devices.py). Finds the old text even when only line endings or the spaces at line ends differ, and says exactly what is wrong when it cannot."""
import difflib, os

MOST = 5_000_000


def spot(text, old):
    """Where the old text is: (start, end). Exactly first, then line by line without looking at spaces at the ends."""
    count = text.count(old)
    if count == 1:
        at = text.index(old)
        return at, at + len(old)
    if count > 1:
        raise RuntimeError(f"The old text is in the file {count} times. Give a few more lines around it, so that it is found only once:\n{old[:300]}")
    lines, want = text.split("\n"), old.strip("\n").split("\n")
    bare, look = [x.rstrip() for x in lines], [x.rstrip() for x in want]
    hits = [i for i in range(len(bare) - len(look) + 1) if bare[i:i + len(look)] == look] if any(look) else []
    if len(hits) == 1:
        start = sum(len(x) + 1 for x in lines[:hits[0]])
        return start, start + len("\n".join(lines[hits[0]:hits[0] + len(look)]))
    first = max(look, key=len)
    near = difflib.get_close_matches(first, bare, 1, .6)
    where = bare.index(near[0]) if near else None
    hint = "" if where is None else "\nThe file has this instead:\n" + "\n".join(f"{n + 1}: {lines[n]}" for n in range(max(0, where - 3), min(len(lines), where + 6)))
    raise RuntimeError(f"The old text is not in the file, nothing was changed:\n{old[:300]}{hint}")


def write(path, text=None, edits=None):
    """(what was in the file before or None, what to tell the model). All edits are made or none."""
    raw = None
    if os.path.isdir(path):
        raise RuntimeError("That is a folder.")
    if os.path.lexists(path):
        if os.path.getsize(path) > MOST:
            raise RuntimeError("The file is too big for this tool.")
        with open(path, "rb") as f:
            raw = f.read()
    if edits:
        if raw is None:
            raise RuntimeError("There is no such file yet. Give `text` to create it.")
        if not isinstance(edits, list) or not all(isinstance(e, dict) and isinstance(e.get("old"), str) and isinstance(e.get("new"), str) and e["old"].strip() for e in edits):
            raise RuntimeError("Each edit needs `old`, which is not empty, and `new`.")
    elif not isinstance(text, str):
        raise RuntimeError("Give `edits` to change the file or `text` for a whole file.")
    mark = b"\xef\xbb\xbf" if raw and raw.startswith(b"\xef\xbb\xbf") else b""
    code = "utf-8"
    try:
        old = (raw or b"")[len(mark):].decode(code)
    except UnicodeDecodeError:
        if b"\0" in raw[:8000]:
            raise RuntimeError("That is not a text file.")
        code = "cp1252"
        old = raw.decode(code, "strict") if not any(b in raw for b in b"\x81\x8d\x8f\x90\x9d") else None
        if old is None:
            raise RuntimeError("The file's letters could not be read.")
    ends = "\r\n" if old.count("\r\n") * 2 > old.count("\n") else "\n"
    flat = old.replace("\r\n", "\n")
    new = flat
    if edits:
        for e in edits:
            start, end = spot(new, e["old"].replace("\r\n", "\n"))
            new = new[:start] + e["new"].replace("\r\n", "\n") + new[end:]
    else:
        new = text.replace("\r\n", "\n")
    if raw is not None and new == flat:
        return raw, "The file already is like that. Nothing was changed."
    try:
        out = mark + new.replace("\n", ends).encode(code)
    except UnicodeEncodeError:
        out = new.replace("\n", ends).encode("utf-8")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    spare = path + ".onyx-new"
    with open(spare, "wb") as f:
        f.write(out)
    if raw is not None:
        with open(path, "rb") as f:
            if f.read() != raw:
                os.remove(spare)
                raise RuntimeError("The file was changed by somebody else in this moment. Read it again.")
    os.replace(spare, path)
    a, b = flat.splitlines(), new.splitlines()
    moves = [m for m in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if m[0] != "equal"] if len(a) + len(b) < 20000 else []
    plus, minus = sum(m[4] - m[3] for m in moves), sum(m[2] - m[1] for m in moves)
    where = ", ".join(str(m[3] + 1) for m in moves[:6])
    return raw, f"{'Changed' if raw is not None else 'Created'} {os.path.basename(path)}" + (f": +{plus} -{minus} lines, at line {where}." if raw is not None and moves else f", {len(b)} lines.")
