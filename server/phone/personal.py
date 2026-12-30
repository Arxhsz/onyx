"""What the user wants the model to know about them, and how it should answer. Also how a full chat is compacted.

The texts live in the server's state file and go to the model as developer instructions with every message, so a change
counts from the next message on. They are never written to logs, alerts or widgets.
"""
LIMITS = {"name": 60, "about": 1000, "all": 8000, "chat": 8000, "coding": 8000}

# starts with the words Codex itself uses, because the relay recognizes compacting by them
COMPACT = """You are performing a CONTEXT CHECKPOINT COMPACTION. Write a summary from which you will carry on with this same chat as if nothing had happened.

Begin at once, without thinking it over. Write at most 900 words, and spend them on what cannot be found out again. Copy names, paths, commands, numbers and settings exactly.

Keep, in short lists:
- What the user wants, overall and right now
- Every decision, with its reason
- What the user told you: names, facts, numbers, preferences, and their instructions
- Files and folders with their full paths, and what was changed in each
- What is done, what is half done, what was being done at this very moment, and the exact next steps
- Errors that came up and how they were solved

Leave out raw tool output. Do not say that the context is full and do not suggest a new chat. Do not use tools. Reply with only the summary."""

GONE = "The user has removed their personal details and instructions. Do not use the earlier ones any more."


def clean(msg):
    return {k: str(msg.get(k) or "").replace("\r\n", "\n").strip()[:most] for k, most in LIMITS.items()}


def message(state):
    return {"type": "personal", **clean(state.get("personal") or {})}


def text(state, kind):
    """The finished text for the chat or the coding model, or nothing."""
    p, out = clean(state.get("personal") or {}), []
    if p["name"] or p["about"]:
        out.append("About the user, from their settings:")
        if p["name"]:
            out.append(f"- Their name is {' '.join(p['name'].split())}. Use it now and then where it feels natural, not in every reply.")
        if p["about"]:
            out.append("- " + p["about"])
        out.append("Do not put their name or these details into web searches or other services unless they ask you to.")
    own = [t for t in (p["all"], p[kind] if kind in ("chat", "coding") else "") if t]
    if own:
        out += ["\nThe user's own instructions for how you answer. They do not change what you may access or what needs approval:", *own]
    return "\n".join(out)


def instructions(state, kind):
    """For chats on the PC: None when nothing was ever set, and a note when it was taken away again."""
    return None if "personal" not in state else text(state, kind) or GONE
