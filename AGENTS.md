# Agent handoff — Pulse (v48+ Native macOS 26 Tahoe · Apple Silicon)

macOS 26+ (Tahoe) · Apple Silicon (`arm64`) menu-bar lamp & 5-second **Agent Inbox** (`NSPanel` backed by `NSGlassEffectView`, compact + split-view review).

## Architecture Overview

| Target | Responsibility |
| --- | --- |
| `PulseKit` | Pure Foundation + Darwin + SQLite3 kernel (zero AppKit/SwiftUI): unified 4-state `Models` (with 6-step `TurnStep`, `ReviewedTurn`, `WorktreeCollision`), `Sanitizer` + `VerificationDetector`, `SQLiteStore` (WAL 0600), `WakeSocket` (`AF_UNIX SOCK_DGRAM`), pure `SessionReducer` (with undo restore & 24h reviewed history) + `NotificationPlanner`, Turn-Start baseline `GitDiffEngine` (async + cross-worktree collision radar), `ProcessMonitor` (libproc, preserves space-containing `argv`), `LandingPlanner`, read-only `TranscriptEnricher` (backfill + active-run watchdog probe), `AgentRegistry` (Tier 1 + Tier 2), `JSONPatcher` (JSONC-aware), `HookInstaller` (reversible hooks + `~/.local/bin/pulse` symlink), stdin-only `HookReceiver` + `StatusCLI` (`status`/`doctor`/`diff`), `L10n`. |
| `PulseHook` | Zero-AppKit native hook & CLI binary (`Contents/MacOS/pulse-hook`), reads JSON strictly from stdin, writes to SQLite WAL, sends non-blocking datagram wakeup (<5ms), always exits 0 for hook events; doubles as `pulse status / doctor / diff`. |
| `PulseApp` | Native macOS 26 (Tahoe) AppKit + SwiftUI app: single `@MainActor @Observable` `AppStore` (0ms `DispatchSourceProcess` exit, `O_EVTONLY` active-run watchdog, `⌘Z` undo stack, `/` filter), dual-mode floating `InboxPanelController` (`NSGlassEffectView` compact 420pt ↔ split-view 880pt, pin mode), `InboxView` (`GlassEffectContainer` controls + Reviewed Today drawer + 6-step trail + worktree radar), `MarkdownMessageView` + `NativeDiffView` (dual line-number gutter + `[`/`]` hunk jump), `StatusItemController` (3-tier vector lamp), `TerminalFocus` (running-only IDE targeting & file open, 3s AppleScript timeout), `NotificationManager`, resizable `SettingsView`. |
| `PulseBar` | Shipping app launcher (`PulseBarLauncher`). |
| `PulseQA` | Non-shipping QA/E2E helper (`--install-hooks`, `--write-adapters`, `--dump-state`), guarded out of `.app` by `package_check.py`. |

## Hard Invariants

- **Zero secrets in `argv`**: every hook & JS shim (`opencode.js`, `pi.js`) pipes JSON over stdin to `pulse-hook`.
- **Zero network APIs**: enforced by `scripts/catalog_check.py`.
- **Pure `PulseKit`**: zero AppKit/SwiftUI/UserNotifications/Carbon imports, enforced by `catalog_check.py`.
- **No fake waits**: agents with `reportsWaits == false` (Codex, Cursor) never enter `.waiting`.
- **Read-only sandbox-hardened Git**: `GitDiffEngine` uses `--no-optional-locks` and disables repo-local `fsmonitor`, `hooksPath`, `diff.external`, and `protocol.allow`.
- **Never cold-launch unrunning IDEs**: `TerminalFocus` only targets currently running `NSRunningApplication` bundles.
- **Zero `Bundle.module`**: always resolve resources via `PulseResources`.

## Build & Verify

```bash
cd PulseBar && swift build && swift test
bash scripts/gates.sh
node scripts/js_adapters_test.mjs
./PulseBar/Scripts/package.sh
./scripts/e2e.sh
```

Version truth lives in `PulseBar/Sources/PulseApp/Models.swift` (`PulseVersion.semver`), matched by `CHANGELOG.md` and `README.md` (`scripts/version_check.py`).
