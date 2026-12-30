# Agent handoff — Pulse

A macOS 26 (Tahoe), Apple Silicon menu-bar app that says what coding agents have finished, what they changed, and
which of them wait for an answer. **It only watches.** It never answers a prompt, types in a terminal, writes to a
repository or starts an agent; that was removed in 50.0.0 and does not come back.

Two surfaces: a 420 pt popover (`NSGlassEffectView`) to glance at, and a resizable review window
(`NavigationSplitView`) with what a turn said, what it changed, and 14 days of history.

## Targets

| Target | Responsibility |
| --- | --- |
| `PulseKit` | Foundation, Darwin and SQLite3 only. `Models`, `SessionReducer` (`SessionBook`, `NotificationPlanner`), `SQLiteStore`, `GitDiffEngine` (one turn's own changes, read-only), `AgentRegistry` (what is installed for each agent and what its events mean), `HookReceiver` + `StatusCLI`, `HookInstaller` (reversible), `JSONSplice` (edits a settings file in place, comments kept), `WakeSocket`, `ProcessMonitor`, `LandingPlanner`, `TranscriptEnricher` (reads Claude and Codex transcripts), `Sanitizer`, `L10n`. |
| `PulseHook` | `pulse-hook`: one event from stdin to SQLite, wake the app, exit 0. Also `pulse status / doctor / diff`. |
| `PulseApp` | AppKit + SwiftUI. `AppStore` (the only state; every book change goes through `updateBook`), the status item, popover, review window, settings, notifications, `TerminalFocus` (go to the terminal, or open a file in a running editor). |
| `PulseBar` | The shipping launcher. |
| `PulseQA` | Never shipped: hook install and state dump for E2E, and window pictures (`--capture`). |

How it fits together: [`docs/architecture.md`](docs/architecture.md). The event log:
[`docs/attention-protocol.md`](docs/attention-protocol.md). Per-agent facts:
[`docs/vendor-formats.md`](docs/vendor-formats.md). What the person sees: [`EXPERIENCE.md`](EXPERIENCE.md).

## Hard invariants

- **Watch only.** `pulse-hook` prints nothing for hook events and always exits 0. No Git write of any kind.
- **No secret in `argv`.** Hooks and the JS modules pass JSON over stdin.
- **No network.** Enforced by `scripts/catalog_check.py`, like a pure `PulseKit` (no AppKit, SwiftUI,
  UserNotifications, ServiceManagement or Carbon).
- **No guesses.** An agent that cannot report a wait (Codex, Cursor) never turns red; an unknown exit code is `.ran`,
  not `.passed`; changes that cannot be told apart are said to be possibly another agent's, or not measured.
- **Nothing unseen is lost.** A result stays until the person has seen it (14 days).
- **Git is read safely.** `--no-optional-locks`, and no program named by a repository's own configuration.
- **Never launch an editor that is not running.**
- **No `Bundle.module`.** Use `PulseResources`.

## Build and verify

```bash
cd PulseBar && swift build && swift test
bash scripts/gates.sh
node scripts/js_adapters_test.mjs
./PulseBar/Scripts/package.sh
./scripts/e2e.sh
./scripts/qa_captures.sh     # pictures of every window, in zig-out/qa-captures
```

After changing `Agents/JS/*.js`, run `python3 scripts/sync_js_modules.py`. After changing an agent's events, update
its fixture and `docs/vendor-formats.json`.

The version lives in `PulseBar/Sources/PulseApp/Models.swift` (`PulseVersion.semver`); `CHANGELOG.md` and
`README.md` must match (`scripts/version_check.py`).
