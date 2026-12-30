"""Hands a chat to the other model: a written brief plus the whole conversation, in a folder of its own."""
import os, re, time

BRIEF = """Write a handoff document for another AI that will take over this work and has not seen our conversation.
Reply with only the document, in Markdown, without using any tools. Be thorough and specific. Leave nothing important out. Use these sections:

# (a short project name)
## Goal - what I want and why
## Decisions - everything we settled, with the reasons
## Requirements - every feature, behavior, preference and limit I mentioned, as a checklist
## Ideas we rejected - and why
## Facts and links - research results, sources, names, numbers, file paths
## Plan - ordered steps, each small enough to check
## Open questions - what is still undecided, with your suggestion for each

Do not invent anything. If something was not discussed, say so."""

START = """You are taking over work from an earlier chat. Two files hold everything:
- {brief}: the handoff document. Read it first.
- {chat}: the full conversation. Check it when the handoff is unclear.

Read the handoff, tell me in a few lines what you will do, then start on the plan. {where}
Where a question is open, use the suggested answer and tell me, unless it would be hard to undo."""


def transcript(thread):
    """What was said, plus one line for each tool that was used."""
    out = []
    for turn in thread.get("turns", []):
        for item in turn.get("items", []):
            kind = item.get("type")
            if kind == "userMessage":
                words = [c.get("text", "") if c.get("type") == "text" else f"[skill: {c.get('name')}]" if c.get("type") == "skill" else "[picture]" for c in item.get("content", [])]
                out.append("## Me\n\n" + "\n".join(words))
            elif kind == "agentMessage" and item.get("text"):
                out.append("## Assistant\n\n" + item["text"])
            elif kind == "commandExecution":
                out.append("> Ran: " + " ".join(str(item.get("command", "")).split())[:300])
            elif kind == "mcpToolCall":
                out.append(f"> Used {item.get('tool')}: " + str(item.get("arguments", ""))[:300])
    return "\n\n".join(out) + "\n"


def folder_for(brief, projects):
    """A new folder named after the brief's heading."""
    heading = re.search(r"^#\s+(.+)$", brief, re.M)
    name = re.sub(r"[^A-Za-z0-9]+", "-", heading.group(1) if heading else "").strip("-").lower()[:40].strip("-")
    name = name or "project-" + time.strftime("%Y%m%d-%H%M")
    path, n = os.path.join(projects, name), 2
    while os.path.exists(path):
        path, n = os.path.join(projects, f"{name}-{n}"), n + 1
    os.makedirs(path)
    return path


def write(brief, chat, projects):
    folder = folder_for(brief, projects)
    paths = []
    for name, text in (("HANDOFF.md", brief.strip() + "\n"), ("CHAT.md", chat)):
        paths.append(os.path.join(folder, name))
        with open(paths[-1], "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    return folder, *paths
