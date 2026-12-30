"""Command line for `codex app-server` with the local profile (app-server does not accept --profile)."""
import json, os, re, shutil, tomllib

HOME = os.path.expanduser("~")


def toml_value(v):
    if isinstance(v, dict):
        return "{" + ", ".join(f"{toml_key(k)} = {toml_value(x)}" for k, x in v.items()) + "}"
    return json.dumps(v)


def toml_key(k):
    return k if re.fullmatch(r"[\w-]+", k) else json.dumps(k)


def overrides(table, prefix=""):
    for k, v in table.items():
        if isinstance(v, dict) and k != "projects":
            yield from overrides(v, f"{prefix}{k}.")
        else:
            yield from ("-c", f"{prefix}{k}={toml_value(v)}")


def known(profile):
    """The profile without the switches for servers this PC does not have: Codex does not start when it finds one."""
    try:
        with open(os.path.join(HOME, ".codex", "config.toml"), "rb") as f:
            there = tomllib.load(f).get("mcp_servers", {})
    except OSError:
        there = {}
    servers = profile.get("mcp_servers", {})
    return {**profile, "mcp_servers": {k: v for k, v in servers.items() if k in there or "command" in v or "url" in v}}


def command(listen, *extra):
    with open(os.path.join(HOME, ".codex", "local.config.toml"), "rb") as f:
        profile = known(tomllib.load(f))
    way = os.path.join("node_modules", "@openai", "codex", "bin", "codex.js")
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "codex", way)  # the installer puts one here
    if not os.path.exists(script):
        script = os.path.join(os.path.dirname(shutil.which("codex")), way)
    return [shutil.which("node"), script, "app-server", "--listen", listen, *extra, *overrides(profile)]
