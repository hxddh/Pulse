# Agent handoff — Pulse

macOS menu-bar lamp for coding agents: a result is in / needs you / running.
Agents run to the end on their own now; people come back for results.
This file says what is true now; a sentence with a version number belongs in
CHANGELOG. Tests are the spec's proof — a behaviour is pinned by a test in
its component's file, not by a document.

| Doc | Read it when |
| --- | --- |
| [`CHANGELOG.md`](CHANGELOG.md) | **Start here** — what shipped and why |
| [`EXPERIENCE.md`](EXPERIENCE.md) | You change anything the user sees (the behaviour spec, Chinese) |
| [`docs/architecture.md`](docs/architecture.md) | Who owns which state, processes, landing, proof layers |
| [`docs/attention-protocol.md`](docs/attention-protocol.md) | The event log (`events.tsv`, protocol v11) or a hook's line |
| [`docs/vendor-formats.md`](docs/vendor-formats.md) | A hook receiver, the installer, any per-agent fact (`vendor-formats.json`, weekly drift check) |

**Nine agents**, an owner decision: Claude Code, Codex, Cursor (IDE + CLI), Pi,
Copilot CLI, OpenCode, Antigravity (App + `agy` CLI + IDE, one `hooks.json`),
Qwen Code, Factory Droid. Adding one: a `case` in `PulseKit/Agents/Agents.swift`,
its adapter file (`AgentSpec`: process rule, waiting source, `HookContract`,
`read`), icon, README row, truth table in `SessionBookTests`, a `hooks` entry
in `vendor-formats.json`, a recorded payload per installed event
(`Tests/Fixtures/hooks/<agent>/` + `expected.json`). Nothing outside `Agents/`
switches on an agent or spells a vendor word (`catalog_check`).

## Invariants — product decisions; breaking one is a bug

- **No guessed state.** A row says what the events prove. Only agents that
  report a tool start (`silenceCanStall`: Pi, OpenCode) can read "quiet"
  (orange).
- **No fake waiting. Red means blocked** (`permission`, `question`,
  `waiting`), and only from the vendor's own blocking event. Codex,
  Cursor and Antigravity cannot report one (`waiting: .none`): their blocked lines are
  `ignored`. A request nobody can be shown, or a notice that may be another
  session's, is `ignored` too. Quiet mode stops banners, not the lamp.
- **A finished turn is a result** (做完了 / 出错了): blue, never red, kept until
  somebody looked (at most a day) — past its process, too, unless the person
  ended the session themselves (`EndReason.isPersons`). A silent banner only when the turn took
  two minutes or failed (`ResultLedger`); one that background work will
  wake again is not finished. A result says only what its events said, and
  its last words keep their end (`TurnWords`, 2 KiB): never cut from the tail.
- **A subagent is not the person.** In the reducer it is a `Speaker`: it
  never answers a block it did not raise, never revives an ended turn, and
  its prompt is never the person's.
- **No quota, cost, token, model or plan HUD**; no source reads `usage` /
  `token_count` / `rate_limits` / `cost`. Pulse reads no vendor session
  file — only the hook configs it edits and, read-only, the settings that
  silence hooks (`offSwitches`).
- **Pulse never answers for the person.** Every agent is observe-only: no
  allow, no deny, no rules engine. A wait shows the ask and takes the person
  to the agent's own prompt; "ignore" and "looked at" write only Pulse's own
  `dismiss` line.
- **A lamp, not an orchestrator.** No dispatching, worktrees, checks or
  typing into terminals. A session Claude runs in the background has no
  terminal: its row copies `claude attach <id>`, and Pulse never runs it.
  A subprocess runs only on a click (`TerminalFocus`,
  `ConnectionTest`) — with one owner exception: `GitChanges` runs `git` as a
  turn ends, read-only: no lock, no network, and nothing the repository's own
  config names (fsmonitor, hooks, external diff, textconv, filters).
- **What changed is Git's answer, not the agent's.** A result's files, lines
  and "committed" come from the folder's HEAD log and file times
  (`TurnChanges`), in memory only. An incomplete answer is none; "no file
  changed" is said only when Git answered whole and no event named a file.
  Two sessions in one folder cannot be told apart, and the row says so.
- **No network.** "Releases…" opens the browser.
- **No record of its own.** Hooks write `events.tsv` (+ one rotation
  `events.1.tsv`); beside it only `settings.json`, the install ledger,
  `debug.log`, `hook-ping`, `pulse.sock` (0600 Unix domain socket while running),
  and `snapshot.json` (a cache of the replay, ignored when it does not decode).
  The app appends only `dismiss` lines. Banner bookkeeping and the report's
  `Vitals` (counts since launch) are in memory; `DebugLog` mirrors to the
  unified log. A log that is not v11 is started over, never migrated.
- **Every heard event is one line** — a state line or an `ignored` line
  saying why, never the payload's words.
- **Replay before the first projection.** Restore the snapshot, apply every
  line past its `seq` (all of them for another `gen`), then project: that
  projection is the banner baseline. Identity is the `seq`, never the text.
  Snapshot + the rest equals the whole replay (a property test).
- **Bounded by rotation, never by meaning.** Past 1 MiB the hook moves the
  bytes unread to `events.1.tsv`; it never parses the log. Lines ≤ 8 KiB.
