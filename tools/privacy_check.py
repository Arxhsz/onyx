"""Stops a commit that holds somebody's personal details or a secret. It looks at every file git knows, at pictures' hidden data and at the names on the commits.

    python tools/privacy_check.py"""
import os, re, subprocess, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
RULES = {
    "a mail address": r"(?<![\w.])[A-Za-z0-9._%+-]+@(?!(?:[\w.-]+\.)?example(?:\.com|\.org)?\b|users\.noreply\.github\.com|anthropic\.com|2x\b|3x\b)[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.(?:com|net|org|de|io|dev|me|app|co|edu|uk)\b",
    "a person's folder": r"[A-Za-z]:[\\/]{1,4}Users[\\/]{1,4}(?!me\b|you\b|name\b|Public\b|runner|<|\$|%|\*|\{)\w+|/(?:Users|home)/(?!name\b|anna\b|you\b|me\b|runner\b|<|\$|\*)\w+/",
    "a Tailscale name": r"\b[\w-]+\.tail[0-9a-f]{4,}\.ts\.net\b",
    "a Tailscale number": r"\b100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b",
    "a device number": r"\b0000[0-9A-F]{4}-[0-9A-F]{16}\b",
    "an Apple team": r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\b",
    "a key": r"\b(?:sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_\w{30,}|xox[abprs]-[\w-]{10,}|AKIA[0-9A-Z]{16}|AIza[\w-]{35}|hf_[A-Za-z0-9]{30,}|tskey-[\w-]{10,})|-----BEGIN [A-Z ]*PRIVATE KEY-----\s+[A-Za-z0-9+/]{20}",
}
LEAVE = re.compile(r"(^|/)(package-lock\.json|Cargo\.lock)$")


def main():
    files = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT, capture_output=True, check=True).stdout.decode().split("\0")
    found = []
    for name in filter(None, files):
        path = os.path.join(ROOT, name)
        if not os.path.isfile(path) or LEAVE.search(name) or name == "tools/privacy_check.py":
            continue
        with open(path, "rb") as f:
            raw = f.read()
        if re.search(r"\.(jpe?g|png|webp|heic)$", name, re.I):
            for mark in (b"Exif\0\0", b"eXIf", b"http://ns.adobe.com/xap", b"GPSLatitude"):
                if mark in raw:
                    found.append(f"{name}: hidden data in the picture")
                    break
            continue
        words = raw.decode("utf-8", "ignore")
        for what, rule in RULES.items():
            for hit in re.finditer(rule, words):
                found.append(f"{name}:{words.count(chr(10), 0, hit.start()) + 1}: {what}")
    log = subprocess.run(["git", "log", "--all", "--format=%ae%n%ce"], cwd=ROOT, capture_output=True, text=True).stdout.split()
    found += [f"a commit carries a real mail address" for mail in set(log) if not mail.endswith(("@users.noreply.github.com", "noreply@github.com", "@example.com"))]
    print("\n".join(found) or f"{len(files) - 1} files, no personal details.")
    return bool(found)


if __name__ == "__main__":
    sys.exit(main())
