# Architecture notes

The targets, the data flow and the invariants are in
[`AGENTS.md`](../AGENTS.md); the event log is
[`attention-protocol.md`](attention-protocol.md); per-agent facts are
[`vendor-formats.md`](vendor-formats.md). This page keeps only what those do
not say.

## The kernel and the adapters

`PulseKit` is everything that can be said without a screen: the agent
adapters, the protocol and the event log, the hook receiver and the
installer, the process table, the session book, the tray projection, every
surface model and the copy. It imports Foundation (and Darwin, CryptoKit,
CoreGraphics for the cadence) and nothing that draws, notifies or registers
with the system; `surface_check.py` fails an import of SwiftUI, AppKit,
UserNotifications or ServiceManagement there. Its members are `package`: the
app, the QA driver and the tests are its only clients. `PulseApp` keeps
what needs AppKit or the main actor — the engine, the store, the notifier,
terminal focus, the status item, the views, the login item and the
frontmost-app question (`PromptVisibility.promptIsFrontmost`, which the
`--hook` path passes to the receiver without starting NSApplication).

An agent is one file in `PulseKit/Agents/`: an `AgentSpec` (identity,
process rule, waiting source, `HookContract` — path, format, each event
with its action — and a `read` for the events whose meaning is in the
payload, and the payload keys that name its session when they are not the
common order — Cursor's `conversation_id` first). `AgentSpec.reading(_:payload:)` is the whole dispatch: an event
not in the contract writes nothing, otherwise `read` decides or the event's
own action stands. The installer has one writer per `HookFormat`
(`nested`, `versioned`, `ownedJSON`, `module`, `namedEntry`), parameterized by the
format's flavor — never by the agent.

## The reducer

`SessionBook.apply` reads a line once into a `Signal` — started, prompt,
activity, raise, stopped, named, turnEnd, atPrompt, resolved, ended
(`ignored` is none: heard, never a move) — and its `Speaker` (the main
agent, or a subagent by the vendor's id). One function,
`SessionBook.transition`, makes the move: per signal, the main agent's rule
and a subagent's side by side. A subagent answers only its own block
(`owned`), never starts a turn after the person's ended, and its prompt is
not the person's. The value types are `SessionBook+Values.swift`; the
timeline's grouping is `SessionBook+Timeline.swift`. Property tests
(`ReducerInvariantTests`) hold the invariants over generated lines.

## Who owns what

- **`ScanEngine`** (`@MainActor`, not observed): the `SessionBook`, the
  event-log cursor (the header read, the byte offset, the log's `gen` and the
  last `seq` applied), the last good process list, the previous projection's
  open waits (the next edge baseline), one backing-off log retry, the two
  cheap timers and the book's snapshot (`BookSnapshot`: restored at
  `start()` before the launch replay, written at most every 15 s off the
  main thread and once at `stop()`). It reads the log and the process table
  off the main thread, applies the lines numbered past the cursor, calls
  `TrayState.project`, and hands the result to `StatusStore.land`. It holds
  no UI state.
- **`WaitNotifier`** (`@MainActor`, not observed): banner planning
  (`WaitingDelivery`), posting (`PulseNotify`), rate limiting, withdrawal and
  clicks. Its bookkeeping is the pure `WaitLedger` and `ResultLedger` (which
  results earn a banner, and the few seconds in which they share one), in
  memory only.
- **`ChangeWatcher`** (`@MainActor`, not observed): when a turn ends it asks
  `GitChanges` — on one background queue — what changed, and lands the answer
  in `StatusStore.changes`; which running sessions share a repository folder
  goes to `StatusStore.together`. In memory only. A result already a minute
  old when first seen (Pulse was not running) is not read: its files have
  moved on. The window (`ChangesView`) reads one file's lines on a click.
- **`StatusStore`** (`@Observable`): only what views read — the snapshot,
  rows, settings, a few flags — and the intents views send; every decision
  is a pure model's (`TrayNoticeModel`, `BannerRoute`, `TrayRowModel`).
  `land` assigns an observed property only when its value changed
  (`ScanQuietTests`). The projection carries state only — a row's
  `AgentRow.Status`, never a step or a clock — so plain equality says "the
  same world" and a burst of tool lines lands nothing. What a session said
  lately (`SessionFacts`: its last step and what runs now, last words,
  error, clocks, the vendor events behind its state — `stateEvent`,
  `lastEvent` — and its timeline) is kept on each session as one value and
  handed out when a row is drawn
  (`StatusStore.facts(for:)`),
  on the tray's own clock (`TimelineView`, `TrayChrome.clock`). Settings (open at login,
  "don't suggest hooks") go through `StatusStore.set`, which writes
  `settings.json` only on a change; a login change asks macOS. The language is the system's
  (`ResolvedLanguage.system`), read once.

