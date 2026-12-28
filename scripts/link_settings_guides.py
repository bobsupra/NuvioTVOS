#!/usr/bin/env python3
"""Links the settings named in Settings' guides to the settings themselves.

A setting's name in bold, `**Always Use My Servers**`, becomes a link Nuvio opens as a
button that goes to that setting: `[Always Use My Servers](setting:usenet_prefer_own_title)`.
On GitHub the link reads as its text. The link names the setting's title key from
SettingsSearchIndex.json (`=Title` for a title without a key), and when several settings
share that key, as many of `;group=`, `;leaf=`, `;page=`, `;editor=`, `;focus=` and `;category=` as tell it
apart (keys, or `=Text`; pages joined with `>`; values percent-encoded).

A name several settings share is linked only when the paragraph, its chapter or the
guide names the group or page of just one of them; the others are listed, to link by hand.

  python3 scripts/link_settings_guides.py          link the guides
  python3 scripts/link_settings_guides.py --check  fail when a link names no setting
"""

import json
import re
import sys
from pathlib import Path
from urllib.parse import quote, unquote

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "tvosApp" / "NuvioTV" / "Resources"
GUIDES = RESOURCES / "SettingsGuides"
INDEX = RESOURCES / "SettingsSearchIndex.json"

BOLD = re.compile(r"(?<!\[)\*\*([^*\n]+?)\*\*")
LINK = re.compile(r"\[([^\]\n]+)\]\(setting:([^)\s]+)\)")
LINKABLE = {"toggle", "option", "choice", "stepper", "text", "action", "feature"}


def load_index():
    data = json.loads(INDEX.read_text(encoding="utf-8"))
    pages = {name: info.get("titleText", "") for name, info in data.get("pages", {}).items()}
    entries = [e for e in data["entries"] if e.get("kind") in LINKABLE]
    return entries, pages


def key_of(entry):
    return entry.get("title") or "=" + quote(entry["titleText"])


def text_key(key, text):
    if key:
        return key
    return "=" + quote(text) if text else ""


def qualifiers(entry):
    """What tells settings with one key apart, in the order a link adds them."""
    editor = entry.get("editor") or {}
    focus = entry.get("focus") or {}
    return [
        ("group", text_key(entry.get("group"), entry.get("groupText"))),
        # Grouped Settings' page, such as each tracker's account page.
        ("leaf", entry.get("leaf") or ""),
        ("page", quote(">".join(entry.get("pages", [])))),
        ("editor", text_key(editor.get("title"), editor.get("titleText"))),
        ("focus", text_key(focus.get("group"), focus.get("groupText"))),
        ("category", quote(entry.get("category", ""))),
    ]


def target(entry, entries):
    """The link's target: the key, then the qualifiers needed to name just this setting."""
    key = key_of(entry)
    same = [e for e in entries if key_of(e) == key]
    params = []
    for name, value in qualifiers(entry):
        if len(same) <= 1:
            break
        params.append((name, value))
        same = [e for e in same if dict(qualifiers(e))[name] == value]
    return key + "".join(f";{n}={v}" for n, v in params)


def resolve(link, entries):
    """The settings a link names (one when it's right)."""
    key, *params = link.split(";")
    found = [e for e in entries if key_of(e) == key]
    for param in params:
        name, _, value = param.partition("=")
        found = [e for e in found if dict(qualifiers(e)).get(name) == value]
    return found


def places(entry, pages):
    editor = entry.get("editor") or {}
    focus = entry.get("focus") or {}
    names = [entry.get("groupText") or "", focus.get("groupText") or "", editor.get("titleText") or ""]
    names += [pages.get(p, "") for p in entry.get("pages", [])]
    names.append(entry.get("category", ""))
    return [n for n in names if n]


def choose(candidates, paragraph, chapter, guide_head, pages, guide_text=""):
    """The one setting the context points at, if there is one."""
    # A name only one setting has is still that setting only when the guide is about
    # its group or page ("Provider" in a Usenet table isn't AI Subtitles' provider).
    candidates = [c for c in candidates if any(n in guide_text for n in places(c, pages)[:-1])] or []
    if not candidates:
        return None
    if len({target(c, candidates) for c in candidates}) == 1:
        return candidates[0]
    scored = []
    for c in candidates:
        score = 0
        for i, name in enumerate(places(c, pages)):
            weight = 3 if i < 3 else 2
            if name in paragraph:
                score += 3 * weight
            elif name in chapter:
                score += 2 * weight
            elif name in guide_head:
                score += weight
        scored.append((score, c))
    scored.sort(key=lambda s: -s[0])
    if scored[0][0] > 0 and (len(scored) == 1 or scored[0][0] > scored[1][0]):
        return scored[0][1]
    return None


def link_guide(path, entries, pages, by_title, unresolved):
    lines = path.read_text(encoding="utf-8").split("\n")
    guide_head = "\n".join(l for l in lines[:6])
    guide_text = "\n".join(lines)
    chapter = ""
    in_code = False
    out = []
    linked = 0
    for line in lines:
        if line.startswith("```"):
            in_code = not in_code
        if in_code or line.startswith("#"):
            if line.startswith("## "):
                chapter = line[3:]
            out.append(line)
            continue

        def replace(match):
            nonlocal linked
            name = match.group(1).strip()
            candidates = by_title.get(name)
            if not candidates:
                return match.group(0)
            entry = choose(candidates, line, chapter, guide_head, pages, guide_text)
            if entry is None:
                unresolved.append(f"{path.name}: {name} ({len(candidates)} settings)")
                return match.group(0)
            linked += 1
            return f"[{name}](setting:{target(entry, entries)})"

        out.append(BOLD.sub(replace, line))
    path.write_text("\n".join(out), encoding="utf-8")
    return linked


def check(entries):
    problems = []
    for path in sorted(GUIDES.glob("*.md")):
        for match in LINK.finditer(path.read_text(encoding="utf-8")):
            found = resolve(match.group(2), entries)
            if len(found) != 1:
                problems.append(f"{path.name}: [{match.group(1)}](setting:{match.group(2)}) names {len(found)} settings")
    return problems


def main():
    entries, pages = load_index()
    if "--check" in sys.argv:
        problems = check(entries)
        for p in problems:
            print(p)
        sys.exit(1 if problems else 0)
    by_title = {}
    for e in entries:
        by_title.setdefault(e["titleText"], []).append(e)
    unresolved = []
    total = 0
    for path in sorted(GUIDES.glob("*.md")):
        total += link_guide(path, entries, pages, by_title, unresolved)
    print(f"{total} settings linked")
    for u in sorted(set(unresolved)):
        print("not linked, several settings:", u)
    problems = check(entries)
    for p in problems:
        print(p)
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
