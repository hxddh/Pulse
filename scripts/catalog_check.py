#!/usr/bin/env python3
"""Catalog gate: one agent roster — `AgentID` in PulseKit/Agents/Agents.swift
and one adapter file per agent beside it — and every promise made about it.

The checks are the ones that guard a real fact; prose checks went.

1. Roster — `Agents.all` has one `AgentSpec` per `AgentID` case, in
   declaration order (process-rule precedence), each declared in its own
   adapter file under PulseKit/Agents/; no source outside that folder spells
   an installed vendor event (one adapter per agent: nothing else reads a
   vendor's events).
2. Processes — agent processes come from the kernel's table (libproc,
   `AgentProcesses.swift`): no `ps`, no `lsof`, no subprocess; and Cursor's
   private worker daemon is denied.
3. Privacy — AppleScript only inside the Terminal/iTerm tab focus (macOS's
   own Automation prompt is the consent); no network connection at all;
   no enumeration of every running app; and no tokens, context, cost or
   plan: no source reads `usage`, `token_count`, `rate_limits`, `cost` (or
   their cousins) from a payload or a module's event — an owner decision.
   The debug log (mirrored, public, to the unified log) interpolates no
   session id, path, error description or payload words: those go through
   `DebugLog.key` / `error` / `file`.
4. Vendor sources — every agent has an entry in
   docs/vendor-formats.json with a `hooks` block: the roster is exactly the
   nine supported agents; each has a `HookContract` whose events are never
   a gating event, and its manifest entry names the source it was read from
   (repo + full commit, or docs URLs), the date, the same event list and a
   test file that mentions the agent; fields no primary source confirms are
   listed as `unverified` (a non-empty list of strings, when present).
5. Fixtures — every installed event has a recorded payload,
   PulseBar/Tests/Fixtures/hooks/<agent>/<event>.json (variants
   `<event>@<variant>.json`), every fixture names an installed event and is
   a JSON object, and `expected.json` says what each one becomes — exactly
   the fixture files (and, in `fields`, some of their columns).
   VendorFormatTests feeds them through the receiver; scripts/e2e.sh
   through the packaged app.

Run: python3 scripts/catalog_check.py
"""
from __future__ import annotations

import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "PulseBar" / "Sources"
AGENTS = SOURCES / "PulseKit" / "Agents"
CATALOG = AGENTS / "Agents.swift"
MANIFEST = ROOT / "docs" / "vendor-formats.json"
TESTS = ROOT / "PulseBar" / "Tests" / "PulseBarTests"
FIXTURES = ROOT / "PulseBar" / "Tests" / "Fixtures" / "hooks"
# The owner's roster. Adding an agent is a product decision.
ROSTER = ["claude", "codex", "cursor", "pi", "copilot", "opencode", "antigravity", "qwen", "droid"]


@dataclass
class Agent:
    case: str          # Swift case name, e.g. commandCode
    raw: str           # raw value, e.g. command_code
    display: str
    waiting: str       # hooks | none
    hook_format: str   # HookFormat case
    hook_events: list[str]
    file: str          # its adapter file


def swift_file(name: str) -> Path:
    """A Swift source by file name, in whichever target holds it."""
    hits = sorted(SOURCES.rglob(name))
    if len(hits) != 1:
        raise SystemExit(f"catalog_check: expected one {name}, found {len(hits)}")
    return hits[0]


def cases(text: str) -> list[tuple[str, str]]:
    """(case name, raw value) of `AgentID`, in declaration order."""
    block = re.search(r"enum AgentID[^{]*\{(.*?)\n\n", text, re.S)
    if not block:
        raise SystemExit("catalog_check: enum AgentID not found in Agents.swift")
    out: list[tuple[str, str]] = []
    for line in block.group(1).splitlines():
        line = line.strip()
        if not line.startswith("case "):
            continue
        for part in line[len("case "):].split(","):
            part = part.strip()
            if not part:
                continue
            m = re.match(r'(\w+)\s*=\s*"([^"]+)"', part)
            out.append((m.group(1), m.group(2)) if m else (part, part.rstrip("_")))
    return out