## What a turn changed

A turn owns the commits the folder's own HEAD log (`git log -g`) records
since it started — commit, amend, cherry-pick, revert, am; a pull, checkout,
merge, reset or rebase brings in work from elsewhere — and the uncommitted
files whose file time (or, for a deleted file, its folder's) is no older.
Lines are counted from the commit the first of those was made on to the
folder as it is; once anything else moved the folder in between (a pull, a
merge, a rebase, a checkout), each of the turn's surviving commits is counted
by itself, so lines from elsewhere in the same file are never the turn's. A
HEAD log cut before the turn began is no answer. Known limits, said in the
window or the docs, never papered over: files Git ignores are unseen; edits
left uncommitted before the turn count in a file the turn touched; two
sessions in one folder are not told apart.

`git` is never `/usr/bin/git`, which without the developer tools is a stub
that asks to install them. The repository's config is hostile input: an agent
can write it from inside its sandbox, and Pulse is outside.

## Provenance and connections

Every line keeps its vendor event (the `event` column) through the
reducer: a session holds the event that put it in its current state (a
re-raise inside the grace keeps the first raise's, a held turn lands with
its own, a process exit has none) and its last `SessionBook.maxTimeline`
heard lines, each with the `SessionBook.Effect` the reducer decided as it
applied it — raised, said again, answered, your turn, held, dismissed,
seen, stopped, named, steps (`StepRun`: one step with its target and
`took`, or consecutive steps of one speaker merged as they are heard —
each tool and its count, how many failed — so the ring covers a turn), a
subagent's own lifecycle, an `ignored` line's reason — and which subagent
said it (`Heard.sub`, the `sub` column; the report marks it
"Subagent · …"), its step's category and the facts it carried (`Heard`
`category` / `meta`, the `cat` and `meta` columns). The session also
counts the current turn's steps and failures, keeps whether its last turn
failed and whether the person stopped it, and keeps the latest of the
facts lines carry (`SessionFacts`: the main agent's plan progress, why the
session started and ended, each subagent's type, the files a batch
changed; a step's category and error on the step) — kept for the row and
the report, never a state. Nothing is guessed from an event's name, and all of it is
rebuilt by the launch replay like every other fact.

**This turn** is a `TurnDigest` on `SessionFacts.digest`, accumulated by
`SessionBook.apply` as lines apply and started over exactly where the
turn's clock and step count start over (the person's prompt, or work after
a turn ended): the main agent's tools by name (a subagent's steps count in
its own entry — type, steps, whether its start and its end were heard — and
in the turn's step total, as before), the files the turn changed (an `edit`
step's target, or the `meta` `files` of any line, deduplicated), the skills
(`skill` steps' targets) and MCP servers (`mcp` steps, the server half of
the "server · tool" label) — those three whoever touched them. Bounded: 32
files, 16 tools, skills, servers and subagents. A subagent is *live* only
when its start was heard and its end was not. The plan shown is the main
agent's latest only when it was reported no earlier than the turn's start
(`SessionFacts.turnPlan`); the snapshot keeps it across a relaunch
(`BookSnapshot`). A row shows the running step, else the last one
(`TrayRowModel`); Settings' "Copy report" stays content-free.

**The timeline.** A run entry (`StepRun`, "Edit ×4") keeps the steps
behind it beside its effect (`Heard.steps`: the newest eight, each with
target, duration and failure; never in the effect, so what an entry *did*
compares as before). The ring holds `SessionBook.maxTimeline` (40)
entries; the tray shows none of it — the report carries the last three
entries, a step by its tool only, and cites the event names
(`EventName.display` refuses a column that is not a name), as Settings →
Hooks does. A row's words say what happened plainly and cite no event. An
agent that cannot report a wait (`WaitingSource.none`) says so —
"doesn't report waits" — on its Settings line and its report line.

Settings' per-agent line is a `Connection`: the install
`HooksSupport.inspect` reads from the agent's config — the events that carry
Pulse's command against the adapter's contract (complete or partial), and
the launcher paths they name against this Pulse's launcher, which must run,
as must the app `hook-runner.path` names (else stale) — the last install's
failure, which wins, and the newest line and `ignored` line per agent, kept
by `ScanEngine` as it applies the log — with whether the log still held
every line it was given when it was replayed (`ScanEngine.logWhole`): only
then can "nothing heard yet" be said. `inspect` runs at launch, when
Settings opens and after an install; never on the scan path. Install all
fixes a partial or stale install. Which agents carry the hook — the
status line's count, the tray's setup card — is read from the
connections; `HooksSupport.Status` holds only what they cannot say (not
read yet, an install running, the last run's per-agent failures, a
launcher that could not be written).

