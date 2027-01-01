#!/usr/bin/env python3
"""Drift sentinel: has a vendor changed the hook contract Pulse was checked
against?

For each agent's hooks block in docs/vendor-formats.json (only the hook
contract is kept; Pulse reads no vendor file):

- ``source: "repo"`` — a blob-less clone of the vendor repository; the
  commits since the pinned one that touched a ``watch`` path are listed, and
  when there are any, the watched files are read at the pin and at the head
  and compared as a contract: the event-shaped names they spell (quoted, in
  the agent's own naming style).
- ``source: "docs"`` — each URL is fetched and its text compared the same
  way against the installed ``events`` and the ``known`` list of every event
  the page documented when it was last checked.

Red (exit 1) means the contract may be broken: an installed event no longer
appears, a watched file is gone, or a source could not be read. A new
event-shaped name is a yellow warning — someone should read it, it may be a
wait Pulse can show — and so is a commit that touched the files but changed
no name. The old sentinel went red on any touched file, every week, and was
read by nobody; this one is red when it matters.

It never edits anything: it reads public sources and prints.

Run: python3 scripts/vendor_drift.py [--only pi,codex] [--workdir DIR]
"""
from __future__ import annotations

import argparse
import html
import json
import re
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "docs" / "vendor-formats.json"

QUOTE = r"""["'`]"""
STYLES = {
    # session.created, permission.asked
    "dotted": re.compile(QUOTE + r"([a-z]+(?:\.[a-z]+)+)" + QUOTE),
    # tool_execution_start
    "snake": re.compile(QUOTE + r"([a-z]+(?:_[a-z]+)+)" + QUOTE),
    # SessionStart, PostToolUse (two humps or more: one word is too common)
    "pascal": re.compile(QUOTE + r"([A-Z][a-z]+(?:[A-Z][a-z]+)+)" + QUOTE),
    # sessionStart, postToolUse
    "camel": re.compile(QUOTE + r"([a-z]+(?:[A-Z][a-z]+)+)" + QUOTE),
}


def style_of(events: list[str]) -> str:
    """The naming style of an agent's installed events (the most common)."""
    votes = {"dotted": 0, "snake": 0, "pascal": 0, "camel": 0}
    for event in events:
        if "." in event:
            votes["dotted"] += 1
        elif "_" in event:
            votes["snake"] += 1
        elif event[:1].isupper():
            votes["pascal"] += 1
        else:
            votes["camel"] += 1
    return max(votes, key=votes.get)


def names(text: str, style: str) -> set[str]:
    """Event-shaped names a text spells, quoted, in one style."""
    return set(STYLES[style].findall(text))


def spells(text: str, event: str) -> bool:
    """The text names this event as a whole word."""
    return re.search(r"(?<![\w.])" + re.escape(event) + r"(?![\w])", text) is not None


