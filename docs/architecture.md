# Architecture

The targets and the invariants are in [`AGENTS.md`](../AGENTS.md); the event log and its storage are in
[`attention-protocol.md`](attention-protocol.md); per-agent facts are in [`vendor-formats.md`](vendor-formats.md).

## The way an event goes

1. An agent runs `pulse-hook <agent> <event>` with its JSON on stdin (or the OpenCode / Pi module does).
2. `HookReceiver` reads it through `AgentRegistry.interpret`, removes secrets, appends one `PulseEvent` to
   `pulse.sqlite`, wakes the app with a datagram on `pulse.sock`, and exits 0.
3. `AppStore` reads the events past the last one it applied and gives them to `SessionBook` (`SessionReducer.swift`),
   a pure value: sessions, waits, results, history.
4. `SessionBook.project` makes the list and the lamp; the views and `NotificationPlanner` only read that.

Every change to the book goes through `AppStore.updateBook`, which saves the turns that moved to history. What the
person does in Pulse (seen, dismissed, archived) is applied at once and also appended as a `pulse.*` event; the live
reader skips those, and a restart replays them.

## What a turn changed

`GitDiffEngine.measureTurn` asks Git once, as the turn ends:

- **Its own.** As a turn begins, `GitDiffEngine.dirtyState` notes what is already changed in the folder and what each of
  those files holds. A file counts when it differs from that, or is in a commit made since. One that was changed before
  *and* since is compared with the text it had then, kept in memory only; when that text is gone it is shown whole and
  says so (`DiffFile.hadEarlierEdits`). Without that note, the file time decides (`DiffSummary.mayHoldEarlier`).
  Whole output or none: a Git that fails or is cut short gives no answer.
- **Not everything can be told.** A submodule, a stash, or a merge resolved by hand moved too:
  `DiffSummary.incomplete`, never "no changes".
- **Where it worked.** The folders its steps name are kept with the session; when the turn's own folder did not change,
  the repository that did is measured.
- **Shared.** Agents that worked in the same folder during the turn are named (`sharedWith`): Git cannot say who
  wrote a line, so Pulse says whose it may be. Work in another worktree that touched the same files is a collision.
- **On time or not at all.** Only a result under a minute old is measured by itself. An older one offers a button,
  and what that reads is marked as possibly including later work. A turn Pulse did not see start is never measured.
- **Per turn.** Changes are stored under the session and the moment the turn ended (`turn_changes`), so an old turn
  never shows newer work.

Git runs read-only: `--no-optional-locks`, and no repository-configured program (`fsmonitor`, hooks, external diff).

## Results are kept

A result nobody looked at stays for 14 days, through the process exiting, a new conversation in the same terminal, a
restart and an undo. When an instruction queued in the agent starts the next turn by itself, the result before it is
set aside as a session of its own (`<id>#<end>`), still to be seen. An instruction sent while a turn runs joins that
turn, unless the turn ends before Claude takes it up: then it begins the next one. It moves to history when the
person marks it seen, or ends the session themselves at its prompt.

## Proof

- `swift test`: the reducer, Git against real repositories, 40 hooks writing at once, and every vendor payload in
  `Tests/Fixtures/hooks`.
- `PulseQA --interact`: real keys pressed in the real windows — arrows, search, Esc, marking seen, undo.
- `JSONSplice` changes only Pulse's own bytes in an agent's settings; `AgentHooksTests` checks the rest stays.
- `scripts/js_adapters_test.mjs`: the OpenCode and Pi modules against stand-ins shaped like the vendors' source.
- `scripts/e2e.sh`: the packaged app's hooks, from install to state.
- `scripts/qa_captures.sh`: the real store on a real repository, drawn window by window; it fails when the changes
  shown are not the ones made.
- `scripts/agents_e2e.sh`, every night and on a change to `PulseKit`: the newest Claude Code, Codex, OpenCode, Qwen Code,
  Pi and Copilot CLI, in a terminal, with a scripted model on the same machine. Cursor and Droid need an account, and are
  not run.
- `scripts/smoke.sh`: ten minutes with real agents on a real Mac, by a person. CHANGELOG says whether it ran.
