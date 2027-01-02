# Vendor contracts

How each agent tells Pulse what it is doing, and where each contract was read from. The code is the truth:
`PulseBar/Sources/PulseKit/Agents/AgentRegistry.swift` says what is installed and what each event means, and
`PulseBar/Tests/Fixtures/hooks/` holds one payload per event with what it is read as (`expected.json`, run by
`VendorFormatTests`). The payloads are rebuilt from each vendor's source or documentation; what no primary source
confirms is listed under `unverified` in `vendor-formats.json`. Every night `scripts/agents_e2e.sh` runs the real Claude
Code, Codex, OpenCode, Qwen Code, Pi and Copilot CLI against the packaged app, with a scripted model on the same machine
(`scripts/fake_model.py`) in place of a paid one: no key, and no run that did not happen passes.

## Install policy

- **Observe only.** Pulse never answers a prompt, blocks a tool or changes what an agent does: `pulse-hook` prints
  nothing and always exits 0. Claude's, Codex's and Qwen Code's entries are `async`, so even a decision could not be
  read from them (Codex's `SessionEnd` is not: the process is gone too soon). Copilot, Cursor and Droid run hooks
  synchronously; printing nothing decides nothing.
- **Modules read the stream.** The OpenCode plugin and the Pi extension subscribe to the vendor's own events (OpenCode
  1.x's `event` hook, 2.x's `ctx.event.subscribe`; Pi's `pi.on`), never to a hook that can change a tool, a message or
  a permission. Every handler is wrapped in `try`. Events go one at a time, in order, over stdin — never in `argv`.
- **Reversible.** Only Pulse's own entries are added, in place, and only those are taken out again; every other byte
  of the file stays as it is. Invalid JSON is never
  rewritten; a module file Pulse did not write is never overwritten.
- **Only agents on this Mac.** An agent whose folder does not exist gets no install. Pulse installs in the default
  folders: an agent pointed elsewhere (`PI_CODING_AGENT_DIR`, `OPENCODE_CONFIG_DIR`, `XDG_CONFIG_HOME`,
  `COPILOT_HOME`) does not load them, and Settings says nothing was heard.
- **Kept current.** On launch, hooks Pulse installed with an earlier version are refreshed. Nothing new is connected,
  and hooks that belong to another copy of Pulse are left alone.

## Where each hook goes

| Agent | File | Form |
| --- | --- | --- |
| Claude Code | `~/.claude/settings.json` | nested, `async` |
| Codex | `~/.codex/hooks.json` | nested, `async` (trust them once in Codex with `/hooks`) |
| Cursor | `~/.cursor/hooks.json` | `{"version": 1, "hooks"}` |
| OpenCode | `~/.config/opencode/plugins/pulse.js` | module, owned whole |
| Qwen Code | `~/.qwen/settings.json` | nested, `async` |
| Copilot CLI | `~/.copilot/hooks/pulse.json` | owned whole |
| Pi | `~/.pi/agent/extensions/pulse.js` | module, owned whole |
| Factory Droid | `~/.factory/settings.json` | nested; an event also in `~/.factory/hooks.json` wins there |

## What to know about each

- **Claude Code** — Cursor and VS Code can run Claude's hooks for their own chats. Pulse drops those: a
  `cursor_version`, a `conversation_id` with a `generation_id`, another `hook_event_name`, or a `transcript_path`
  under VS Code's `/workspaceStorage/`. Grok Build reads `~/.claude/settings.json` too; its lines carry
  `hookEventName` and are dropped. `Interrupt` (2.1.335) says a turn was broken off: by the person (stopped) or by the
  system (failed). It is not `async`: Claude ignores that there. A prompt typed while a turn runs is said
  (`UserPromptSubmit`) as it is typed: a step that ends after it takes it up, and a turn that ends first is followed by
  the next one with no word of it.
- **Codex** and **Cursor** report no wait, so their sessions never turn red. Codex's `PostToolUse` does not say how a
  command ended; its record, written before the hook runs, does (`item_completed`, under the same `tool_use_id`), and is
  read when reading transcripts is on. Cursor is named Grok Build since 2026-11-30 and keeps `~/.cursor`; `grok`, the
  terminal program, is another.
- **Qwen Code** — has no event for a turn broken off: it only says it is idle, with no `Stop` before it.
- **OpenCode** — 1.x and 2.x speak differently and both are read. In 2.x events arrive through an async iterator and
  the project is a `{directory}` object. Subagent sessions are folded into the one that started them.
  A step whose command failed is still "completed": its exit code is in the step's `metadata` (1.x; where 2.x has it
  was not seen, and without one a command only ran). After an Esc, 1.x says it is idle twice.
- **Pi** — the session id is `ctx.sessionManager.getSessionId()`. On shutdown the last events are handed over before
  Pi quits.
- **Copilot CLI** — `toolArgs` is an object, whatever its documentation says, and a command that failed is a success
  whose printed text ends in `<shellId: 0 completed with exit code 1>`. What it said last, and a turn broken off (no
  hook says that), are read from `~/.copilot/session-state/<id>/events.jsonl` when reading transcripts is on. Inside
  its session sandbox, `~/Library/Application Support/Pulse` must be allowed or the hook cannot write.

## The manifest

`docs/vendor-formats.json` has one `hooks` block per agent: `source` is `repo` (open source: `repo`, `commit`, the
files to `watch`; OpenCode has one of each per release line in `pins`) or `docs` (`urls`, and `known`, every event the
page headed when last read), with `checked` (the date) and `events`. `scripts/catalog_check.py` fails when the
agents or their events differ from `AgentRegistry`. Change a contract, its block and its fixture together.

## The sentinel

`.github/workflows/vendor-drift.yml` runs `scripts/vendor_drift.py` weekly
(and on demand). It compares contracts, not commits:

- **`repo` blocks** — a blob-less clone; the commits since the pin that
  touched a `watch` path (on the default branch, or, for each of a block's
  `pins`, on the branch that line is released from: OpenCode 1.x on `v1`,
  2.x on `dev`). When there are any, the watched files are read at the pin
  and at the head, and the event-shaped names they quote in the agent's own
  style (`session.created`, `tool_execution_start`, `SessionStart`,
  `sessionStart`) are compared.
- **`docs` blocks** — each URL is fetched (a `code.claude.com` page as its
  `.md`); every installed event must still be named, and the names the
  first page (the hooks page) gives a heading of their own (one-word names only
  under its list of events) are compared with
  `known`, the events it headed when it was last checked.

**Red** (exit 1): an installed event no longer appears, a watched file is
gone, or a source could not be read — the contract may be broken. **Yellow**
(a warning, exit 0): a new event-shaped name — read it, it may be a wait
Pulse can show. Commits that changed no name are listed and pass. It only
reads public sources and prints; it writes nothing.

After reading: fix the receiver and its test if the contract moved, then
move the pin (`commit`, `checked`, and `known` for a docs block) — the same
change, so the gate and the sentinel agree.