def adapters() -> dict[str, Path]:
    """Adapter file of each `AgentSpec` declared under Agents/, by case name."""
    out: dict[str, Path] = {}
    for path in sorted(AGENTS.glob("*.swift")):
        for m in re.finditer(r"static let \w+ = AgentSpec\(\s*\n\s*id: \.(\w+),", path.read_text(encoding="utf-8")):
            if m.group(1) in out:
                raise SystemExit(f"catalog_check: {m.group(1)} has two specs ({out[m.group(1)].name}, {path.name})")
            out[m.group(1)] = path
    return out


def agents(text: str) -> list[Agent]:
    """The specs in `Agents.all` order, read from their adapter files."""
    raw_of = dict(cases(text))
    files = adapters()
    listed = re.search(r"static let all: \[AgentSpec\] = \[(.*?)\]", text, re.S)
    order = re.findall(r"\.(\w+)", listed.group(1)) if listed else []
    out: list[Agent] = []
    for case in order:
        path = files.get(case)
        if path is None:
            raise SystemExit(f"catalog_check: Agents.all lists .{case}, which no adapter file declares")
        chunk = path.read_text(encoding="utf-8")
        # The installed events, read from code only: a comment that names a
        # HookEvent is not one.
        code = re.sub(r"/\*.*?\*/", "", chunk, flags=re.S)
        code = re.sub(r"//[^\n]*", "", code)
        hook_events = re.findall(r'HookEvent\(\s*"([^"]+)"', code)
        if len(hook_events) != len(set(hook_events)):
            raise SystemExit(f"catalog_check: {path.name}: an event is installed twice")

        def field(name: str) -> str:
            m = re.search(rf"\n        {name}: ([^\n]*)", chunk)
            if not m:
                raise SystemExit(f"catalog_check: {path.name}: spec field {name} missing")
            return m.group(1).rstrip(",").strip()

        fmt = re.search(r"\n            format: \.(\w+)", chunk)
        out.append(Agent(
            case=case,
            raw=raw_of.get(case, case),
            display=field("displayName").strip('"'),
            waiting=field("waiting").lstrip("."),
            hook_format=fmt.group(1) if fmt else "",
            hook_events=hook_events,
            file=path.name,
        ))
    missing = sorted(set(files) - set(order))
    if missing:
        raise SystemExit(f"catalog_check: adapters {missing} are not in Agents.all")
    return out


# 1 · roster -----------------------------------------------------------------

def check_roster(text: str, roster: list[Agent], problems: list[str]) -> None:
    names = [case for case, _ in cases(text)]
    specs = [agent.case for agent in roster]
    if sorted(specs) != sorted(names) or len(specs) != len(set(specs)):
        missing = sorted(set(names) - set(specs))
        extra = sorted(set(specs) - set(names))
        problems.append(f"catalog specs ≠ AgentID cases (missing {missing}, extra {extra})")
    if specs != names:
        problems.append("Agents.all must follow AgentID declaration order (process-rule precedence)")
    # One adapter per agent: a vendor event is spelled only in its adapter
    # (and the shared gating / activity sets beside them in Agents.swift).
    events = {event for agent in roster for event in agent.hook_events}
    for path in sorted(SOURCES.rglob("*.swift")):
        if AGENTS in path.parents:
            continue
        code = re.sub(r"/\*.*?\*/", "", path.read_text(encoding="utf-8"), flags=re.S)
        code = re.sub(r"//[^\n]*", "", code)
        for literal in sorted(set(re.findall(r'"([A-Za-z_.]+)"', code)) & events):
            problems.append(f"{path.name}: spells the vendor event {literal!r} — an event is read only by its "
                            "agent's adapter in PulseKit/Agents/")


# 2 · processes --------------------------------------------------------------

