"""The two files that tell Codex about the model on this computer: made for a new one, and kept in step with the model that was chosen."""
import json, os, re, shutil

HOME = os.path.join(os.path.expanduser("~"), ".codex")
PROFILE, CATALOG = os.path.join(HOME, "local.config.toml"), os.path.join(HOME, "local-models.json")
FORMS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "setup")
BEFORE = ".before-setup"


def context():
    try:
        with open(PROFILE, encoding="utf-8") as f:
            return int(re.search(r"^model_context_window\s*=\s*(\d+)", f.read(), re.M)[1])
    except (OSError, TypeError, ValueError):
        return 0


def put(path, words):
    if os.path.exists(path) and not os.path.exists(path + BEFORE):
        shutil.copyfile(path, path + BEFORE)  # as it was before the first setup
    with open(path + ".new", "w", encoding="utf-8", newline="\n") as f:
        f.write(words)
    os.replace(path + ".new", path)


def write(config, root):
    """Changes only the size of the memory and the name when the files are there already, so that what was added by hand stays."""
    os.makedirs(HOME, exist_ok=True)
    size = config["context"]
    compact = int(size * 0.86)  # a long chat is summed up before the model runs out of room
    if os.path.exists(PROFILE):
        with open(PROFILE, encoding="utf-8") as f:
            words = f.read()
        for key, value in (("model_context_window", size), ("model_auto_compact_token_limit", compact)):
            words = re.sub(rf"^{key}\s*=.*$", f"{key} = {value}", words, flags=re.M)
    else:
        with open(os.path.join(FORMS, "profile.toml"), encoding="utf-8") as f:
            words = f.read()
        node = shutil.which("node") or r"C:\Program Files\nodejs\node.exe"
        for key, value in {"ROOT": root, "HOME": os.path.expanduser("~"), "NODE": node, "CONTEXT": size, "COMPACT": compact}.items():
            words = words.replace("{" + key + "}", str(value))
    put(PROFILE, words)
    with open(CATALOG if os.path.exists(CATALOG) else os.path.join(FORMS, "catalog.json"), encoding="utf-8") as f:
        catalog = json.load(f)
    catalog["models"][0].update(display_name=config["name"], description="A model on this computer.", context_window=size, max_context_window=size, auto_compact_token_limit=compact)
    put(CATALOG, json.dumps(catalog, indent=1))


def back():
    """As the files were before the setup page changed them, or fitting to the setup that counts now."""
    for path in (PROFILE, CATALOG):
        if os.path.exists(path + BEFORE):
            os.replace(path + BEFORE, path)
