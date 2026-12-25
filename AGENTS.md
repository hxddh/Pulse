# Agent handoff — Pulse (v49+ Native macOS 26 Tahoe · Apple Silicon Cockpit)

macOS 26+ (Tahoe) · Apple Silicon (`arm64`) menu-bar lamp & **Dual-Surface Agent Cockpit** (420pt `NSGlassEffectView` Quick-Glance / Quick-Approve Popover + independent resizable, movable `NavigationSplitView` Review & Command Workbench).

## Architecture Overview

| Target | Responsibility |
| --- | --- |
| `PulseKit` | Pure Foundation + Darwin + SQLite3 kernel (zero AppKit/SwiftUI): unified 4-state `Models` (tri-state `VerificationStatus`, 12-step `TurnStep`, `TurnCommit`, `ReviewedTurn`, `DecisionRequest`/`Response`, `QueuedPrompt`, `CustomShortcut`, `WorktreeCollision`), `Sanitizer` + command-position `VerificationDetector`, `SQLiteStore` (WAL 0600, 14-day searchable `reviewed_turns`, `queued_prompts`, `subagent_callers`), `WakeSocket` (`AF_UNIX SOCK_DGRAM`) + `DecisionBridgeServer`/`Client` (`AF_UNIX SOCK_STREAM` `decision.sock` 0600), pure `SessionReducer` (with durable `.restore`/`.archive`, preserved outcome steps/prompts, held-turn promotion hooks) + `NotificationPlanner` (configurable threshold), Turn-Start baseline `GitDiffEngine` (async + cross-worktree collision radar + safe stage/unstage/stash-backed revert/worktree create), `ProcessMonitor` (libproc, native versioned binaries, `argv` preserved), `LandingPlanner` (`ITERM_SESSION_ID` UUID normalization + `.axWindow` + daemonized Zellij), read-only `TranscriptEnricher` (newest-date-first Codex lookup, model & context %), `AgentRegistry` (Tier 1 + Tier 2, opt-in sync `PermissionRequest`, OpenCode 1.x/2.x + Pi JS modules), `JSONPatcher` (JSONC-aware), `HookInstaller` (reversible hooks + sync-decision drift checks + `~/.local/bin/pulse` symlink), stdin-only `HookReceiver` (with `--sync-decision` Claude output bridge) + `StatusCLI` (`status`/`doctor`/`diff`), `L10n`. |
| `PulseHook` | Zero-AppKit native hook & CLI binary (`Contents/MacOS/pulse-hook`), reads JSON strictly from stdin, writes to SQLite WAL, sends non-blocking datagram wakeup (<5ms), handles opt-in synchronous Claude `PermissionRequest` decisions with safe timeout fallback, always exits 0 for hook events; doubles as `pulse status / doctor / diff`. |
| `PulseApp` | Native macOS 26 (Tahoe) AppKit + SwiftUI app: single `@MainActor @Observable` `AppStore` (0ms `DispatchSourceProcess` exit, `O_EVTONLY` active-run watchdog, `DecisionBridgeServer`, `TerminalBridge` 1Hz live peek / follow-up / auto-dispatched queued prompts / Ctrl-C / worktree spawn, safe Git actions, durable 14-day history search, durable `⌘Z` undo), 420pt `InboxPanelController` + `InboxView` (Quick-Glance & Quick-Approve), independent resizable `WorkbenchWindowController` + `WorkbenchView` (`NavigationSplitView`, project grouping, 14-day history search, opaque review canvas with Brief & Timeline / Code Diff / Live Terminal + Composer), cached GFM `MarkdownMessageView` + non-copyable-gutter `NativeDiffView` (`NSRulerView` clickable line numbers, full-width highlights, intra-line word diff), `StatusItemController` (amber failure lamp, muted slash, 15s wait ticker), `TerminalFocus` + `TerminalBridge` (`NSApp.yieldActivation`, AXUIElement window match, running-only editor open-at-line), `NotificationManager` (Approve/Deny actions, failure/wait sounds), `GlobalShortcut` (preset + live custom shortcut recorder), resizable `SettingsView`. |
| `PulseBar` | Shipping app launcher (`PulseBarLauncher`). |
| `PulseQA` | Non-shipping QA/E2E helper (`--install-hooks`, `--write-adapters`, `--dump-state`), guarded out of `.app` by `package_check.py`. |

## Hard Invariants

- **Zero secrets in `argv`**: every hook & JS shim (`opencode.js`, `pi.js`) pipes JSON over stdin to `pulse-hook`.
- **Zero network APIs**: enforced by `scripts/catalog_check.py`.
- **Pure `PulseKit`**: zero AppKit/SwiftUI/UserNotifications/Carbon imports, enforced by `catalog_check.py`.
- **No fake waits & no fake green tests**: agents with `reportsWaits == false` (Codex, Cursor) never enter `.waiting`; unknown exit codes report `.ran`, never `.passed`.
- **Opt-in active control with safe fallbacks**: sync permission approvals fall back cleanly to terminal on timeout; file reverts always create a `git stash create` dangling ref or temp backup first.
- **Read-only sandbox-hardened Git reads**: `GitDiffEngine` uses `--no-optional-locks` and disables repo-local `fsmonitor`, `hooksPath`, `diff.external`, and `protocol.allow`.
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