def check_processes(text: str, problems: list[str]) -> None:
    cursor = (AGENTS / "Cursor.swift").read_text(encoding="utf-8") if (AGENTS / "Cursor.swift").exists() else ""
    if '"worker start"' not in cursor or '"--worker-dir"' not in cursor:
        problems.append("Cursor's private worker daemon must be denied — it is infrastructure, not a session")
    scan = swift_file("AgentProcesses.swift").read_text(encoding="utf-8")
    if "proc_listallpids" not in scan or "KERN_PROCARGS2" not in scan:
        problems.append("AgentProcesses must read the process table through libproc and KERN_PROCARGS2")
    for path in sorted(SOURCES.rglob("*.swift")):
        source = re.sub(r"//[^\n]*", "", path.read_text(encoding="utf-8"))
        if re.search(r'"/(usr/)?s?bin/(ps|lsof)"', source):
            problems.append(f"{path.name}: no ps or lsof subprocess — the process table is libproc")
        # A subprocess is a click's action, never an observation: only the
        # landing runs one (tmux, open, osascript, a terminal's own CLI), and
        # Settings' "Test connection" runs the installed launcher once —
        # through the bounded ProcessIO, and never through a shell. The one
        # exception (an owner decision): GitChanges reads what a turn changed
        # as it ends, with nothing the repository's config names run.
        if path.name != "ProcessIO.swift" and re.search(r"\bProcess\s*\(\s*\)", source):
            problems.append(f"{path.name}: a subprocess runs only through ProcessIO")
        if path.name not in ("TerminalFocus.swift", "ConnectionTest.swift", "GitChanges.swift", "ProcessIO.swift") and "ProcessIO.run" in source:
            problems.append(f"{path.name}: only TerminalFocus and ConnectionTest (on a click) and GitChanges (as a turn ends) run a subprocess")
    git = re.sub(r"//[^\n]*", "", swift_file("GitChanges.swift").read_text(encoding="utf-8"))
    for guard in ('"GIT_OPTIONAL_LOCKS": "0"', '"GIT_ALLOW_PROTOCOL": "none"', '"core.fsmonitor", "false"',
                  '"--no-ext-diff"', '"--no-textconv"', '"--no-show-signature"'):
        if guard not in git:
            problems.append(f"GitChanges must keep {guard}: it writes nothing, connects to nothing and runs nothing the repository names")
    focus = re.sub(r"//[^\n]*", "", swift_file("TerminalFocus.swift").read_text(encoding="utf-8"))
    if re.search(r'"/(usr/)?bin/(env|sh|bash|zsh|dash|fish)"', focus):
        problems.append("TerminalFocus runs a program directly, never a shell or env (a GUI app has no PATH)")


# 3 · privacy ----------------------------------------------------------------

def check_privacy(problems: list[str]) -> None:
    focus = swift_file("TerminalFocus.swift").read_text(encoding="utf-8")
    scripts = "/usr/bin/osascript" in focus or "tell application" in focus
    if scripts and "focusTTY" not in focus:
        problems.append("AppleScript is allowed only inside the Terminal/iTerm tab focus")
    for path in sorted(SOURCES.rglob("*.swift")):
        source = re.sub(r"//[^\n]*", "", path.read_text(encoding="utf-8"))
        if path.name != "TerminalFocus.swift" and ("/usr/bin/osascript" in source or "NSAppleScript" in source):
            problems.append(f"{path.name}: AppleScript lives only in TerminalFocus")
        # Pulse makes no network connection: no update check, no telemetry.
        if re.search(r"\b(URLSession|URLRequest|NWConnection|NWPathMonitor|CFStream|CFSocket)\b", source):
            problems.append(f"{path.name}: Pulse makes no network connection")
    for name in ("TerminalFocus.swift", "SingleInstanceGuard.swift"):
        source = swift_file(name).read_text(encoding="utf-8")
        if re.search(r"NSWorkspace\.shared\.runningApplications\b", source) or (
            "runningApplications" in source and not re.search(
            r"runningApplications\s*\(withBundleIdentifier:", source
        )):
            problems.append(f"{name} must not enumerate every running app")
    check_no_tokens(problems)
    check_log_lines(problems)


# The debug log is mirrored, public, to the unified log: a line may carry
# counts, states, agent names and event names — never a session id, a path,
# an error's description (it names files) or a payload's words. A row key
# goes through `DebugLog.key`, an error through `DebugLog.error`, a file
# through `DebugLog.file`; the receiver's reason and an event's name through
# `Connection.reportReason` / `reportEvent`. QA code never ships and is not
# checked.
LOG_SAFE = ("DebugLog.key(", "DebugLog.error(", "DebugLog.file(",
            "Connection.reportReason(", "Connection.reportEvent(")
LOG_RISKY = re.compile(
    r"localizedDescription|\.path\b|\burl\b|\bcwd\b|\bproject\b|\btitle\b|\bprompt\b"
    r"|\bkey\b|\bid\b|\bmessage\b|\bsession\b|\bpayload\b|\btext\b|\bcommand\b"
)


