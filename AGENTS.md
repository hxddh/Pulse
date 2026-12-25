# Agent handoff — Pulse (v47+ Clean-Slate Architecture)

macOS 15+ menu-bar lamp & 5-second **Agent Inbox** (`NSPanel` compact + split-view review).

## Architecture Overview

| Target | Responsibility |
| --- | --- |
| `PulseKit` | Pure Foundation + Darwin + SQLite3 kernel (zero AppKit/SwiftUI): unified 4-state `Models`, `Sanitizer` + `VerificationDetector`, `SQLiteStore` (WAL 0600), `WakeSocket` (`AF_UNIX SOCK_DGRAM`), pure `SessionReducer` + `NotificationPlanner`, Turn-Start baseline `GitDiffEngine` (async, zero raw threads), `ProcessMonitor` (libproc, preserves space-containing `argv`), `LandingPlanner`, read-only `TranscriptEnricher`, `AgentRegistry` (Tier 1 + Tier 2), `JSONPatcher` (JSONC-aware), `HookInstaller`, stdin-only `HookReceiver` + `StatusCLI`, `L10n`. |
| `PulseHook` | Zero-AppKit native hook binary (`Contents/MacOS/pulse-hook`), reads JSON strictly from stdin, writes to SQLite WAL, sends non-blocking datagram wakeup (<5ms), always exits 0 for hook events. |
| `PulseApp` | Native macOS 15+ AppKit + SwiftUI app: single `@MainActor @Observable` `AppStore`, dual-mode floating `InboxPanelController` (`NSPanel` compact 420pt ↔ split-view 880pt, pin mode), `InboxView`, `MarkdownMessageView` + `NativeDiffView` (`NSTextView`), `StatusItemController` (3-tier vector lamp), `TerminalFocus` (running-only IDE targeting, 3s AppleScript timeout), `NotificationManager` (exponential backoff, restart-safe `SessionKey`), resizable `SettingsView`. |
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