## Processes (libproc)

`AgentProcesses` lists the user's processes with `proc_listallpids`, reads
parent, TTY and start time (`PROC_PIDTBSDINFO`), path and argv
(`proc_pidpath`, `KERN_PROCARGS2`, one `KERN_ARGMAX` buffer per pass) and the
working directory (`PROC_PIDVNODEPATHINFO`), and matches each against the
catalog's process rules: the program itself (an interpreter adds its
script; an interpreter whose arguments are all empty adds its argv[0] —
Node's `process.title = "pi"` overwrites argv in place on macOS, leaving
`node` with `["pi", "", …]`), on path-segment boundaries, deny lists first (`pi` is not `pip`,
`pinentry-mac` is not Pi, Cursor's worker daemon is not a session). A
wrapper and its child are one family; a service that serves many
sessions (`AgentProcesses.isService`) is not a session and gets no row,
nor does one started ahead of any (`unclaimedArguments`). It
never runs `ps` or `lsof`. A
`DispatchSource` exit source per session pid and per process-only row's
pid (`ProcessExitWatch`) ends a session — and drops the row — the moment its
process exits; `AgentProcesses.stillRuns` catches a reused pid, asked off
the main thread with each scan (`ScanEngine.goneSessions`).

The projection lists one row per live conversation (`TrayState
.sessionRows`): an ended session is not listed, except for a result nobody
has looked at (`Session.closed`: kept with no pid, claiming no process); of an agent that runs one
session per process only the current session on a live pid is — the one
that started or worked last (`currentOnProcess`); an older one only while it
waits — and it stays, whatever its quiet reason, while its process lives;
any other recent row leaves `recentWindowMs` after it turned recent. The
book's prune keeps a quiet session past a day only for those agents. A session
with no process claims a process only while it is listed. The hook finds its agent's pid by walking its own parent chain
with the same rules — or, for a module that spawns it directly and says
its pid (Pi), takes that pid when it is the hook's own parent.

## Views

`StatusItemController` owns the status item — the lamp (`Lamp`, drawn by
`Lamp.statusBarImage`), the title, the tooltip, the one-shot dip and the
VoiceOver announcement of a new wait — and the tray: an `NSPopover`
(`.transient`) anchored to the button whose content is the SwiftUI
`TrayView` in an `NSHostingController` sized by its ideal size (rows, the
header, at most one notice, the fold of quiet rows, the Settings line; a
blocked row and the first result are cards). Opening activates
the app so the popover's window takes keys; a local key monitor, live while
the popover is shown, hands every key to the pure `TrayKeys.reduce`
(`TrayUI.handle`); closing with Esc, ⌘W or the button hands the keyboard
back to the app that had it. The row's context menu shows each item's key.
Settings is `SettingsWindowController`: an `NSTabViewController` with the
system's toolbar tabs, each page a `SettingsFace` of the one
`SettingsModel`.
A row redraws on the tray's clock (`TimelineView`,
every `TrayChrome.clock` seconds while the tray is open): their relative
times and the session's facts move without a projection. Views do no I/O;
every surface is a value with a fixture in
`PulseQA/SurfaceFixtures.swift` and a capture from `scripts/qa_captures.sh`.

## Landing — how ↩, a click or a banner reaches the prompt