def log_calls(code: str):
    """Each `DebugLog.write(...)` call's argument text and its line number."""
    start = 0
    while (at := code.find("DebugLog.write(", start)) != -1:
        i = at + len("DebugLog.write(")
        depth, j = 1, i
        while j < len(code) and depth:
            depth += {"(": 1, ")": -1}.get(code[j], 0)
            j += 1
        yield code[i:j - 1], code.count("\n", 0, at) + 1
        start = j


def interpolations(arg: str):
    """The expressions inside `\\(...)` in a string literal argument."""
    k = 0
    while (at := arg.find("\\(", k)) != -1:
        i, depth = at + 2, 1
        j = i
        while j < len(arg) and depth:
            depth += {"(": 1, ")": -1}.get(arg[j], 0)
            j += 1
        yield arg[i:j - 1]
        k = j


def check_log_lines(problems: list[str]) -> None:
    for path in sorted(SOURCES.rglob("*.swift")):
        if "PulseQA" in path.parts or path.name == "DebugLog.swift":
            continue
        code = re.sub(r"(?m)^[ \t]*//.*$", "", path.read_text(encoding="utf-8"))
        for arg, number in log_calls(code):
            for expr in interpolations(arg):
                if expr.strip().startswith(LOG_SAFE):
                    continue
                if LOG_RISKY.search(expr):
                    problems.append(f"{path.name}:{number}: debug log interpolates {expr.strip()!r} — "
                                    "a key, path, error or payload goes through DebugLog.key/error/file")


# Tokens, context, cost and plan are not shown — a decision. A payload key
# or a module's event field that carries them is never read. Legitimate
# unrelated uses of a word, if one ever appears, are listed here with why.
USAGE_KEYS = [
    "usage", "token_count", "tokenCount", "rate_limits", "rateLimits", "cost", "total_cost_usd",
    "cost_usd", "input_tokens", "output_tokens", "total_tokens", "cache_read_input_tokens",
    "context_window", "contextWindow", "plan_type", "planType",
]
USAGE_ALLOWED: dict[str, str] = {}
USAGE_LITERAL = re.compile(r"""["'](""" + "|".join(re.escape(k) for k in USAGE_KEYS) + r""")["']""")
USAGE_MEMBER = re.compile(r"\.(" + "|".join(re.escape(k) for k in USAGE_KEYS) + r")\b")


def check_no_tokens(problems: list[str]) -> None:
    for path in sorted(SOURCES.rglob("*.swift")):
        code = re.sub(r"/\*.*?\*/", "", path.read_text(encoding="utf-8"), flags=re.S)
        code = re.sub(r"(?m)^\s*//.*$", "", code)
        code = re.sub(r"\s//[^\n\"]*$", "", code, flags=re.M)
        for pattern in (USAGE_LITERAL, USAGE_MEMBER):
            for match in pattern.finditer(code):
                if path.name in USAGE_ALLOWED:
                    continue
                number = code.count("\n", 0, match.start()) + 1
                problems.append(f"{path.name}:{number}: reads {match.group(1)!r} — tokens, context, cost and "
                                "plan are not shown (a decision); the last step comes from events only")


SHA = re.compile(r"^[0-9a-f]{40}$")
DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


# 4 · vendor sources: hook contracts ---------------------------------------------------------

