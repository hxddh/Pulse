# Vendor contracts — every per-agent fact, and where each came from

State, and everything a row says, comes from the vendors' own hook / plugin
/ extension events; Pulse reads no vendor file. The title is the session's
first prompt, the last words and a turn's error are what the turn event
carried, and the steps are the per-tool events. When a vendor changes a hook
contract nothing fails loudly — an event stops arriving, or a new one is read
as the wrong state — so each contract names the source it was read from
(`vendor-formats.json`). The line each event writes is
[`attention-protocol.md`](attention-protocol.md).

Every installed event also has a payload in
`PulseBar/Tests/Fixtures/hooks/<agent>/<event>.json` (variants
`<event>@<variant>.json`), as the hook hands it to `pulse-hook`, and
`expected.json` there says the line it becomes; `catalog_check` fails an
event without one. They are reconstructed from the pinned source, not
captured from a live run: a field no primary source confirms is listed under
the agent's `unverified` in `vendor-formats.json` (today: Cursor's payload
fields, the Cursor / VS Code shapes that run Claude's hooks, and the
Antigravity, Qwen Code and Droid payloads, built from their hooks pages). Beside each
kind, `expected.json`'s `fields` pins some of the columns a fixture's line is
written with (`tool`, `cat`, `err`, `took`, `meta`, `sub`, `message`). `RecordedPayloadTests` reads them in process and `scripts/e2e.sh`
through the packaged app ([`architecture.md`](architecture.md), "Proof").

Each agent is one adapter file in `PulseBar/Sources/PulseKit/Agents/`
(`Claude.swift`, `Codex.swift`, `Cursor.swift`, `Pi.swift`, `Copilot.swift`,
`OpenCode.swift`, `Antigravity.swift`, `Qwen.swift`, `Droid.swift`): its identity, process rule, where its hook goes and in
which format, every installed event with the action it means, whether it
can report a wait, and a `read` for the events whose meaning is in the
payload. The tables below are those files in prose.

## Install policy

- **Observe-only events.** Never PreToolUse, beforeShellExecution,
  `tool.execute.before`, Pi's `tool_call` / `tool_result` / `input` /
  `before_agent_start` / `turn_end` / `message_end` / `user_bash` /
  `session_before_*`, permissionRequest or
  any other hook that can gate or change a decision
  (`HookContract.gatingEvents`), and never an answer: `pulse-hook` prints
  nothing and exits 0 at once. Claude's and Codex's entries are `async`.