- **A failed source never blanks the tray.** Sessions leave only by an
  `end`, a process exit or reused pid (a result nobody saw stays), the idle / silent bounds or the
  one-day prune.
- **Event-driven.** The log's `DispatchSource` and per-pid exit sources;
  besides them one cheap tick (5 s open / 60 s, stopped when empty) and a
  backing-off libproc scan. Low power doubles both; a sleeping display stops
  both.
- **Pure core.** `SessionBook.apply` (a `Signal` by a `Speaker`, one
  transition) and `TrayState.project` take and return values; the
  projection carries state only, so an unchanged world lands nothing
  (`ScanQuietTests`). Side effects live in `ScanEngine`, `WaitNotifier`,
  `StatusStore`.
- **Observe-only hooks, reversibly.** Never a gating event
  (`gatingEvents`); decision-capable events are installed async. Three owner
  exceptions: Copilot's synchronous `agentStop` / `postToolUse` print
  nothing. Second: every Antigravity hook is synchronous and
  decision-capable; the launcher discards its stdout and it exits 0, so
  it never decides (its `PreToolUse` and `PostInvocation` are never
  installed). Third: Droid has no async hooks; the same launcher rule keeps
  every one silent (its `PreToolUse` and `PreCompact` are never installed). Owned plugins read the event stream only and never throw or
  block. Every install reverts byte-for-byte; Codex's `config.toml` is never
  read. No environment variable is followed for a vendor's config folder —
  Settings says so when the default is missing.
- **QA code never ships** (`PulseQA`; `package_check.py` enforces it).

## Code

`PulseBar/` (Swift 6, warnings are errors, macOS 26+):

| Target | Holds |
| --- | --- |
| `PulseKit` (Foundation only) | adapters (with real JS templates in `Agents/JS/` synced via `scripts/sync_js_modules.py`), protocol, `EventLog`, `BookSnapshot`, `PulseSocket` (0600 POSIX `AF_UNIX`: a ping and the front question), receiver + installer, libproc, `SessionBook` → `TrayState`, every surface model, `L10n` |
| `PulseHook` | lightweight native hook receiver (`Contents/MacOS/pulse-hook`, links only `PulseKit` + `Foundation` + `Darwin` — zero AppKit) |
| `PulseApp` | `SocketBridge`, `ScanEngine`, `StatusStore`, `WaitNotifier`, `ChangeWatcher`, `TerminalFocus`, `GlobalShortcut`, `AutomationCheck`, single flat 408pt `TrayView` + three-page `SettingsViews`, the `ChangesView` window, resources (`PulseResources`, never `Bundle.module`) |
| `PulseBar` | the shipping app executable |
| `PulseQA` | fixtures, captures, preview, `QADriver` |

Flow: hook line → `pulse.sock` ping + `AttentionWatcher` → `ScanEngine` applies
lines past its cursor → `TrayState.project` → `StatusStore.land` (only changed
values) → `WaitNotifier` (one banner per wait and one per batch of results,
withdrawn when they end). Every key is a `SessionKey`; its `description` is the only string
that leaves the process.

```bash
cd PulseBar && swift build && swift test
bash scripts/gates.sh            # version, catalog, icons, surfaces, DMG art
node scripts/js_adapters_test.mjs
./PulseBar/Scripts/package.sh    # then ./scripts/e2e.sh, ./scripts/qa_captures.sh
```

Tests: one file per component (`CoreTests`, `VendorFormatTests`,
`AttentionTests`, `SessionTests`, `NotifierTests`, `TrayTests`, `ChangesTests`,
`SettingsTests`, `DiagnosticsTests`, `EngineTests`, `SocketTests`). A wrong state is fixed
with a failing test, not a source gate. Copy rules are string tests
(`CopyRuleTests`). A gate earns its place by guarding a real fact.
A new surface comes with a pure model, a fixture and a capture.

Version truth: `PulseApp/Models.swift` → `PulseVersion.semver`; CHANGELOG's
newest heading and the README badge follow it.

## Ship and release

`package.sh` decides the channel before signing (Info.plist is sealed),
signs with `Packaging/Pulse.entitlements` (Apple Events for the tab search),
then notarizes and staples last. Without Developer ID secrets the build is
`preview`, ad-hoc and unnotarized — never labelled `stable`. Never add a
`com.apple.developer.*` entitlement to an ad-hoc build. Distribution is the
DMG only, with `.sha256` and a build-provenance attestation.

Write the `## x.y.z` CHANGELOG section first, then:

| Trigger | Result |
| --- | --- |
| `[release]` in a commit subject on `main` | build, tag, publish as Latest |
| `v*.*.*` tag push / `workflow_dispatch` | manual paths |

## Versioning and language

Major: a breaking change to persisted state, a protocol, or how the code is
extended. Feature or UI pass: minor. Fix: patch. Every release is a full
release (an owner decision: no prereleases); CHANGELOG says plainly whether
it was run on a real Mac (`scripts/smoke.sh`). Every version on `main` is
released. Code, comments
and agent docs are English; user copy, CHANGELOG, EXPERIENCE, README, plans
and reviews are Chinese.