def check_hooks(text: str, roster: list[Agent], problems: list[str]) -> None:
    raws = [a.raw for a in roster]
    if sorted(raws) != sorted(ROSTER):
        problems.append(f"roster must be exactly {ROSTER}, found {raws}")
    gating = re.search(r"gatingEvents: Set<String> = \[(.*?)\]", text, re.S)
    listed = set(re.findall(r'"([^"]+)"', gating.group(1))) if gating else set()
    for must in ("PreToolUse", "preToolUse", "beforeShellExecution", "beforeSubmitPrompt", "BeforeTool", "tool.execute.before"):
        if must not in listed:
            problems.append(f"HookContract.gatingEvents must list {must}")
    # A red lamp must have a way to go out besides the end of the turn: an
    # agent that can raise a block installs an event that answers it (a tool
    # ran after it, or the vendor's own "replied"). Per-tool activity is
    # what makes a stall meaningful, so it is never a gating event either.
    tool_block = re.search(r"toolActivityEvents: Set<String> = \[(.*?)\]", text, re.S)
    tool_events = set(re.findall(r'"([^"]+)"', tool_block.group(1))) if tool_block else set()
    answer_block = re.search(r"answerEvents: Set<String> = toolActivityEvents\.union\(\[(.*?)\]\)", text, re.S)
    answer_events = tool_events | (set(re.findall(r'"([^"]+)"', answer_block.group(1))) if answer_block else set())
    if not tool_events or not answer_block:
        problems.append("HookContract.toolActivityEvents / answerEvents not found in Agents.swift")
    for event in sorted(tool_events & listed):
        problems.append(f"HookContract.toolActivityEvents lists {event}, a gating event")
    for agent in roster:
        if agent.waiting == "hooks" and not set(agent.hook_events) & answer_events:
            problems.append(f"hooks — {agent.raw}: can raise a block but installs no event that answers it "
                            f"(one of {sorted(answer_events)})")
    for raw, needed in (("copilot", "postToolUse"), ("codex", "PostToolUse"), ("claude", "PostToolUse"), ("pi", "tool_execution_end"),
                        ("opencode", "message.part.updated"), ("opencode", "session.tool.success"),
                        ("cursor", "afterShellExecution"), ("antigravity", "PostToolUse"),
                        ("qwen", "PostToolUse"), ("droid", "PostToolUse")):
        agent = next((a for a in roster if a.raw == raw), None)
        if agent and needed not in agent.hook_events:
            problems.append(f"hooks — {raw}: {needed} is its per-tool activity (the answer to a block, the stall rule)")
    try:
        manifest = json.loads(MANIFEST.read_text(encoding="utf-8")).get("agents", {})
    except (OSError, json.JSONDecodeError):
        manifest = {}
    known = {a.raw for a in roster}
    for raw in manifest:
        if raw not in known:
            problems.append(f"vendor sources — {raw}: in the manifest but not in the catalog")
    for agent in roster:
        entry = manifest.get(agent.raw) or {}
        if set(entry) - {"hooks"}:
            problems.append(f"vendor sources — {agent.raw}: only a hooks block is kept (Pulse reads no vendor file); "
                            f"found {sorted(set(entry) - {'hooks'})}")
        if not agent.hook_format or not agent.hook_events:
            problems.append(f"hooks — {agent.raw}: no HookContract with events in {agent.file}")
            continue
        for event in agent.hook_events:
            if event in listed:
                problems.append(f"hooks — {agent.raw}: {event} is a gating event and is never installed")
        if agent.raw == "codex" and "PermissionRequest" in agent.hook_events:
            problems.append("hooks — codex: PermissionRequest fires before Codex's own auto-review (fake Waiting)")
        hooks = (manifest.get(agent.raw) or {}).get("hooks")
        if not isinstance(hooks, dict):
            problems.append(f"hooks — {agent.raw}: vendor-formats.json needs a hooks block (source, events)")
            continue
        source = hooks.get("source")
        if source == "repo":
            if not str(hooks.get("repo", "")).startswith("https://github.com/"):
                problems.append(f"hooks — {agent.raw}: repo must be a https://github.com/ URL")
            # One pin (commit + watch), or one per release line the adapter
            # supports at once (pins: line, branch, commit, watch).
            pins = hooks.get("pins")
            if pins is None:
                pins = [{"line": "", "commit": hooks.get("commit"), "watch": hooks.get("watch")}]
            elif "commit" in hooks or "watch" in hooks or not isinstance(pins, list) or not pins:
                problems.append(f"hooks — {agent.raw}: pins is a non-empty list, and replaces commit / watch")
                pins = []
            for pin in pins:
                label = f"{agent.raw}{' ' + str(pin.get('line')) if pin.get('line') else ''}"
                if not SHA.match(str(pin.get("commit", ""))):
                    problems.append(f"hooks — {label}: commit must be the full 40-hex SHA that was read")
                if not pin.get("watch"):
                    problems.append(f"hooks — {label}: watch must list the vendor files that define the hooks")
                if "pins" in hooks and not (pin.get("line") and pin.get("branch")):
                    problems.append(f"hooks — {label}: each pin names its line and the branch it follows")
        elif source == "docs":
            if not hooks.get("urls"):
                problems.append(f"hooks — {agent.raw}: docs hooks list the URLs read")
        else:
            problems.append(f"hooks — {agent.raw}: hooks source must be repo or docs")
        if not DATE.match(str(hooks.get("checked", ""))):
            problems.append(f"hooks — {agent.raw}: checked must be the YYYY-MM-DD the source was read")
        if sorted(hooks.get("events", [])) != sorted(agent.hook_events):
            problems.append(f"hooks — {agent.raw}: manifest events {hooks.get('events')} ≠ catalog {agent.hook_events}")
        unverified = hooks.get("unverified")
        if unverified is not None and (not isinstance(unverified, list) or not unverified
                                       or not all(isinstance(f, str) and f.strip() for f in unverified)):
            problems.append(f"hooks — {agent.raw}: unverified is a non-empty list of the fields no primary "
                            "source confirms")
        tests = hooks.get("tests", [])
        if not tests:
            problems.append(f"hooks — {agent.raw}: name at least one test that exercises this contract")
        needles = {agent.raw.lower(), agent.display.lower()}
        for test in tests:
            path = TESTS / test
            if not path.exists():
                problems.append(f"hooks — {agent.raw}: test file {test} does not exist")
            elif not any(n in path.read_text(encoding="utf-8").lower() for n in needles):
                problems.append(f"hooks — {agent.raw}: {test} never mentions {agent.display}")