The hook records where its session lives (the `landing` column, most
specific first, whole fields within the column's 240 characters):
`detached:1;tmux:%3;tmuxsock:<socket>;zellij:<ZELLIJ_PANE_ID>;zellijsession:<ZELLIJ_SESSION_NAME>;wezterm:<WEZTERM_PANE>;weztermsock:<WEZTERM_UNIX_SOCKET>;kitty:<KITTY_WINDOW_ID>;kittysock:<KITTY_LISTEN_ON>;iterm:w0t1p0:<uuid>;warpurl:<WARP_FOCUS_URL>;tty:/dev/ttys004;term:<TERM_PROGRAM>;app:<__CFBundleIdentifier>;host:<HostAppKind | other>`,
or `detached:1;attach:<id>` for a background session
(an unknown key is ignored). `host:` is the nearest app on the hook's
parent chain, by executable path: a `HostAppKind`, or `other` for an app
bundle no host names. `LandingPlan.make(handle:cwd:pid:hostApp:)` (pure,
once per projection) turns it into ordered steps; `TerminalFocus.land` (on
the click) runs them until one succeeds and reports **exact**, **window**
(an editor's window for the folder), **app only** or **failed** — never
rounded up. The process table only fills what the
hook did not say (tty, Warp, host) and gives process-only rows their
fallback.

| Handle | Steps | Precision |
| --- | --- | --- |
| `tmux:` (+ `tmuxsock:`) | `tmux [-S sock] switch-client ; select-window ; select-pane -t %N`, then activate the app owning the tmux client, else the `term:` / `app:` app | exact |
| `zellij:` + `zellijsession:`, a `term:` / `app:` terminal | `zellij --session <name> action focus-pane-id N` (Zellij 0.44.1+; Homebrew, `/usr/local` or cargo path), then activate that terminal | exact |
| `wezterm:` + `term:WezTerm` (or none) | `<WezTerm.app>/Contents/MacOS/wezterm cli --no-auto-start activate-pane --pane-id N` (`WEZTERM_UNIX_SOCKET` = `weztermsock:` when given), then activate WezTerm | exact |
| `kitty:` + `kittysock:unix:/…` (no other `term:`) | `<kitty.app>/Contents/MacOS/kitten @ --to <listen_on> focus-window --match id:N` (else `kitty @ …`), then activate kitty | exact |
| `iterm:` + `term:iTerm.app` | AppleScript: select the session whose `unique id` matches | exact |
| `tty:` + Terminal / iTerm (or unknown) | AppleScript tab search by tty (running apps only) | exact |
| `tty:` + `term:ghostty` | AppleScript (Ghostty 1.4+ dictionary): `focus` the terminal whose `tty` matches (running Ghostty only; an older one has no `tty` and finds nothing), then activate Ghostty | exact |
| `warpurl:` + `term:WarpTerminal` | open Warp's own `warp://session/<uuid>` link (`WARP_FOCUS_URL`, only in that exact shape, only while Warp runs) — no Automation | exact |
| `term:ghostty` / `WarpTerminal` without those, `kitty:` without a socket, a WezTerm pane the CLI did not select | activate the running app | app |
| `term:vscode` (`app:` tells Cursor, Windsurf… apart), `zed`, an editor `host:` | `open -b <bundle> <cwd>` (the editor brings forward the window with that folder), then activate | window |
| none, live pid | activate the first regular app on the pid's parent chain | app |
| `detached:1` + an editor `host:` / `app:` | `open -b <bundle> <cwd>`, then activate | window |
| `detached:1` + an agent app `host:` (Codex / ChatGPT, Claude, OpenCode, GitHub Copilot) | activate that app | app |
| the same, Codex's desktop app and a session id that is a UUID | first `codex://threads/<id>` (`ConversationLink`), opened in the running app by its bundle, never by the scheme alone; the app does not say whether it found the thread | exact |
| `attach:` | nothing to run: the row copies the attach command (`AgentRow.attachCommand`, `BackgroundSessions.isID`) | — |
| `detached:1` + `host:other`, live pid | activate the pid's owner app | app |
| `detached:1` alone, or none | no Go; ↩ and banners open the tray at the row | — |

A terminal's own CLI runs from inside the running app's bundle, found by
its bundle id (`NSRunningApplication.bundleURL`) — never `PATH` (a GUI app
sees no shell's), never a shell, never a path read from the log; the pane
or window id must be digits, kitty's address a unix socket path (a `tcp:`
address would be a network connection). It runs through `ProcessIO` with a
2 s deadline, only on a click: running it is the click's action, not an
observation (`catalog_check`: only `TerminalFocus` runs a subprocess). A
terminal that is not running holds no session; nothing is launched
(`--no-auto-start`). kitty is reached only when the person enabled remote
control with a `listen_on` socket — `KITTY_LISTEN_ON` is set only then.
Ghostty and Warp have no interface that selects a tab or pane from
outside: they land on the app. Zellij is reached from outside its session
(`zellij --session`), but focusing the pane does not bring forward the
terminal its client runs in: that is the terminal its environment names
(`term:` / `app:`), and with none known a Zellij pane is no landing. A
Zellij older than 0.44.1 refuses `focus-pane-id` and the click falls
through to that terminal's app.

**No terminal (`detached:1`).** No process on the hook's chain has a
controlling terminal — the hook, the agent and its parent share none: a
daemon (Claude's background sessions), a managed service (OpenCode's
server, `codex app-server`), or an app (Codex / ChatGPT, VS Code, Cursor,
Claude, OpenCode Desktop, GitHub Copilot). The environment it carries was
inherited from whoever started it, so its terminal handles are not this
session's and are not written; only `detached:1`, `app:` when it names a
host, and `host:`. Such a session lands on its host app, or — a daemon
launchd adopted, with no app on its chain — offers no Go, so ↩ and a
banner open the tray at the row instead of a wrong terminal. A service
that serves many sessions is no session's process: the hook records no pid
for a session it serves (`AgentProcesses.isService`, the catalog's
`serviceArguments`), so its sessions leave by the time bounds, not with it.

The AppleScript steps are always planned: no Pulse setting gates them, and
macOS's own Automation prompt on the first Go is the consent. The label is
**Go to terminal** only when the first step is exact, otherwise **Open app**.
An app-only landing says so — and, when an AppleScript step was tried, where
to allow Automation. Nothing is launched to look for a session, no IDE
extension is installed, nothing is typed into a terminal, and running apps
are never enumerated at scan time.

## Version identity

`PulseVersion.semver` is the truth; `package.sh` stamps the git sha, the
build date and the distribution channel into `Info.plist`, and the bundle
identifier from `PulseVersion.bundleID` (`io.github.hxddh.pulse`;
`package_check.py` holds the built app to it). Every other reverse-DNS name
— the queues, the reopen notification — derives from it. Nothing is carried
over from an earlier identifier.

| `PulseVersion.channel` | When | About shows |
| --- | --- | --- |
| `release` | bundle version == compiled version | `Pulse x.y.z` |
| `dev` | no bundle version (`swift run`) | `Pulse x.y.z-dev` |
| `mismatch` | they differ (an old copy still running) | `x.y.z≠a.b.c` and a warning |

`PulseDistributionChannel` is `preview` for every packaged build until a
notarization that stapler validates makes it `stable`; an unnotarized build
is never stable. Pulse makes no network connection: Settings' "Releases…"
opens the releases page in the browser. It never downloads or replaces
itself.

## Proof — what runs the real path

The unit tests pin each component; these layers run the parts together, the
way an agent and a person reach them. None of them ships: the flags live in
`PulseQA` (`ProofDriver`; `package_check.py`
fails an app binary that carries one).

| Layer | Where | What it proves |
| --- | --- | --- |
| Recorded payloads | `PulseBar/Tests/Fixtures/hooks/<agent>/<event>[@variant].json`, `expected.json` | One payload per installed event at least (`catalog_check` fails an event without one), reconstructed from the contract's pinned source; fields no primary source confirms are `unverified` in `vendor-formats.json` |
| In process | `RecordedPayloadTests` (`VendorFormatTests.swift`) | Every fixture through `PulseHookReceiver.run`, the way its hook hands it over (stdin, or the modules' last argument), becomes the line `expected.json` names — a state or the `ignored` line that says why, never an unreadable payload |
| Modules under Node | `scripts/js_adapters_test.mjs` | The Pi extension and the OpenCode plugin (1.x and 2.x) run against a stub of their vendor's API with a stub launcher; recorded sequences (a turn with tools, an ask and its answer, a question, parallel asks, a subagent, shutdown) produce exactly these ordered `pulse-hook` calls. Linux renders the modules with `scripts/render_adapters.py`; macOS CI renders them with the compiled code (`PulseQA --write-adapters`) and fails when the two differ. A case marked `knownBug` states a defect's correct behaviour and reports XFAIL until it is fixed |
| End to end | `scripts/e2e.sh`, after `package.sh` | In a throwaway home the real installer (`PulseQA --install-hooks`) writes every hook and points the launcher at the packaged app; fixtures go through the installed `pulse-hook` into `PulseBar --hook`; `PulseQA --dump-snapshot` replays that log as `ScanEngine` does (one projection per line, a `WaitLedger` beside it) and the script checks red + one banner, the answer (running, banner withdrawn), the end (no live row) — for Claude on stdin and Pi in argv — then every fixture's line |
| The owner | `scripts/smoke.sh` | On a real Mac: quarantine, signature, the installed hooks (read-only), then a real Claude permission and a real Pi prompt, their answers and a click, each confirmed against the lines `events.tsv` gains; prints a report in Chinese |

**Home.** Foundation's home directory on macOS honours `CFFIXED_USER_HOME`,
not `HOME`. Pulse's own folder follows `PULSE_HOME` (`EventLog.directory`,
read by the hook and the snapshot); the installer's home is
`HooksInstaller.homeOverride`, which `--install-hooks=<home>` sets, as the
tests do. `e2e.sh` sets all three (and `HOME`) to the throwaway home, so
nothing lands in the real one; no app code reads an override it did not
already read.