def git(*args: str, cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(["git", *args], cwd=cwd, check=check, capture_output=True, text=True, timeout=600)


def show(clone: Path, rev: str, path: str) -> str | None:
    """A file's text at a revision; None when it is not there."""
    result = git("show", f"{rev}:{path}", cwd=clone, check=False)
    return result.stdout if result.returncode == 0 else None


def fetch(url: str) -> str:
    """A docs page as text, its code spans kept in backticks. A Claude Code
    page is read as its Markdown source (`<page>.md`)."""
    if url.startswith("https://code.claude.com/docs/") and not url.endswith(".md"):
        url += ".md"
    request = urllib.request.Request(url, headers={"User-Agent": "pulse-vendor-drift"})
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read().decode("utf-8", errors="replace")
    # Headings (an event is documented under its own) become Markdown ones.
    raw = re.sub(r"<h([2-4])[^>]*>(.*?)</h\1>",
                 lambda m: "\n" + "#" * int(m.group(1)) + " " + re.sub(r"<[^>]+>", "", m.group(2)) + "\n",
                 raw, flags=re.S)
    raw = re.sub(r"</?code[^>]*>", "`", raw)
    return html.unescape(re.sub(r"<[^>]+>", " ", raw))


def headed(text: str, style: str) -> set[str]:
    """Names a docs page gives a heading of their own, in one style: how a
    hooks page documents an event (a type or a field is not headed)."""
    found = set()
    for title in re.findall(r"(?m)^#{2,4}[ \t]+`?([A-Za-z_.]+)`?[ \t]*$", text):
        if STYLES[style].fullmatch(f'"{title}"'):
            found.add(title)
    # A name of one word ("Interrupt") is an event only where the page lists its events.
    if style == "pascal":
        listed = re.search(r"(?ms)^##[ \t]+(?:Hook )?[Ee]vents[ \t]*$(.*?)(?=^##[ \t]|\Z)", text)
        if listed:
            found.update(re.findall(r"(?m)^###[ \t]+`?([A-Z][a-z]+)`?[ \t]*$", listed.group(1)))
    return found


class Report:
    def __init__(self) -> None:
        self.red: list[str] = []
        self.yellow: list[str] = []

    def error(self, text: str) -> None:
        self.red.append(text)
        print(f"::error::{text}")

    def warn(self, text: str) -> None:
        self.yellow.append(text)
        print(f"::warning::{text}")


def check_repo(label: str, repo: str, pin: str, watch: list[str], branch: str | None,
               events: list[str], work: Path, clones: dict[str, Path], report: Report) -> None:
    head = f"origin/{branch}" if branch else "HEAD"
    try:
        if repo not in clones:
            parts = repo.rstrip("/").split("/")
            target = work / parts[-2] / parts[-1]
            if not target.exists():
                target.parent.mkdir(parents=True, exist_ok=True)
                git("clone", "--quiet", "--filter=blob:none", "--no-checkout", repo, str(target))
            clones[repo] = target
        clone = clones[repo]
        log = git("log", "--format=%h %cs %s", f"{pin}..{head}", "--", *watch, cwd=clone).stdout.strip()
    except subprocess.CalledProcessError as error:
        report.error(f"could not check {label}: {repo} — {error.stderr.strip() or error}")
        return
    except subprocess.TimeoutExpired:
        report.error(f"could not check {label}: {repo} — timed out")
        return
    if not log:
        print(f"{label}: unchanged since {pin[:12]}")
        return
    commits = log.splitlines()
    style = style_of(events)
    before: set[str] = set()
    after: set[str] = set()
    text_before = ""
    text_after = ""
    for path in watch:
        old = show(clone, pin, path)
        new = show(clone, head, path)
        if new is None:
            report.error(f"{label}: watched file {path} is gone on {head} — find where the contract moved")
            continue
        text_before += "\n" + (old or "")
        text_after += "\n" + new
        before |= names(old or "", style)
        after |= names(new, style)
    lost = [event for event in events if spells(text_before, event) and not spells(text_after, event)]
    for event in lost:
        report.error(f"{label}: installed event {event!r} no longer appears in its watched files")
    added = sorted(after - before - set(events))
    if added:
        report.warn(f"{label}: new event-shaped names since {pin[:12]}: {', '.join(added[:30])}"
                    + (f" … +{len(added) - 30}" if len(added) > 30 else "")
                    + " — read them: one may be a wait Pulse can show")
    if not lost and not added:
        print(f"{label}: {len(commits)} commit(s) touched its files; the contract's names did not change")
    for line in commits[:12]:
        print(f"    {line}")
    if len(commits) > 12:
        print(f"    … {len(commits) - 12} more")


def check_docs(label: str, urls: list[str], events: list[str], known: list[str], report: Report) -> None:
    pages: list[str] = []
    for url in urls:
        try:
            pages.append(fetch(url))
        except Exception as error:  # a page that cannot be read is a red, not a pass
            report.error(f"could not check {label}: {url} — {error}")
            return
    text = "\n".join(pages)
    missing = [event for event in events if not spells(text, event)]
    for event in missing:
        report.error(f"{label}: installed event {event!r} is no longer documented")
    style = style_of(events)
    # The first URL is the hooks page itself: its headings are the events
    # (the others are reference pages whose headings are types and tools).
    seen = {name for name in headed(pages[0], style) if not name.endswith("HookInput")}
    new = sorted(seen - set(known) - set(events))
    if not known:
        report.warn(f"{label}: no `known` list to compare against; documented now: {', '.join(sorted(seen)[:40])}")
    elif new:
        report.warn(f"{label}: documented event-shaped names not in `known`: {', '.join(new[:30])}"
                    " — read them, then add them to `known` (or install one)")
    if not missing and not new and known:
        print(f"{label}: every installed event still documented; nothing new")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", default="")
    parser.add_argument("--workdir", default="")
    parser.add_argument("--no-docs", action="store_true", help="skip docs sources (no web fetch)")
    options = parser.parse_args()
    only = {item for item in options.only.split(",") if item}

    agents = json.loads(MANIFEST.read_text(encoding="utf-8"))["agents"]
    work = Path(options.workdir or tempfile.mkdtemp(prefix="vendor-drift-"))
    work.mkdir(parents=True, exist_ok=True)
    report = Report()
    clones: dict[str, Path] = {}

    for raw, entry in sorted(agents.items()):
        hooks = entry.get("hooks")
        if not isinstance(hooks, dict) or (only and raw not in only):
            continue
        events = hooks.get("events", [])
        label = f"{raw} hooks"
        if hooks.get("source") == "repo":
            # One commit, or one per release line it supports (`pins`, each
            # with the branch that line is released from).
            for item in hooks.get("pins") or [{"commit": hooks["commit"], "watch": hooks["watch"]}]:
                line = f"{label} {item['line']}" if item.get("line") else label
                check_repo(line, hooks["repo"], item["commit"], item["watch"], item.get("branch"),
                           events, work, clones, report)
        elif hooks.get("source") == "docs" and not options.no_docs:
            check_docs(label, hooks.get("urls", []), events, hooks.get("known", []), report)

    if report.red:
        print(f"::error::hook contract may have moved ({len(report.red)}) — read it, fix the receiver and "
              "test, move the pin")
        return 1
    if report.yellow:
        print(f"{len(report.yellow)} warning(s): read them; the contract's installed names all still hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