# 5 · fixtures ------------------------------------------------------------------

def check_fixtures(roster: list[Agent], problems: list[str]) -> None:
    try:
        root = json.loads((FIXTURES / "expected.json").read_text(encoding="utf-8"))
        expected = root.get("expected", {})
        fields = root.get("fields", {})
    except (OSError, json.JSONDecodeError) as error:
        problems.append(f"fixtures — {FIXTURES.relative_to(ROOT)}/expected.json unreadable: {error}")
        expected, fields = {}, {}
    # `fields` pins columns of a fixture's line (VendorFormatTests): only a
    # fixture expected.json names, only columns the test reads.
    columns = {"tool", "cat", "err", "took", "meta", "sub", "message"}
    for key, pinned in sorted(fields.items()):
        if key not in expected:
            problems.append(f"fixtures — fields names {key}, which expected.json does not")
        if not isinstance(pinned, dict) or not set(pinned) <= columns \
                or not all(isinstance(v, str) for v in pinned.values()):
            problems.append(f"fixtures — {key}: fields pins string values of {sorted(columns)} only")
    seen: set[str] = set()
    for agent in roster:
        folder = FIXTURES / agent.raw
        files = sorted(folder.glob("*.json")) if folder.is_dir() else []
        names = {f.stem for f in files}
        for event in agent.hook_events:
            if event not in names:
                problems.append(f"fixtures — {agent.raw}: installed event {event} has no recorded payload "
                                f"({folder.relative_to(ROOT)}/{event}.json)")
        for f in files:
            event = f.stem.split("@", 1)[0]
            key = f"{agent.raw}/{f.stem}"
            seen.add(key)
            if event not in agent.hook_events:
                problems.append(f"fixtures — {key}: {event} is not an installed {agent.raw} event")
            try:
                if not isinstance(json.loads(f.read_text(encoding="utf-8")), dict):
                    problems.append(f"fixtures — {key}: a payload is a JSON object")
            except json.JSONDecodeError as error:
                problems.append(f"fixtures — {key}: not JSON ({error})")
            if key not in expected:
                problems.append(f"fixtures — {key}: expected.json does not say what it becomes")
    for key in sorted(set(expected) - seen):
        problems.append(f"fixtures — expected.json names {key}, which has no fixture file")
    kinds = {"permission", "question", "waiting", "turn", "failed", "idle", "done", "start", "working",
             "stopped", "title", "end", "tool", "status"}
    for key, value in expected.items():
        if not (value in kinds or (isinstance(value, str) and value.startswith("ignored:") and value[8:].strip())):
            problems.append(f"fixtures — {key}: expected {value!r} is not a line kind or ignored:<why>")


def main() -> int:
    text = CATALOG.read_text(encoding="utf-8")
    roster = agents(text)
    problems: list[str] = []
    check_roster(text, roster, problems)
    check_processes(text, problems)
    check_privacy(problems)
    check_hooks(text, roster, problems)
    check_fixtures(roster, problems)
    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        return 1
    print(f"catalog OK — {len(roster)} agents, one adapter file and one hook contract each; "
          "every hook contract has a source and a recorded payload per event")
    return 0


if __name__ == "__main__":
    sys.exit(main())