- **Async neutralizes decision output.** The vendor runs an async entry in
  the background and reads no decision from it — Claude: `decision`,
  `permissionDecision`, `continue` (and `PermissionDenied`'s `retry`) have
  nothing left to control; Codex never reads an async handler's output. So
  an event whose only control is a decision output is observe-only when
  installed async (Claude's `PermissionDenied`, `SubagentStop`; Codex's
  `SubagentStart`, `SubagentStop`, `PostCompact`). Codex's `PreCompact` is
  never installed: its `continue: false` stops the compaction. One exception, an owner decision: Copilot's `agentStop`
  and `postToolUse` / `postToolUseFailure` are synchronous and could return
  a decision (`decision: "block"`, `modifiedResult`); Pulse's hook appends
  one line and prints nothing, so it never decides. A second, the same
  decision: every Antigravity hook is synchronous and every event can decide
  on exit 0 (`PreInvocation` `terminate`, `Stop` `continue`, `PostToolUse`
  `overwriteResult`); the launcher sends the hook's stdout to `/dev/null`
  and it exits 0, so it never decides. Its `PreToolUse` (a tool gate) and
  `PostInvocation` are never installed. A third, the same decision: Droid
  has no background hooks — every one is synchronous, and `PostToolUse`,
  `UserPromptSubmit`, `Stop` and `SubagentStop` can decide on exit 0; the
  launcher discards its stdout and it exits 0. Its `PreToolUse` and
  `PreCompact` are never installed. Qwen Code's entries are `async: true`,
  like Claude's: its `PermissionRequest` is heard, never answered. An event whose hook takes the vendor's place —
  `PreToolUse` gates a tool, `Elicitation` can answer an MCP form for the
  person, `WorktreeCreate` makes the worktree, `MessageDisplay` holds every
  streamed batch and replaces what is shown — is never installed, async or
  not.
- **Modules read the stream, never a hook.** The OpenCode plugin and the Pi
  extension subscribe to the vendor's own event stream (OpenCode's bus — the
  1.x `event` hook, 2.x `ctx.event.subscribe` —, Pi's `pi.on`). Never a hook
  that can change a tool's input or output, a message, a prompt or a
  permission (`tool.execute.before` / `after`, `chat.message`,
  `chat.params`, `permission.ask`, 2.x's `ctx.*.hook` / `transform`). Every
  handler is wrapped in `try`, returns nothing and never awaits a child.
- **Byte-for-byte reversible.** Before Pulse first writes a file it records
  the file's bytes (or that it did not exist) in
  `~/Library/Application Support/Pulse/hook-installs.json`. A removal puts
  the file back exactly when it is still what Pulse wrote (a file that did
  not exist is deleted again); a file edited since loses only Pulse's
  entries. Pulse's mark is the whole `pulse-hook` command (a path ending in
  `/pulse-hook`, or the bare word) — a user's `impulse-hook.sh` is not
  Pulse's. Invalid JSON, JSONC with comments and a `hooks` value that is not
  "event → array" are never rewritten, and the reason is said; only the
  `hooks` member is rewritten, every other key keeps its order and format;
  CRLF line ends and a UTF-8 BOM are kept. A module file of the same name
  that Pulse did not write is never overwritten.
- **Only agents on this Mac.** An agent whose vendor folder (`~/.claude`,
  `~/.codex`, …) does not exist gets no install. No environment variable is
  followed (a GUI app cannot see the shell's): Pi loads extensions from
  `getAgentDir()`, which `PI_CODING_AGENT_DIR` can move; Pulse installs to
  `~/.pi/agent` regardless, and when that folder is missing on a Mac where
  Pi is present (`~/.pi`, or a running Pi process) Settings → Hooks says
  where Pulse installs (`HookContract.relocation`,
  `Connection.configDirMissing`). A Pi pointed elsewhere does not load it.
  The same holds for OpenCode (`OPENCODE_CONFIG_DIR` — 1.x an extra folder,
  2.x the global one — and `XDG_CONFIG_HOME`, which moves `~/.config`) and
  Copilot (`COPILOT_HOME`: hooks then load from `$COPILOT_HOME/hooks/`).
  Antigravity's folder is `~/.gemini`, which Gemini CLI (not supported) uses
  too: its presence alone installs `~/.gemini/config/hooks.json`.
  Droid reads `~/.factory/hooks.json` (where its `/hooks` menu saves)
  before `settings.json`: an event defined there replaces the same event
  of `settings.json`, and Pulse's entry for it then never runs — Settings
  says "installed, nothing heard yet".
  Copilot's session sandbox runs user hooks inside it with the agent's own
  access: Pulse's folder (`~/Library/Application Support/Pulse`) must be
  granted in `sandbox.userPolicy` (`~/.copilot/settings.json`), or the hook
  cannot write its line. Pulse never edits that setting; Settings → Hooks
  says "installed — nothing heard yet" for a whole install nothing was heard
  through (`Connection.Caveat.neverHeard`: no line from the agent at all, or,
  in a file Pulse owns whole, none since it was written). One agent's broken config
  fails only that agent. An agent whose install failed is not offered again
  by the setup card; the card says why.
- **One writer.** The installer writes the native `pulse-hook` launcher into
  every contract; nothing else writes the event log but it and the app's own
  dismissal. The hook records the agent's pid (the first ancestor matching
  the catalog's process rule — never the direct `sh -c` parent, never 1; or,
  for Pi, whose extension spawns the hook itself, the `pid` it sends, only
  when it is the hook's own parent) and the landing handles, from `sysctl` and the environment only: it never
  forks and never runs `ps`. `pulse-hook` refuses an agent outside the roster
  (and Grok calling Claude's hooks).

## Where each hook is installed

Five formats (`HookFormat`), each with one writer in the installer: `nested`
(a user's settings file, Claude's and Codex's shape — the flavor says
`async` and which events the vendor runs synchronously), `versioned` (a
user's `{"version": 1, "hooks"}` file), `ownedJSON` (a hook file Pulse owns
whole; `OwnedCommand` says whether an entry is a shell line or the launcher
run directly — `exec` + `args` — and an event's `matcher` is written) and
`module` (a JavaScript plugin or extension Pulse owns whole, rendered by its
adapter) and `namedEntry` (a hook file shared by every hook, keyed by hook
name: Pulse owns one root member, spliced in and out like `hooks` — every
other byte kept, a file Pulse created deleted again).

| Agent | Installed into | Form | Reports "needs you" |
| --- | --- | --- | --- |
| Claude Code | `hooks` in `~/.claude/settings.json` | `nested`, every entry `async: true` | yes — `PermissionRequest`, `Notification` permission / question (not when nobody can be shown it: `dontAsk`, `claude -p` without a permission host) |
| Codex | `~/.codex/hooks.json` (never `config.toml`) | `nested` (`async`; `SessionEnd` synchronous, ≤ 3 s; `Interrupt` async, timeout written at its 3 s cap) | **no** — its `PermissionRequest` fires before its own auto-review: installing it would be a fake wait |
| Copilot CLI | `~/.copilot/hooks/pulse.json` (Pulse's own file; `COPILOT_HOME` is not followed) | `ownedJSON`, each entry `exec` + `args` (no shell), `timeoutSec`; `notification` and `preCompact` with a `matcher` | yes — `notification` `permission_prompt` / `elicitation_dialog` |
| OpenCode (1.x and 2.x) | `~/.config/opencode/plugins/pulse.js` (Pulse's own file; `OPENCODE_CONFIG_DIR` / `XDG_CONFIG_HOME` are not followed) | `module`: one plugin, `export default { id, server, setup }` — 1.x calls `server` (its `event` hook), 2.x calls `setup` (`ctx.event.subscribe`) | yes — 1.x `permission.asked` / `question.asked`, 2.x `permission.asked` / `form.created` |
| Cursor (also Grok's Agents Window, which reads the same file; heard as Cursor) | `~/.cursor/hooks.json` | `versioned` | **no** — it has no observe-only wait event |
| Pi | `~/.pi/agent/extensions/pulse.js` (Pulse's own file; `PI_CODING_AGENT_DIR` is not followed) | `module`: an extension | yes — `ui_prompt_start` / `ui_prompt_end` (not its `/login` wait or its missing-cwd confirm) |
| Antigravity (App, `agy` CLI, IDE) | member `pulse` of `~/.gemini/config/hooks.json` (shared by every hook; the rest is never touched) | `namedEntry`: `SessionStart` / `PreInvocation` / `Stop` a flat handler list, `PostToolUse` under `matcher` `*`; `timeout` in seconds; every hook synchronous (the owner exception above) | **no** — it has no notification, permission or waiting event |
| Qwen Code | `hooks` in `~/.qwen/settings.json` | `nested`, every entry `async: true`; `Notification` with `matcher` `permission_prompt\|idle_prompt` | yes — `PermissionRequest`, `Notification` `permission_prompt` (not from `qwen -p`) |
| Droid (Factory) | `hooks` in `~/.factory/settings.json` | `nested`, no `async` (Droid has none: the owner exception above); `Notification` with `matcher` `permission_prompt\|idle_prompt\|elicitation_dialog` | yes — `Notification` `permission_prompt` / `elicitation_dialog` (not from `droid exec`) |

## What each event becomes

Every installed command is `pulse-hook <agent> <vendor event name>`; the
payload is the vendor's JSON on stdin (the two modules: the last argument).
Only the agent's own adapter reads it, and only for an event it installs:
an event's action is in its adapter's table, and `read` refines it from the
payload where the payload decides (marked *payload* below). Every line
carries the vendor's event name in its `event` column. A payload that is
not a JSON object — cut off at the 1 MiB stdin bound, broken, or plain text
— is an `ignored` line and nothing else, and so is an event the adapter
does not know or Pulse does not install (Copilot's VS Code–style PascalCase
names included: Pulse installs the camelCase ones), a known event that says
nothing Pulse shows ("ignored" below), activity or a prompt that names no
session, and a blocked event from Codex or Cursor. The `ignored` line's
message says which (`PulseHookReceiver.Ignored`); the reducer skips it.

**Step categories and facts.** A line that names a tool carries its
category (`cat`: edit, read, shell, search, web, mcp, agent, skill, plan,
other), read from the adapter's own table of its vendor's tool names
(`AgentSpec.toolCategories`; an `mcp__` tool is `mcp`) unless the adapter
says it (Cursor's `after*` events); nothing outside `Agents/` names a
vendor's tool. The `meta` column carries the bounded facts below — a
`start`'s `source` and an `end`'s `reason` are read for every agent that
sends them, a word only (`AgentSpec.reading`).

**Another host running Claude's hooks.** Cursor and its CLI (which import
`~/.claude/settings.json`) and VS Code (`chat.useClaudeHooks`) run Claude's
settings hooks with their own payloads. A Claude payload with
`cursor_version`, with both `conversation_id` and `generation_id`, with a
string `timestamp` (VS Code's ISO 8601 stamp — Claude's payload has none),
or whose `hook_event_name` is not the installed event is an `ignored` line,
"another host ran Claude's hook": never a Claude row (`Claude.foreignHost`).

**Subagents.** Inside a subagent Claude's and Codex's events carry
`agent_id`, Copilot's `agentId`, the OpenCode plugin's steps of a child
session `subagent_id` (`AgentSpec.subagentKeys`): the line's `sub`
column; Antigravity's subagent conversation is its own `conversationId`
when it differs from `rootConversationId` (the session); Qwen Code's
subagent events carry `agent_id`. A Droid Task subagent runs in a session
of its own; its `SessionStart` and `SubagentStop` name the caller
(`calling_session_id`): the adapter writes such a line under the caller with
`sub` = the subagent's session, and the book reads every later line of that
session as the caller's, by the subagent (`AgentSpec.subagentSessions`,
`SessionBook.callers`) — one row per conversation. A subagent's line never answers the main agent's block (or another
subagent's), never revives an ended turn, and its prompt is not the person's
(`attention-protocol.md`, reader rules). OpenCode's plugin folds a child
session's asks (and their answers) into the root session, sends its steps
under the root marked with the child's id (`subagent_id`), and drops its
lifecycle, prompts, to-dos and diffs — the child is learned from the
`parentID` on any session event that carries one; Pi's subagents are separate
`pi --mode json` processes, which the extension silences. Copilot's
`subagentStart` names the agent (`agentName`), not the `agentId` its own
events carry: a speaker by that name would never speak again, so it is the
main agent's status line, the name its `meta` `type`.

| Agent | Vendor event | Pulse |
| --- | --- | --- |
| **Claude** (`~/.claude/settings.json`, every entry `async: true`) | any event from another host (*payload*: `cursor_version`, `conversation_id` + `generation_id`, a string `timestamp`, another `hook_event_name`) | `ignored` — "another host ran Claude's hook" |
| | `SessionStart` (*payload*) | `start` (message = `session_title`, a custom title: the row's title over the first prompt; `meta` `src` = `source`) |
| | `UserPromptSubmit` (*payload*) | `working` (message = `prompt`; a `session_title` rides as `meta` `name`) |
| | `PostToolUse`, `PostToolUseFailure` (*payload*) | `tool` (tool = `tool_name`, an MCP tool `mcp__server__tool` as `server · tool`; message = its target — an `Agent` / `Task` call's `description`, else `subagent_type`; a `Skill`'s `skill`; a `TaskCreate` / `TaskUpdate`'s `subject`; else the command, path, URL, pattern or query; `took` = `duration_ms`; `cat` from the tool's name; a `TodoWrite`'s `tool_input.todos` → `meta` `plan` / `planNow`; a `TaskCreate` / `TaskUpdate` → `meta` `task`; `PostToolUseFailure`: `err` = 1, `meta` `err` = the first line of `error`) |
| | `PostToolUseFailure` with `is_interrupt: true` | `stopped` (the call reached Claude as an abort: the person interrupted) |
| | `PermissionRequest` (*payload*) | `permission` — ask = `tool_name: command/file_path/url` (an `Agent` call: its description), tool = `tool_name`; `AskUserQuestion` → `question`, ask = `tool_input.questions[0].question`; `ExitPlanMode` → ask = the plan's first line. `ignored` when no prompt can be shown (below) |
| | `PermissionDenied` (*payload*; async) | `status` (message = `auto mode denied <tool>`, `meta` `denied` = 1; no tool column — a status that names a tool says it runs now; `reason` is not read) |
| | `Notification` `permission_prompt` (*payload*, as every `Notification` row) | `permission` |
| | `Notification` `elicitation_dialog` / `elicitation_url_dialog` | `question` |
| | `Notification` `agent_needs_input` | `ignored` — "may be about another session" (agent view's background session, a teammate's setup question, a billing notice: the payload does not name the session that waits) |
| | `Notification` `idle_prompt` | `idle` |
| | `Notification` `elicitation_complete` / `elicitation_response` | `done` |
| | `SubagentStart` / `SubagentStop` (*payload*) | `start` / `turn` with `sub` = `agent_id`, `meta` `type` = `agent_type` — the subagent's own lifecycle, timeline only (its `SubagentStop` answers only its own block); without `agent_id`: ignored |
| | `PostCompact` (*payload*) | `status` (message = `compacted`) when `trigger` is `auto`; a manual `/compact` (the person at the prompt, no `Stop` follows) is ignored. `compact_summary` is never read |
| | `Stop` | `turn` (message = `last_assistant_message`). *payload*: with a running `background_tasks` entry of type `subagent`, `workflow` or `mcp task` the turn is not over (it wakes Claude) → `status`; with only shells, monitors or `session_crons` open → `turn` with `meta` `bg` = 1 |
| | `StopFailure` | `failed` (message = `last_assistant_message`, else `error_details`, else `error`) |
| | `SessionEnd` | `end` (`meta` `why` = `reason`) |
| | a background session (`claude --bg`, agent view: `CLAUDE_JOB_DIR` = `~/.claude/jobs/<id>` in the hook's environment, seen in 2.1.358) | the same lines, `landing` = `detached:1;attach:<id>`. `claude daemon run` and `--bg-pty-host` are services; `--bg-spare` runs the session, or none yet: its hook's own pid, never a row of its own |
| **Codex** (`~/.codex/hooks.json` only; `config.toml` is never touched) — never blocked | `SessionStart` / `UserPromptSubmit` / `Stop` / `SessionEnd` | `start` (`meta` `src` = `source`) / `working` (message = `prompt`; a subagent's, with `agent_id`, is its own task) / `turn` (message = `last_assistant_message`) / `end` (`meta` `why` = `reason`) |
| | `PostToolUse` (async) (*payload*) | `tool` (tool = `tool_name`, message = its target, `cat` from the tool's name); `apply_patch`: `tool_input.command` is the raw patch — its `*** Add File:` / `*** Update File:` / `*** Delete File:` / `*** Move to:` paths are `meta` `files`, the first (+N) the target; `update_plan`: `tool_input.plan[{step, status}]` → `meta` `plan` / `planNow` |
| | `SubagentStart` / `SubagentStop` (*payload*; async) | `start` / `turn` with `sub` = `agent_id` (the child thread; `session_id` is the root's), `meta` `type` = `agent_type` — timeline only, never the person's turn |
| | `PostCompact` (*payload*; async) | `status` (message = `compacted`) when `trigger` is `auto`; manual ignored. `PreCompact` is never installed (its `continue: false` stops the compaction) |
| | `Interrupt` (async, ≤ 3 s; root turns only) | `stopped` (the person interrupted the turn) |
| | a turn that ends on an error | nothing: Codex fires no `Stop` for it, and Pulse infers nothing — the row stays working until the next event, the process's exit or the silent bound |
| | `PermissionRequest` | never installed, not read (fires before Codex's own auto-review) |
| **Copilot CLI** (`~/.copilot/hooks/pulse.json`, `exec` + `args`) | `sessionStart` (*payload*) / `sessionEnd` | `start` (message = `initialPrompt`, a `-p` run's prompt: the session's name; `meta` `src` = `source`) / `end` (`meta` `why` = `reason`) |
| | `userPromptSubmitted` | `working` (message = `prompt`) |
| | `postToolUse` / `postToolUseFailure` (synchronous — the owner-approved exception) | `tool` (the tool ran: answers a `permission_prompt`; tool = `toolName`, message = the command or path in `toolArgs`, a JSON string; `postToolUseFailure`: `err` = 1, `meta` `err` = the first line of `error`; `cat` from the runtime tool name — `update_todo` is a plan step, its arguments are undocumented; with `agentId`: the subagent's step, never the answer to the main agent's block) |
| | `agentStop` (synchronous — the owner-approved exception) | `turn` |
| | `notification` `permission_prompt` / `elicitation_dialog` (*payload*; installed with `matcher` `permission_prompt\|elicitation_dialog\|agent_idle`) | `permission` / `question` |
| | `notification` `agent_idle` | ignored (a background subagent's idle, not the session's turn) |
| | `errorOccurred` (*payload*) | `failed`, message = `error.message` when `recoverable: false`; else `status` (message = `recoverable error`; work going on: never starts a turn); either way `meta` `err` = `error.name` |
| | `subagentStart` (*payload*; cannot block) | `status` by the main agent, `meta` `type` = `agentName`, message = `subagent started` |
| | `preCompact` (*payload*; notification only, `matcher` `auto`) | `status` (message = `compacting`); `trigger: manual` ignored |
| **OpenCode 1.x** (plugin `~/.config/opencode/plugins/pulse.js`, `event` hook; payload as the last argument, the plugin's own shape; one child at a time, in order; a subagent's child session dropped, its asks sent under the root session) | `session.created` | `start` (message = a non-default `info.title`) |
| | `session.updated` (sent when a root's non-default title changes) | `title` (message = `info.title`); sent once with `archived` when `info.time.archived` is set (there is no `session.archived` event) → `end` (`meta` `why` = `archived`) |
| | `todo.updated` (*payload*; a root's only) | `status` (message = `plan updated`; `todos[{content, status}]` → `meta` `plan` / `planNow`) |
| | `session.diff` (*payload*; a root's only, a non-empty diff only) | `status` (message = `N files changed`; `diff[].file` → `meta` `files`, at most 16) |
| | `message.part.updated` (*payload*: `phase`) | a user message's first non-synthetic text (`message.updated` role user, observed) → `working` (message = the text: the title); a tool part's first `running` state → `status` (tool = `tool`, message = one input argument: what runs now); its `completed` / `error` state, once per `callID` → `tool` (`err` on error, `took` = `time.end − time.start`; a call an abort interrupted is not sent); a `skill` call's target is its `name`; a child session's steps carry `subagent_id` |
| | `session.status` `busy` (sent when it changes) / `retry` (*payload*) | `status` (anything else: `ignored`) |
| | `permission.asked` (*payload*: the ask) | `permission` (ask = `permission: patterns`; tool = the asking call's tool, by `tool.callID`, else the permission). The plugin reports it and never answers it |
| | `question.asked` (*payload*: the ask) | `question` (ask = first question) |
| | `permission.replied` / `question.replied` / `question.rejected` (*payload*: `pending`) | `done` when no other ask of the root is open; else ignored (the lamp stays red) |
| | `session.idle` | `turn` (message = the last text part of the run's reply, which the plugin kept as `last_assistant_message`; not sent after an abort) |
| | `session.error` (*payload*: `error_name`) | `MessageAbortedError` → `stopped`; `ContextOverflowError` → `status` (`compacting`: auto-compaction goes on; with it off, `session.idle` follows); else `failed` (message = the error's message); no `sessionID` → ignored ("no session") |
| | `session.compacted` | `status` (message = `compacted`) |
| | `session.deleted` | `end` |
| **OpenCode 2.x** (the same plugin, `setup`: `ctx.event.subscribe`; events of another folder skipped) | `session.created` / `session.renamed` | `start` (message = `title`) / `title` (sent when it changes) |
| | `session.execution.started` / `session.inbox.enqueued` (user items only) | `working` (no text) / `working` (message = the item's text) |
| | `session.tool.called` | `status` (tool = the name `session.tool.input.started` gave the call — observed, never sent —, message = one input argument) |
| | `session.tool.success` / `session.tool.failed` | `tool` (`err` on failed, `took` from the events' `created` clocks; a child session's carry `subagent_id`) |
| | `permission.asked` (*payload*) | `permission` (ask = `message`, else `action: resources`; tool = the asking call's, by `source.id`, else the action) |
| | `form.created` (*payload*) | `question` (ask = the first field's `description`, else its `title`, else the form's) |
| | `permission.replied` / `form.replied` / `form.cancelled` (*payload*: `pending`) | `done` when no other ask of the root is open; else ignored |
| | `session.execution.succeeded` / `session.execution.failed` | `turn` (message = the last `session.text.ended` text, observed, never sent on its own) / `failed` (message = `error.message`) |
| | `session.execution.interrupted` (*payload*: `reason`) | `user` → `stopped`; `inactivity` → `failed`; `superseded` / `shutdown` ignored |
| | `session.retry.scheduled` / `session.compaction.ended` | `status` (message = `retrying` / `compacted`; no cost or token field is read) |
| | `session.deleted` | `end` |
| **Cursor** (`~/.cursor/hooks.json`; session = `conversation_id`, read before `session_id`; cwd = `workspace_roots[0]`) — never blocked | `sessionStart` / `sessionEnd` (*payload*) | `start` / `end` (`meta` `why` = `reason`, `err` = the first line of `error_message`) |
| | `afterShellExecution` (*payload*) | `tool` (tool = `Shell`, message = `command`, `took` = `duration` when present; `output` is never read) |
| | `afterFileEdit` (*payload*) | `tool` (tool = `Edit`, message = `file_path` relative to its workspace root, else its name; `edits` are never read) |
| | `afterMCPExecution` (*payload*) | `tool` (tool = `tool_name` — the payload names no server; `cat` = `mcp`; `took` = `duration`; `tool_input` / `result_json` are never read) |
| | `postToolUseFailure` (*payload*; observational, no output read) | `tool` (tool = `tool_name`, message = its target, `err` = 1, `meta` `err` = `failure_type`, `took` = `duration`); `is_interrupt: true` → `stopped` |
| | `afterAgentResponse` (*payload*) | `tool` with no tool name (message = `text`: the turn's last words so far) |
| | `stop` (*payload*: `status`) | `completed` → `turn`; `error` → `failed` (no error text); `aborted` → `stopped` |
| **Pi** (extension `~/.pi/agent/extensions/pulse.js`; payload as the last argument; nothing sent when `ctx.mode` is `json` or `print`; one child at a time, in emission order) | `session_start` / `session_shutdown` (neither sent on `reason: "reload"`) | `start` (message = `getSessionName()`, when set; `meta` `src` = its `reason`, forwarded as `source`) / `end` (flushes the queue; `meta` `why` = `reason`) |
| | `session_info_changed` | `title` (message = the new name; empty clears it) |
| | `agent_start` | `working` (a run began; no text) |
| | `message_start` (sent for `role: "user"` only) | `working` (message = the message's text: the title; a skill block is sent as `/skill:name args`, never its path) |
| | `tool_execution_start` (not sent with `parentToolCallId`) | `status` (tool = `toolName`, message = its target: what runs now; a long tool is not a stall) |
| | `tool_execution_end` (not sent with `parentToolCallId`) (*payload*) | `tool` (tool = `toolName`, message = the target the extension kept from the call's `tool_execution_start` by `toolCallId` — `command` for bash / powershell, `path` for read / edit / write / ls, `pattern` for grep / find, else the first of command, path, file_path, pattern, url, query; `err` = `isError`, `took` = `durationMs`. Sliced at 2000 characters only to bound the argv; the receiver redacts the whole value before it shortens it) |
| | `ui_prompt_start` `kind: confirm` / `select`, `input`, `editor` (*payload*) | `permission` / `question` (ask = `title`; never the event's `reason`, which is `ui_prompt`) — as Pi's own `setBlocked` reporter says them |
| | `ui_prompt_start` / `ui_prompt_end` `kind: custom` (*payload*) | `ignored` — "a prompt that does not block" (a custom view; Pi never marks it blocked) |
| | `ui_prompt_end` | `done` |
| | `agent_settled` (*payload*) | `turn` (message = the run's last assistant words, which the extension kept from `agent_end`); `failed` when that message stopped on an error (message = its `errorMessage`); `stopped` when `aborted` (the person pressed Escape: no words) |
| | `agent_end` | observed by the extension to fill `agent_settled`; never sent |
| **Antigravity** (member `pulse` of `~/.gemini/config/hooks.json`; session = `rootConversationId`, else `conversationId`; `sub` = `conversationId` when it differs from the root; cwd = `cwd`, else `workspacePaths[0]`) — never blocked | `SessionStart` | `start` (a subagent's: timeline only) |
| | `PreInvocation` (before each model call) | `tool` with no tool name: work going on — it makes a done conversation read running again (no prompt event exists; `lastUserInput` is never read) |
| | `PostToolUse` (*payload*; `matcher` `*`) | `tool` (tool = `toolCall.name`; message = `CommandLine` for `run_command`, `Path` relative to its workspace for `read_file` / `write_file` / `edit_file`, `query` for `search_web`, `ServerName · ToolName` for `call_mcp_tool`; `err` = 1 and `meta` `err` = the first line of a non-empty `error`; `cat` from the tool's name, an `mcp_` tool `mcp`; `result` is never read) |
| | `Stop` (*payload*: `terminationReason`, `fullyIdle`) | `turn`; `USER_CANCELED` → `stopped`; `ERROR` or a non-empty `error` → `failed` (message = `error`); `fullyIdle: false` (background tasks still run) → `status` "background tasks running" |
| **Qwen Code** (`hooks` in `~/.qwen/settings.json`; session = `session_id`; `sub` = `agent_id`) | `SessionStart` / `SessionEnd` | `start` (`meta` `src` = `source`) / `end` (`meta` `why` = `reason`) |
| | `UserPromptSubmit` | `working` (message = `prompt`) |
| | `PostToolUse` / `PostToolUseFailure` (*payload*) | `tool` (tool = `tool_name`, message = its target, `took` = `duration_ms`; a failure: `err` = 1, `meta` `err` = the first line of `error`; `is_interrupt: true` → `stopped`; `tool_response` is never read) |
| | `PermissionRequest` (*payload*; heard only — async) | `permission` (ask = the tool call); an `ask_user…` tool → `question`; from `qwen -p` → `ignored` |
| | `Notification` (*payload*) | `permission_prompt` → `permission` (ask = `message`); `idle_prompt` → `idle`; anything else → `ignored` |
| | `Stop` / `StopFailure` | `turn` / `failed` (message = `error_details`, else `error`) |
| | `PermissionDenied` (*payload*) | `status` ("auto mode denied <tool>") |
| | `SubagentStart` / `SubagentStop` (*payload*) | `start` / `turn` of the subagent (`sub` = `agent_id`, `meta` `type` = `agent_type`) |
| | `PostCompact` (*payload*) | `auto` → `status` ("compacted"); `manual` → `ignored` (`compact_summary` is never read) |
| **Droid** (`hooks` in `~/.factory/settings.json`; session = `session_id` — a Task subagent's is its own) | `SessionStart` / `SessionEnd` | `start` / `end` |
| | `UserPromptSubmit` | `working` (message = `prompt`) |
| | `PostToolUse` (*payload*) | `tool` (tool = `tool_name`, message = its target; an MCP tool `<server>___<tool>` → `server · tool`, `cat` = `mcp`; `tool_response` is never read) |
| | `Notification` (*payload*) | `permission_prompt` → `permission`, `elicitation_dialog` → `question` (ask = `message`); `idle_prompt` → `idle` |
| | `Stop` / `SubagentStop` | `turn` (a subagent's: the caller's line, `sub` = the subagent's session) |
| | `PreToolUse` / `PostInvocation` | never installed (a tool gate; a turn's continue / terminate) |

**What Claude says without a prompt.** Claude runs `PermissionRequest`
hooks in sessions that cannot show a prompt and denies the call when no hook
decides; in `dontAsk` mode it denies whatever is not pre-approved. Neither is
a wait: the line is `ignored`, "no prompt can be shown" — `permission_mode`
`dontAsk`, or a Claude process running `-p` / `--print` without
`--permission-prompt-tool` (its argv, `AgentProcessRule.promptlessFlags`).
With that flag (the Agent SDK's host — Claude Desktop, the VS Code
extension) it does show its prompt and stays a wait. A run nobody sits at
is no conversation of the person's either: every line of such a process
(any agent with `promptlessFlags`: `claude -p`, `qwen -p` / `--prompt=…`,
`pi -p`, `cursor-agent -p`, `copilot -p`, `codex exec`, `droid exec`) is
`ignored`, "no prompt can be shown" — heard, never a row. A flag is a whole
argument or its `--flag=value` form; a subcommand (`exec`) counts only as
the first argument that is not a flag; the program, and the script an
interpreter runs, are never arguments.

**Silenced installs.** Settings → Hooks reads, never writes, what keeps an
installed hook from running (`HookContract.offSwitches`,
`Connection.Caveat`): Claude's `disableAllHooks: true` in
`~/.claude/settings.json` ("turned off in Claude's settings"), and
`allowManagedHooksOnly` / `disableAllHooks: true` in
`/Library/Application Support/ClaudeCode/managed-settings.json` or
`managed-settings.d/*.json` ("a managed policy keeps Claude from running
it"); Copilot's `allowManagedHooksOnly: true` or
`strictPluginOnlyCustomization: true` in
`/Library/Application Support/GitHubCopilot/managed-settings.json`
(hooks-reference, "Managed hook restrictions": user and standalone hooks
are blocked — "a managed policy keeps Copilot from running it"; the MDM
plist and the strict key's array form are not read), then its
`disableAllHooks: true` in `~/.copilot/settings.json`
(cli-config-dir-reference: it disables repository- and user-level hooks). A project's own `disableAllHooks: false` can override the user's
`true`; Pulse reads only the user file and says so as a warning, not a
verdict. Codex trusts each hook by a hash of its entry
(`engine/discovery.rs`): any change Pulse makes leaves its entries
"modified" and silent until the person trusts them again in `/hooks`.
Pulse does not guess at that from a process's start: Settings says only
what the log proves — nothing heard since the install, on a log that has
kept every line. Codex's
`allow_managed_hooks_only` lives in `config.toml`, which Pulse never reads.

**What Pi cannot report.** Pulse sees only what passes through Pi's
extension events. Pi's `/login` OAuth wait (`setBlocked("login")`) and its
"Session cwd not found" confirm on resume (`promptForMissingSessionCwd`)
show no `ui_prompt_*` event: Pi waits there and the lamp does not turn red.

**Order.** Each event is one `pulse-hook` child and the log numbers lines
in the order the children take its lock, so the extension spawns the next
child only when the one before it has exited (or after a 1.5 s guard), keeps
at most 64 waiting (a block, its answer, the turn's end and the shutdown are
dropped last) and spawns whatever is left at once on `session_shutdown`. A
prompt's end is never numbered before its start.

## The manifest

`docs/vendor-formats.json` has one entry per adapter, and each entry holds
only a `hooks` block:

| `source` | Meaning | Required fields |
| --- | --- | --- |
| `repo` | Open source; the receiver follows this commit | `repo`, `commit` (40 hex), `watch` (vendor files that define the hooks), `checked`, `events`, `tests` — or, for an adapter that supports several release lines at once (OpenCode 1.x and 2.x), `pins` in place of `commit` / `watch`: each with its `line`, the `branch` it is released from, the `tag` read, its `commit` and `watch` |
| `docs` | Closed source; public documentation was read | `urls`, `checked`, `events`, `tests` |

`events` must equal the adapter's `HookContract.events`. `tests` names test
files (grouped by component) that exercise the contract; each must exist and
mention the agent.

`scripts/catalog_check.py` (in `gates.sh`) fails when an agent has no
adapter file or no entry, an entry carries anything besides `hooks`, a repo
block lacks a full commit or watch list, the events disagree with the
adapter, a named test file is missing or never mentions the agent, a
contract lists a gating event, or a source outside `PulseKit/Agents/` spells
an installed vendor event. It also holds two facts: an agent that can raise
a block installs an event that answers it (`HookContract.answerEvents`: a
per-tool event, or the vendor's own "replied" / "prompt closed"), and every
agent installs its per-tool event (`HookContract.reportsToolActivity`) — the
answer to a permission, and the only silence that means a stall. Each was
checked non-blocking at exit 0 with empty output against the pinned source.
**Changing a hook contract means updating its block and its test in the same
change.**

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
  first page (the hooks page) gives a heading of their own are compared with
  `known`, the events it headed when it was last checked.

**Red** (exit 1): an installed event no longer appears, a watched file is
gone, or a source could not be read — the contract may be broken. **Yellow**
(a warning, exit 0): a new event-shaped name — read it, it may be a wait
Pulse can show. Commits that changed no name are listed and pass. It only
reads public sources and prints; it writes nothing.

After reading: fix the receiver and its test if the contract moved, then
move the pin (`commit`, `checked`, and `known` for a docs block) — the same
change, so the gate and the sentinel agree.
