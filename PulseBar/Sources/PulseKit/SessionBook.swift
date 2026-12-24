import Foundation

/// The event core: every session Pulse knows, the one state each is in, and
/// what its events said about it — from the agents' own hook events.
///
/// Pulse reads no vendor session file. Each supported agent's hook appends
/// one v11 line to the event log (`EventLog`) when a session starts, takes a
/// prompt, runs a tool, is blocked, finishes its turn or ends; a process exit
/// ends a session. This is the reducer those lines feed, in `seq` order — a
/// pure value, `apply` in, `sessions` out — and `TrayState.project` turns it
/// into what the tray draws. At launch the engine replays the whole log
/// through it before the first projection, so everything here — the steps,
/// the title, the turn's clock — is rebuilt from the log and never kept
/// anywhere else. The quick facts a row's second line and the detail page
/// say (`SessionFacts`) are read from here at render time (`facts(for:)`):
/// they are not part of the projection.
///
/// What a session says about itself, from its events only:
///
/// - **steps**: the last tool line that named its tool (the tool, its
///   target, when, whether it failed, how long it ran, which subagent ran
///   it), the tools `status` lines say are running now (each
///   until its own step), and the clock of the prompt that started the
///   current turn — the row's quiet "last step" and its turn's duration;
/// - **title**: the vendor's own name for the session when it has one (a
///   `title` line, or a `start` that carries it), else the first prompt
///   that says something (not "continue"); and the latest prompt;
/// - **this turn** (`TurnDigest`): the main agent's tools, the files,
///   skills and MCP servers the turn touched, each subagent's own steps —
///   started over with the turn, like its clock;
/// - **last words**: what the latest turn line carried; **error**: the text
///   of a turn that ended on an error (a `failed` line), until the next turn
///   starts (a prompt, or work after the turn ended). Tokens, context,
///   cost and model are never read — a decision.
///
/// The rules, each an owner decision:
///
/// - **Red only from a blocked event** (`permission`, `question`,
///   `waiting`), and never for an agent whose hook cannot say it is blocked
///   (Codex, Cursor: `waiting: .none`).
/// - **A finished turn is a result**: never red; it stays until it is seen,
///   the next prompt or the session's end (`TrayState`, `ResultLedger`). A
///   turn that ended while work it handed off still runs (`meta` `bg` on a
///   `status` line) is no result: the agent goes on when that work reports.
///   A turn within `stopGraceMs` of a block does not clear it at once (the
///   vendors' event order is not ours): it is held, and applies when the
///   grace ends (`settleHeldTurns`, the next event, the tick) or as soon as
///   the block is answered before it — a turn is never dropped, so a denied
///   prompt cannot leave the lamp red. A turn the person watched finish
///   (`front`) is owed to nobody, and `idle` (Claude's `idle_prompt`, a
///   minute after the turn) is a turn only while the session was still
///   working or blocked — it never revives a turn already seen.
/// - **An answer arrives as activity**: nothing writes `done` when a
///   permission is granted in the vendor's own prompt — the next `tool` line
///   (or prompt) stamped after the raise is the answer. When the block and
///   the tool line both name their tool, only that tool answers it: a
///   parallel tool finishing is not the person saying yes, and a `status`
///   line (a retry, a recoverable error) is no answer at all. Every line is
///   applied, so a parallel tool written after the answer no longer
///   hides it. An agent whose module sends every reply
///   (`AgentSpec.stepsAnswerBlocks` false) is answered by the reply alone.
/// - **A block raised while no turn was live** (a background subagent's
///   ask after the turn ended) is answered back to where the session was —
///   your turn, or at its prompt — never into a turn nobody started.
/// - **Two speakers can wait at once**: a block raised over another
///   speaker's leaves that one open behind it (`Session.waiting`); when the
///   newer is answered the older is the block again, on its own clock. The
///   same speaker's next ask replaces its last one — a refusal sends no
///   event, so nothing says the earlier ask is still open.
/// - **`done`** (the vendor's "resolved") and **`dismiss`** (Pulse's own)
///   clear the session they name; an empty session clears only the agent's
///   session-less session in the folder it names (every session-less one of
///   the agent when it names none), never one that has an id. After a
///   `dismiss` the same block said again right after (same kind, inside the
///   first raise's grace, no work since) stays cleared; after the vendor's
///   `done` it is raised again.
/// - **`ignored`** lines change no state: they record what the receiver
///   heard. One that names a session the book holds goes on its timeline.
/// - **A subagent is not the person** (a line with `sub`): its line never
///   answers a block the main agent — or another subagent — raised, never
///   revives a turn that has ended (your turn and idle stay), and its prompt
///   is not the person's prompt (no title, no latest prompt, no turn clock);
///   its steps go on the timeline marked as its own. Only its own block is
///   answered by its activity, its `done` or its end of turn — and its
///   block is answered by no other speaker's step: only by its own lines,
///   a prompt, a `done`, a stop or the session's end. The main UI's notice
///   of its ask, right after it (Claude's `Notification`, which names no
///   subagent), is the same ask said again: it stays the subagent's.
/// - **An end is final for what came before it**: a turn, a prompt or a
///   step stamped no later than the session's end (lines numbered out of
///   order) revives nothing.
/// - **`stopped`**: the person stopped the run at the agent's prompt — the
///   session is at its prompt with nothing owed, and no last words.
/// - **Every line says where it came from**: the session keeps the vendor
///   event that put it in its current state (`stateEvent` — the why cites
///   it), its newest event (`lastEvent`) and its last `maxTimeline` heard
///   lines with what each did (`timeline`, the detail page's), all rebuilt
///   by the launch replay like everything else here.
/// - **An exit ends a session**: a process exit (kqueue) or a pid found dead
///   ends every live session that pid ran. Nothing here guesses "running".
///   A result nobody has looked at outlives its session (`Session.closed`),
///   unless the person ended it themselves (`EndReason.isPersons`).
package struct SessionBook: Equatable, Codable {
    package private(set) var sessions: [SessionKey: Session] = [:]
    /// A subagent that runs as a session of its own (`AgentSpec
    /// .subagentSessions`): its session's key → the session that called it.
    /// Learned from the first line that names both (the subagent's start,
    /// read as the caller's line by `sub`); every later line of the
    /// subagent's own session is the caller's, spoken by that subagent —
    /// one row per conversation, never one per subagent.
    package private(set) var callers: [SessionKey: String] = [:]

    /// The one window for "the same ask, said twice": a re-raise inside it
    /// is the same block, a turn ending inside it is held, a dismissed
    /// block's echo inside it is not news, and the tray's newly-blocked
    /// edge allows the same slack (`TrayState.reraiseSlackMs`).
    package static let sameAskMs: Int64 = 20_000
    /// A turn ending this soon after a block does not clear it.
    package static let stopGraceMs: Int64 = sameAskMs
    /// How far an event's stamp may run ahead of now before it is refused.
    package static let clockFutureToleranceMs: Int64 = 5 * 60 * 1000
    /// A session nothing has said anything about for this long is dropped.
    package static let retentionMs: Int64 = 24 * 60 * 60 * 1000
    package static let maxSessions = 256
    /// Running tools kept per session.
    package static let maxRunning = 8
    /// Other speakers' open blocks kept behind the current one.
    package static let maxWaiting = 8
    /// Distinct files a turn's edits are counted over.
    package static let maxTurnFiles = 200
    /// Task-list items kept per session.
    package static let maxTasks = 200
    /// A step's target is at most this many characters.
    package static let stepTargetLimit = 120
    /// Heard lines kept per session — the detail page's timeline.
    package static let maxTimeline = 40
    /// Steps kept behind one timeline entry (`Heard.steps`).
    package static let maxStepsPerEntry = 8
    /// Subagent types kept per session.
    package static let maxSubagentTypes = 16
    /// End reason recorded when a single-session CLI switches to a new
    /// session id on the same live PID (`/new`, `/resume`, `/fork`).
    package static let switchedEndReason = "switch"

    package init() {}

    // MARK: - Events

    /// One event line, in `seq` order. Returns whether anything but the
    /// timeline changed — an `ignored` line, or one that moves nothing, is
    /// heard and changes nothing.
    @discardableResult
    package mutating func apply(_ incoming: AttentionRecord, nowMs: Int64) -> Bool {
        // A line from no time Pulse believes teaches nothing, a caller
        // included; an `ignored` line changes no state, so it learns none.
        guard incoming.ms > 0, incoming.ms <= nowMs + Self.clockFutureToleranceMs else { return false }
        let record = routed(incoming, learn: incoming.kind != .ignored)
        let kind = record.kind
        if kind == .ignored {
            hearIgnored(record)
            return false
        }
        let agent = record.agent
        // No fake Waiting: an agent whose hooks cannot report a block is
        // never blocked, whoever wrote the line.
        if kind.isBlocking, agent.waitingSource == .none { return false }
        let ms = record.ms
        let spelled = record.session.trimmingCharacters(in: .whitespacesAndNewlines)

        if kind.isResolution, spelled.isEmpty {
            // An empty resolution clears the agent's session-less entries
            // only: the one of the folder it names, or — naming none — every
            // one.
            let folder = record.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
            let folderKey = SessionKey(agent, "", cwd: record.cwd)
            let redacted = ContentSanitizer.redact(folder)
            var changed = false
            for key in sessions.keys.sorted() {
                guard let session = sessions[key], session.agent == agent, session.session.isEmpty else { continue }
                if !folder.isEmpty, key != folderKey, session.cwd != redacted { continue }
                changed = resolve(key, record: record) || changed
            }
            return changed
        }

        let key = SessionKey(agent, spelled, cwd: record.cwd)
        let before = sessions[key]
        guard let signal = Signal(kind),
              var session = before ?? introduce(key: key, session: spelled, kind: kind, ms: ms)
        else {
            return false
        }
        // A held turn whose grace this event's clock has passed goes first.
        Self.settleHeldTurn(&session, nowMs: ms)
        note(record, ms: ms, into: &session)
        let prior = session.state
        let speaker = Speaker(record.sub)
        Self.transition(signal, by: speaker, record: record, new: before == nil, in: &session)
        let heardSub = record.sub.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.hear(&session, Self.heard(record, effect: Self.effect(of: record, prior: prior, now: session), sub: heardSub))
        let superseded = supersedeSameProcess(
            agent: agent,
            pid: session.pid,
            keeping: key,
            spelled: spelled,
            signal: signal,
            atMs: ms
        )
        return land(session, before: before) || superseded
    }

    /// The line as the conversation it belongs to: a subagent's own session
    /// speaks in its caller's (`callers`). Learns a caller from a line by a
    /// subagent whose agent runs its subagents as sessions.
    private mutating func routed(_ record: AttentionRecord, learn: Bool) -> AttentionRecord {
        guard record.agent.spec.subagentSessions else { return record }
        let spelled = record.session.trimmingCharacters(in: .whitespacesAndNewlines)
        let sub = record.sub.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sub.isEmpty, !spelled.isEmpty, sub != spelled {
            // A subagent's subagent speaks in the root conversation.
            let root = root(of: spelled, agent: record.agent)
            let child = SessionKey(record.agent, sub)
            if learn, callers[child] == nil, root != sub {
                callers[child] = root
                // A row it made before its caller was known goes.
                sessions.removeValue(forKey: child)
            }
            guard root != spelled else { return record }
            var copy = record
            copy.session = root
            return copy
        }
        guard sub.isEmpty, !spelled.isEmpty, callers[SessionKey(record.agent, spelled)] != nil else { return record }
        var copy = record
        copy.session = root(of: spelled, agent: record.agent)
        copy.sub = spelled
        return copy
    }

    /// The conversation a session speaks in: its caller's, followed to the
    /// top (bounded, so a cycle cannot hang the reducer).
    private func root(of session: String, agent: AgentID) -> String {
        var current = session
        for _ in 0..<8 {
            guard let caller = callers[SessionKey(agent, current)], caller != current else { break }
            current = caller
        }
        return current
    }

    /// How soon after a session's end the next one in its process starts when
    /// the person switched conversations. Later, the same pid may be another
    /// process — nothing follows a closed one — so the result stays.
    package static let switchWindowMs: Int64 = 5_000

    /// For a single-session CLI agent, a new session id on the same live PID
    /// supersedes any older live session still bound to that PID (Pi `/new`
    /// / `/resume` / `/fork`, Claude `/clear`, a Codex or Copilot resume).
    ///
    /// The vendor's own start of a session (`started`) is the evidence: one
    /// process runs one conversation, so the older one is over. A prompt
    /// alone is weaker — it may be a pid two sessions resolved to — so it
    /// never ends a session that is blocked: a wait the person can still be
    /// shown is not hidden on an inference.
    private mutating func supersedeSameProcess(
        agent: AgentID,
        pid: Int32,
        keeping key: SessionKey,
        spelled: String,
        signal: Signal,
        atMs ms: Int64
    ) -> Bool {
        guard agent.spec.singleSessionPerProcess,
              pid > 1,
              !spelled.isEmpty,
              signal == .started || signal == .prompt
        else { return false }
        var changed = false
        for (otherKey, other) in sessions
        where otherKey != key && other.agent == agent && !other.isEnded && other.lastEventMs <= ms
            && (other.pid == pid || (other.closedPid == pid && ms - other.lastEventMs <= Self.switchWindowMs)) {
            if signal == .prompt, case .blocked = other.state { continue }
            var copy = other
            copy.endReason = Self.switchedEndReason
            Self.set(&copy, .ended(atMs: ms), at: ms, event: "")
            sessions[otherKey] = copy
            changed = true
        }
        return changed
    }

    // MARK: - The state machine

    /// Who spoke: the main agent, or one of its subagents (the vendor's id,
    /// at most 80 characters). A subagent is not the person: it never
    /// answers a block it did not raise, never revives a turn that has
    /// ended, and its prompt is never the person's.
    package enum Speaker: Hashable, Sendable {
        case main
        case sub(String)

        package init(_ raw: String) {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            self = id.isEmpty ? .main : .sub(String(id.prefix(80)))
        }
    }

    /// What a line means to the state machine — the protocol's kinds,
    /// folded to the moves a session can make. `ignored` is none: it is
    /// heard, never a move.
    package enum Signal: Hashable, Sendable {
        /// The session started or resumed (`start`).
        case started
        /// A prompt (`working`).
        case prompt
        /// Work: a step finished (`tool`) or work goes on (`status`).
        case activity
        /// Blocked on the person (`permission`, `question`, `waiting`).
        case raise(AttentionKind)
        /// The person stopped the run at its prompt (`stopped`).
        case stopped
        /// The vendor named the session (`title`).
        case named
        /// The turn ended (`turn`, `failed`).
        case turnEnd
        /// It sat at its prompt (`idle`).
        case atPrompt
        /// The vendor closed its prompt (`done`) or it was set aside in
        /// Pulse (`dismiss`).
        case resolved
        /// The session ended (`end`).
        case ended

        package init?(_ kind: AttentionKind) {
            switch kind {
            case .start: self = .started
            case .working: self = .prompt
            case .tool, .status: self = .activity
            case .permission, .question, .waiting: self = .raise(kind)
            case .stopped: self = .stopped
            case .title: self = .named
            case .turn, .failed: self = .turnEnd
            case .idle: self = .atPrompt
            case .done, .dismiss: self = .resolved
            case .end: self = .ended
            case .ignored: return nil
            }
        }
    }

    /// The one transition: a signal, by a speaker, on a session. Every rule
    /// about who may move what is here — the main agent's moves and a
    /// subagent's, side by side, per signal.
    private static func transition(_ signal: Signal, by speaker: Speaker, record: AttentionRecord, new: Bool, in session: inout Session) {
        let kind = record.kind
        let ms = record.ms
        let event = record.event
        // A subagent's own open block, the only one its lines can answer.
        var owned: Block?
        if case .sub(let id) = speaker, case .blocked(let block) = session.state, block.sub == id { owned = block }
        let live = isLive(session.state)

        switch signal {
        case .raise(let raised):
            // Whoever raised it, the work cannot go on.
            raise(raised, record: record, at: ms, new: new, in: &session)

        case .started:
            guard speaker == .main else { return }
            // A background session's host stops and restarts it on its own:
            // nobody came back, so a result nobody saw stays.
            if case .yourTurn = session.state, session.isBackground { return }
            // A start mid-work (a resume, a compaction) says nothing about
            // the work; otherwise the session is at its prompt.
            if session.state != .working { set(&session, .idle, at: ms, event: event) }
            // A session the vendor already named (a resume).
            let name = TitleHeuristics.firstLine(record.message)
            if !name.isEmpty { session.name = name }

        case .prompt:
            guard speaker == .main else {
                // Its own task, not the person's prompt.
                if live { session.activityMs = max(session.activityMs, ms) }
                return
            }
            session.activityMs = max(session.activityMs, ms)
            // A custom name riding on the prompt (Claude's `session_title`).
            let named = TitleHeuristics.firstLine(record.meta.name)
            if !named.isEmpty { session.name = named }
            prompt(record, at: ms, into: &session)
            // A prompt stamped no later than the session's end is from
            // before it: it revives nothing.
            if !endedBefore(session, ms) { answer(&session, at: ms, event: event, prompted: true) }

        case .activity:
            if case .sub = speaker {
                // Work inside a live turn — never a turn of its own after
                // the person's has ended. A session met only now is working.
                guard live || new else { return }
                session.activityMs = max(session.activityMs, ms)
                session.toolMs = max(session.toolMs, ms)
                if record.meta.denied { session.turnDenied += 1 }
                progress(record, at: ms, into: &session)
                guard ms > session.stateSinceMs || new else { return }
                if new, !live {
                    set(&session, .working, at: ms, event: event)
                } else if let owned, answers(record, owned) {
                    answer(&session, at: ms, event: event, restoring: true)
                } else {
                    dropWaiting(answeredBy: record, in: &session)
                }
                return
            }
            mainActivity(record, new: new, in: &session)

        case .stopped:
            if case .sub = speaker {
                answerOwned(owned, speaker, record: record, in: &session)
                return
            }
            stop(&session, at: ms, event: event)

        case .named:
            guard speaker == .main else { return }
            // The vendor's name for the session; an empty one clears it.
            session.name = TitleHeuristics.firstLine(record.message)

        case .turnEnd:
            if case .sub = speaker {
                // The subagent is done: its own ask is over; the session's
                // turn goes on — or, raised after it ended, stays over.
                answerOwned(owned, speaker, record: record, in: &session)
                return
            }
            // A turn stamped no later than the session's end is from before
            // it (the lines were numbered out of order): heard, no state.
            if endedBefore(session, ms) { return }
            if kind == .failed {
                let error = TitleHeuristics.firstLine(record.message)
                if !error.isEmpty { session.lastError = error }
            } else {
                let words = TurnWords.clean(record.message)
                if !words.isEmpty { session.lastWords = words }
            }
            session.failedTurn = kind == .failed
            session.background = record.meta.background
            turn(&session, at: ms, front: record.front == true, event: event)

        case .atPrompt:
            if case .sub = speaker {
                answerOwned(owned, speaker, record: record, in: &session)
                return
            }
            // Sat at its prompt a while: news only if Pulse had not seen the
            // turn end (still working or blocked — an Esc on a prompt fires
            // no Stop — or a session met just now).
            switch session.state {
            // At its prompt, waiting for work it handed off to report.
            case .working where session.background:
                break
            case .working, .blocked, .dismissedWait:
                session.failedTurn = false
                turn(&session, at: ms, front: record.front == true, event: event)
            case .idle where new:
                turn(&session, at: ms, front: record.front == true, event: event)
            case .idle, .yourTurn, .ended:
                break
            }

        case .resolved:
            if case .sub = speaker {
                // Its own prompt closed; a dismissal is Pulse's, never a
                // subagent's.
                if kind == .done { answerOwned(owned, speaker, record: record, in: &session) }
                return
            }
            _ = clear(&session, at: ms, dismissal: kind == .dismiss, event: event)

        case .ended:
            if case .sub = speaker {
                answerOwned(owned, speaker, record: record, in: &session)
                return
            }
            close(&session, at: ms, event: event, byPerson: EndReason.isPersons(record.meta.why))
        }
    }

    /// The session is over. A result nobody has looked at outlives it — the
    /// process went, the work did not — unless the person ended it
    /// themselves; anything else leaves with the session.
    private static func close(_ session: inout Session, at ms: Int64, event: String, byPerson: Bool = false) {
        // A turn held for a block was over: the block ends with the process.
        if let held = session.heldTurn, !held.background { endTurn(&session, held: held) }
        guard !byPerson, !session.session.isEmpty, case .yourTurn = session.state else {
            set(&session, .ended(atMs: ms), at: ms, event: event)
            return
        }
        session.closed = true
        session.closedPid = event.isEmpty ? 0 : session.pid
        session.pid = 0
        session.pidSinceMs = 0
    }

    /// A subagent's own block is over: answered, restoring where the
    /// session was when it was raised.
    private static func answerOwned(_ owned: Block?, _ speaker: Speaker, record: AttentionRecord, in session: inout Session) {
        guard let owned else {
            if case .sub(let id) = speaker {
                session.waiting.removeAll { $0.block.sub == id && record.ms >= $0.block.sinceMs }
            }
            return
        }
        guard record.ms >= owned.sinceMs else { return }
        answer(&session, at: record.ms, event: record.event, restoring: true)
    }

    /// A step that answers a block waiting behind the current one.
    private static func dropWaiting(answeredBy record: AttentionRecord, in session: inout Session) {
        guard !session.waiting.isEmpty else { return }
        session.waiting.removeAll { record.ms > $0.block.sinceMs && answers(record, $0.block) }
    }

    /// The main agent's work: a step finished (`tool`) or work goes on
    /// (`status`).
    private static func mainActivity(_ record: AttentionRecord, new: Bool, in session: inout Session) {
        let kind = record.kind
        let ms = record.ms
        let event = record.event
        // A `status` that names no tool — a retry, a recoverable error, a
        // compaction — says work goes on: it keeps a live turn from reading
        // stalled, and never starts one. After the turn ended (or before any
        // was seen) it is heard and moves nothing.
        if kind == .status, !new, record.tool.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !isLive(session.state) {
            return
        }
        // A tool said to start no later than the session's end runs nothing
        // now.
        if kind == .status, endedBefore(session, ms) { return }
        session.activityMs = max(session.activityMs, ms)
        session.toolMs = max(session.toolMs, ms)
        progress(record, at: ms, into: &session)
        if record.meta.denied { session.turnDenied += 1 }
        // Its turn ended with handed-off work still running (`bg`), or it is
        // at work itself again.
        session.background = kind == .status && record.meta.background
        // A reply that names no tool (Cursor's `afterAgentResponse`): its
        // words are the turn's last words so far — a turn line that carries
        // none keeps them.
        if kind == .tool, record.tool.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let words = TurnWords.clean(record.message)
            if !words.isEmpty { session.lastWords = words }
        }
        // Work goes on — unless it is older than the state it would end, or
        // a different tool than the one a block is about.
        guard ms > session.stateSinceMs || new else { return }
        switch session.state {
        case .working:
            break
        case .blocked(let block):
            if answers(record, block) {
                answer(&session, at: ms, event: event)
            } else if session.background, block.sub.isEmpty {
                // The main agent ended its turn, so its own ask is over (a
                // refusal sends no event) — inside the grace it is held, as
                // any turn is.
                let handedOff = HeldTurn(ms: ms, front: false, event: event, background: true)
                if ms - block.sinceMs < stopGraceMs {
                    session.heldTurn = handedOff
                } else {
                    endTurn(&session, held: handedOff)
                }
            } else {
                dropWaiting(answeredBy: record, in: &session)
            }
        case .dismissedWait:
            // Work resumed after the person ignored a wait — keep this turn's
            // clock intact rather than starting a fresh turn.
            set(&session, .working, at: ms, event: event)
        case .idle, .yourTurn, .ended:
            // A turn whose prompt Pulse did not see starts here; the error
            // of the last one is over, and its count is this line's step
            // alone.
            session.turnStartMs = ms
            session.lastError = ""
            session.failedTurn = false
            let step = kind == .tool ? stepOf(record) : nil
            session.turnSteps = step == nil ? 0 : 1
            session.turnFailedSteps = step?.failed == true ? 1 : 0
            session.turnDenied = record.meta.denied ? 1 : 0
            session.turnFiles = []
            if let step { countFile(step, into: &session) }
            set(&session, .working, at: ms, event: event)
        }
    }

    /// The applied line's session goes back in the book. Returns whether
    /// anything but the timeline changed.
    private mutating func land(_ session: Session, before: Session?) -> Bool {
        sessions[session.key] = session
        guard var unheard = before else { return true }
        unheard.timeline = session.timeline
        return unheard != session
    }

    /// An `ignored` line: no state. When it names a session the book holds
    /// it goes on that session's timeline — never one it would make.
    private mutating func hearIgnored(_ record: AttentionRecord) {
        let spelled = record.session.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = SessionKey(record.agent, spelled, cwd: record.cwd)
        guard var session = sessions[key] else { return }
        Self.hear(&session, Heard(ms: record.ms, event: record.event, effect: .skipped(reason: record.message)))
        sessions[key] = session
    }

    /// A turn is going on: working, or blocked on the person.
    private static func isLive(_ state: State) -> Bool {
        switch state {
        case .working, .blocked: return true
        case .dismissedWait, .idle, .yourTurn, .ended: return false
        }
    }

    /// The session has ended, and a line stamped `ms` is from no later than
    /// its end.
    private static func endedBefore(_ session: Session, _ ms: Int64) -> Bool {
        session.isEnded && ms <= session.stateSinceMs
    }

    /// The person stopped the run (`stopped`): at its prompt, nothing owed,
    /// no held turn. A stop stamped before the block or turn it would end
    /// is about an earlier one.
    private static func stop(_ session: inout Session, at ms: Int64, event: String) {
        switch session.state {
        case .blocked, .yourTurn:
            guard ms >= session.stateSinceMs else { return }
            set(&session, .idle, at: ms, event: event)
            session.stopped = true
        case .working, .dismissedWait:
            set(&session, .idle, at: ms, event: event)
            session.stopped = true
        case .idle, .ended:
            break
        }
    }

    /// A session an event names for the first time — unless the event says
    /// nothing is going on (a `done` or an `end` for a session never seen).
    private func introduce(key: SessionKey, session: String, kind: AttentionKind, ms: Int64) -> Session? {
        switch kind {
        case .done, .dismiss, .end, .ignored, .title:
            return nil
        case .turn, .failed, .idle, .tool, .status, .stopped:
            // With no identity there is no session to belong to.
            if session.isEmpty { return nil }
        case .start, .working, .permission, .question, .waiting:
            break
        }
        return Session(key: key, session: session, stateSinceMs: ms, startedMs: ms)
    }

    private func note(_ record: AttentionRecord, ms: Int64, into session: inout Session) {
        // The row's folder is where the conversation is: set by its first
        // line, moved only by the person's own start or prompt — a tool that
        // `cd`s elsewhere mid-turn does not move the project.
        let cwd = ContentSanitizer.redact(record.cwd)
        let main = record.sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !cwd.isEmpty, session.cwd.isEmpty || (main && (record.kind == .start || record.kind == .working)) {
            session.cwd = cwd
        }
        if !record.meta.branch.isEmpty, cwd.isEmpty || cwd == session.cwd {
            session.branch = LineMeta.clean(ContentSanitizer.redact(record.meta.branch), limit: LineMeta.branchLimit)
        }
        // Only the main agent's line moves the pid: a subagent may run in
        // a process of its own.
        if record.pid > 1, record.pid != session.pid, main || session.pid <= 1 {
            session.pid = record.pid
            session.pidSinceMs = ms
            session.closed = false
            session.closedPid = 0
        } else if record.pid > 1, ms < session.pidSinceMs {
            session.pidSinceMs = ms
        }
        if !record.landing.isEmpty { session.landing = record.landing }
        if session.startedMs == 0 || ms < session.startedMs { session.startedMs = ms }
        if ms >= session.lastEventMs { session.lastEvent = record.event }
        session.lastEventMs = max(session.lastEventMs, ms)
        remember(record.meta, of: record, at: ms, into: &session)
    }

    /// The facts a line carried (`meta`), kept as the session's latest: the
    /// main agent's plan progress, why it started and why it ended, each
    /// subagent's type, the files a batch changed. A subagent's plan, start
    /// or end is not the session's.
    private func remember(_ meta: LineMeta, of record: AttentionRecord, at ms: Int64, into session: inout Session) {
        let speaker = String(record.sub.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        if speaker.isEmpty {
            if let plan = meta.plan, ms >= (session.plan?.ms ?? .min) {
                session.plan = PlanProgress(done: plan.done, total: plan.total, now: meta.planNow, ms: ms)
            }
            if let mark = meta.task {
                Self.mark(mark, subject: TitleHeuristics.firstLine(record.message, limit: LineMeta.planNowLimit), at: ms, in: &session)
            }
            if record.kind == .start, !meta.src.isEmpty { session.startSource = meta.src }
            if record.kind == .end, !meta.why.isEmpty { session.endReason = meta.why }
        } else if !meta.agentType.isEmpty {
            session.subagentTypes.removeAll { $0.sub == speaker }
            session.subagentTypes.append(SubagentType(sub: speaker, type: meta.agentType))
            if session.subagentTypes.count > Self.maxSubagentTypes {
                session.subagentTypes.removeFirst(session.subagentTypes.count - Self.maxSubagentTypes)
            }
        }
        if !meta.files.isEmpty { session.changedFiles = meta.files }
    }

    /// One item of the agent's task list moved: the list is told one call at
    /// a time, so the plan is counted here. An update that names no subject
    /// keeps the item's.
    private static func mark(_ mark: LineMeta.TaskMark, subject: String, at ms: Int64, in session: inout Session) {
        let index = session.tasks.firstIndex { $0.id == mark.id }
        if mark.status == .deleted {
            if let index { session.tasks.remove(at: index) }
        } else if let index {
            if let status = mark.status { session.tasks[index].status = status }
            if !subject.isEmpty { session.tasks[index].subject = subject }
        } else if session.tasks.count < maxTasks {
            session.tasks.append(TaskItem(id: mark.id, subject: subject, status: mark.status ?? .pending))
        }
        guard !session.tasks.isEmpty else {
            session.plan = nil
            return
        }
        session.plan = PlanProgress(
            done: session.tasks.filter { $0.status == .completed }.count,
            total: session.tasks.count,
            now: session.tasks.first { $0.status == .inProgress }?.subject ?? "",
            ms: ms
        )
    }

    /// A prompt: a new turn. Its text is the latest prompt, and the title
    /// when the session has none yet and it says something. The error of
    /// the last turn is over.
    private static func prompt(_ record: AttentionRecord, at ms: Int64, into session: inout Session) {
        session.turnStartMs = ms
        session.lastError = ""
        session.failedTurn = false
        session.turnSteps = 0
        session.turnFailedSteps = 0
        session.turnDenied = 0
        session.turnFiles = []
        session.background = false
        session.runningSteps = []
        session.changedFiles = []
        // What was finished before this turn is not this turn's progress.
        session.tasks.removeAll { $0.status == .completed }
        let text = TitleHeuristics.promptTitle(record.message)
        guard !text.isEmpty else { return }
        session.lastPrompt = text
        if session.title.isEmpty, TitleHeuristics.isMeaningful(text) {
            session.title = text
        }
    }

    /// A `tool` line that names its tool is a step, and finishes one tool
    /// its speaker said was running — the same tool on the same target,
    /// else the oldest of the same tool; one that names no tool finishes
    /// every tool its speaker said was running. A `status` line that names
    /// a tool says it runs now, beside any other (parallel tools).
    private static func progress(_ record: AttentionRecord, at ms: Int64, into session: inout Session) {
        let step = stepOf(record)
        if record.kind == .status {
            if let step {
                session.runningSteps.append(step)
                if session.runningSteps.count > maxRunning {
                    session.runningSteps.removeFirst(session.runningSteps.count - maxRunning)
                }
            }
            return
        }
        let speaker = String(record.sub.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        if let step {
            let same = session.runningSteps.indices.filter { index in
                session.runningSteps[index].sub == speaker
                    && session.runningSteps[index].tool.caseInsensitiveCompare(step.tool) == .orderedSame
            }
            if let index = same.first(where: { session.runningSteps[$0].target == step.target }) ?? same.first {
                session.runningSteps.remove(at: index)
            }
        } else {
            session.runningSteps.removeAll { $0.sub == speaker }
        }
        guard let step else { return }
        session.turnSteps += 1
        if step.failed { session.turnFailedSteps += 1 }
        // A batch names its files; its step's target is only a label for them
        // ("a.swift (+1)"), never one more file.
        if record.meta.files.isEmpty { countFile(step, into: &session) }
        for file in record.meta.files { countFile(file, into: &session) }
        session.lastStep = step
    }

    /// A file an edit step changed, counted once a turn.
    private static func countFile(_ step: Step, into session: inout Session) {
        guard step.category == .edit, !step.failed else { return }
        countFile(step.target, into: &session)
    }

    private static func countFile(_ file: String, into session: inout Session) {
        guard !file.isEmpty, session.turnFiles.count < maxTurnFiles, !session.turnFiles.contains(file) else { return }
        session.turnFiles.append(file)
    }

    /// The step a `tool` (or `status`) line names; nil when it names no tool.
    static func stepOf(_ record: AttentionRecord) -> Step? {
        let tool = record.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tool.isEmpty else { return nil }
        var target = TitleHeuristics.firstLine(record.message, limit: stepTargetLimit)
        if target.caseInsensitiveCompare(tool) == .orderedSame { target = "" }
        let failed = record.kind == .tool && record.failed
        return Step(
            tool: String(tool.prefix(64)),
            target: target,
            ms: record.ms,
            failed: failed,
            tookMs: record.kind == .tool ? max(0, record.tookMs) : 0,
            sub: String(record.sub.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            category: record.category,
            error: failed ? record.meta.err : ""
        )
    }

    /// A blocked event. A re-raise of the same kind inside the grace is the
    /// same block said again (Claude's `PermissionRequest`, then its
    /// `Notification` about six seconds later): it keeps the earlier clock,
    /// and the more specific of the two asks (`askSpecificity`) — the
    /// earlier one on a tie — with its tool. A later raise with no words
    /// keeps the earlier ones'. The same block said again after a dismissal
    /// in Pulse cleared it (a `dismiss` between the two) is not raised
    /// again: same kind, inside the grace of the first raise, no work since
    /// the clear, and words that say nothing new (the same ask, or only a
    /// generic "needs your permission"). A re-raise that names no subagent
    /// right after a subagent's ask of the same kind (Claude's main UI
    /// `Notification` after the subagent's `PermissionRequest`) is that ask
    /// said again: it stays the subagent's, on its clock. A block raised
    /// while no turn was live remembers where the session was
    /// (`Session.interrupted`).
    private static func raise(_ kind: AttentionKind, record: AttentionRecord, at ms: Int64, new: Bool, in session: inout Session) {
        var block = Block(
            kind: kind,
            ask: ContentSanitizer.redact(record.message),
            sinceMs: ms,
            inFront: record.front == true,
            sub: String(record.sub.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        )
        let named = record.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        block.tool = named.isEmpty ? blockedTool(block.ask) : named
        if let cleared = session.clearedBlock, cleared.kind == kind,
           abs(ms - cleared.sinceMs) < Self.stopGraceMs,
           session.activityMs <= cleared.clearedMs,
           block.ask == cleared.ask || askSpecificity(block.ask, tool: block.tool) <= 1 {
            return
        }
        var held: HeldTurn?
        // The event that raised the block: a re-raise of the same block
        // keeps the first one's, as it keeps its clock.
        var cause = record.event
        // Where a block raised outside a turn interrupted the session; a
        // block raised over a block keeps the first one's. A session met
        // only now, by its block, interrupted nothing Pulse saw.
        var interrupted: Interrupted?
        switch session.state {
        case .blocked:
            interrupted = session.interrupted
        case .idle, .yourTurn:
            if !new {
                interrupted = Interrupted(state: session.state, sinceMs: session.stateSinceMs, event: session.stateEvent, stopped: session.stopped)
            }
        case .working, .dismissedWait, .ended:
            interrupted = nil
        }
        if case .blocked(let open) = session.state {
            if open.kind == kind, open.sub == block.sub || block.sub.isEmpty, abs(ms - open.sinceMs) < Self.stopGraceMs {
                cause = session.stateEvent
                block.sub = open.sub
                if askSpecificity(block.ask, tool: block.tool) <= askSpecificity(open.ask, tool: open.tool) {
                    block.ask = open.ask
                    if !open.tool.isEmpty { block.tool = open.tool }
                } else if block.tool.isEmpty {
                    block.tool = open.tool
                }
                block.sinceMs = min(open.sinceMs, ms)
                block.inFront = open.inFront
            } else if open.sub != block.sub {
                // Another speaker's ask is still open: it waits behind this
                // one. (This speaker's own earlier one is replaced.)
                session.waiting.removeAll { $0.block.sub == block.sub || $0.block.sub == open.sub }
                session.waiting.append(WaitingBlock(block: open, event: session.stateEvent))
                if session.waiting.count > maxWaiting { session.waiting.removeFirst(session.waiting.count - maxWaiting) }
            } else if block.ask.isEmpty {
                block.ask = open.ask
                block.tool = open.tool
            }
            // A held turn outlives a raise stamped before it (the lines came
            // out of order); a raise after it is a new block.
            if let turn = session.heldTurn, turn.ms >= ms { held = turn }
        }
        Self.set(&session, .blocked(block), at: block.sinceMs, event: cause)
        session.heldTurn = held
        session.interrupted = interrupted
    }

    /// The tool a raise names, when its words are the receiver's tool
    /// descriptor (`Tool` or `Tool: target`) — `AttentionProtocol.blockedTool`.
    package static func blockedTool(_ ask: String) -> String {
        AttentionProtocol.blockedTool(ask)
    }

    /// How much an ask says: 0 nothing; 1 only which tool, or a vendor's
    /// generic "needs your permission / input" line; 2 what is actually
    /// asked (a command, a path, a question).
    package static func askSpecificity(_ ask: String, tool: String) -> Int {
        let text = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return 0 }
        if !tool.isEmpty, text.caseInsensitiveCompare(tool) == .orderedSame { return 1 }
        if blockedTool(text) == text { return 1 }
        let lower = text.lowercased()
        let generic = ["needs your permission", "needs your input", "needs your attention", "waiting for your input"]
        if generic.contains(where: { lower.contains($0) }) { return 1 }
        return 2
    }

    /// A new state from `ms`, put there by the vendor event `event` ("" for
    /// a process exit). A held turn belongs to the block it waits on and
    /// goes with it.
    private static func set(_ session: inout Session, _ state: State, at ms: Int64, event: String) {
        session.state = state
        session.stateSinceMs = ms
        session.stateEvent = event
        // Only `stop` says the person stopped it, right after this.
        session.stopped = false
        // Whatever moves it says it is not over (`close` says it is, after).
        session.closed = false
        session.closedPid = 0
        switch state {
        case .blocked: return
        case .working: break
        case .dismissedWait, .idle, .yourTurn, .ended:
            // The turn is over (or set aside): nothing runs now.
            session.runningSteps = []
        }
        session.heldTurn = nil
        session.interrupted = nil
        session.waiting = []
    }

    /// The current block is over and another speaker's is still open: that
    /// one is the block again, on its own clock and event. False when none
    /// waits, or a held turn ends them all.
    private static func surfaceWaiting(_ session: inout Session) -> Bool {
        guard session.heldTurn == nil, let next = session.waiting.popLast() else { return false }
        set(&session, .blocked(next.block), at: next.block.sinceMs, event: next.event)
        return true
    }

    /// A turn event: held while a block is inside its grace, else the turn
    /// is over.
    private static func turn(_ session: inout Session, at ms: Int64, front: Bool, event: String) {
        if case .blocked(let block) = session.state, ms - block.sinceMs < stopGraceMs {
            // Held, not dropped: the later of two held turns is the one.
            if (session.heldTurn?.ms ?? .min) <= ms {
                session.heldTurn = HeldTurn(ms: ms, front: front, event: event)
            }
            return
        }
        endTurn(&session, at: ms, front: front, event: event)
    }

    /// The turn is over: your turn, or nothing owed when the person watched
    /// it finish.
    private static func endTurn(_ session: inout Session, at ms: Int64, front: Bool, event: String) {
        set(&session, front ? .idle : .yourTurn(sinceMs: ms), at: ms, event: event)
    }

    /// A held turn lands.
    private static func endTurn(_ session: inout Session, held: HeldTurn) {
        if held.background {
            // Not over: the work it handed off goes on.
            session.heldTurn = nil
            if !surfaceWaiting(&session) { set(&session, .working, at: held.ms, event: held.event) }
            return
        }
        endTurn(&session, at: held.ms, front: held.front, event: held.event)
    }

    /// Work goes on (a prompt, a tool, a `done` for a block). A turn held
    /// for the block that ended no earlier than this still ends it. A
    /// subagent's own answer (`restoring`) to a block raised while no turn
    /// was live puts the session back where it was: its work is not a turn.
    private static func answer(_ session: inout Session, at ms: Int64, event: String, restoring: Bool = false, prompted: Bool = false) {
        let held = session.heldTurn
        // A prompt is the person at the keyboard: it answers every ask.
        if !prompted, surfaceWaiting(&session) { return }
        if restoring, held == nil, let back = session.interrupted {
            restore(&session, back)
            return
        }
        Self.set(&session, .working, at: ms, event: event)
        if let held, held.ms >= ms { endTurn(&session, held: held) }
    }

    /// A block raised while no turn was live is over: the session is back
    /// in the state it interrupted, on that state's own clock and event.
    private static func restore(_ session: inout Session, _ back: Interrupted) {
        set(&session, back.state, at: back.sinceMs, event: back.event)
        session.stopped = back.stopped
    }

    /// Apply a held turn once `nowMs` is past its block's grace. Returns
    /// whether it did.
    @discardableResult
    package static func settleHeldTurn(_ session: inout Session, nowMs: Int64) -> Bool {
        guard let held = session.heldTurn, case .blocked(let block) = session.state,
              nowMs - block.sinceMs >= stopGraceMs
        else { return false }
        endTurn(&session, held: held)
        return true
    }

    /// Every held turn whose grace has passed — the tick's share of the
    /// rule, so a turn after a denied prompt lands even when nothing else
    /// happens. Returns whether anything changed.
    @discardableResult
    package mutating func settleHeldTurns(nowMs: Int64) -> Bool {
        var changed = false
        for key in sessions.keys.sorted() {
            guard var session = sessions[key], Self.settleHeldTurn(&session, nowMs: nowMs) else { continue }
            sessions[key] = session
            changed = true
        }
        return changed
    }

    /// `done`: a block is answered (work goes on — or, when a turn was held
    /// for it, the turn is over), a turn is seen (the session is at its
    /// prompt). Anything else is left as it is. A `done` stamped before the
    /// state began is about an earlier one (a dismissal written while a new
    /// ask was being raised) and changes nothing. A look at a result
    /// (`pulse.seen`) never answers a block raised since.
    private static func clear(_ session: inout Session, at ms: Int64, dismissal: Bool, event: String) -> Bool {
        if case .blocked = session.state, ms < session.stateSinceMs || event == AttentionRecord.seenEvent { return false }
        if case .yourTurn = session.state, ms < session.stateSinceMs { return false }
        switch session.state {
        case .blocked(let block):
            // Only Pulse's own dismissal is echoed by the vendor (Claude's
            // `Notification` after the `PermissionRequest` the person
            // dismissed). After the vendor's own "resolved" the same ask
            // again is a new ask, and is raised.
            session.clearedBlock = dismissal
                ? ClearedBlock(kind: block.kind, ask: block.ask, sinceMs: block.sinceMs, clearedMs: ms)
                : nil
            if surfaceWaiting(&session) { return true }
            if let held = session.heldTurn {
                endTurn(&session, held: held)
            } else if let back = session.interrupted {
                // Raised while no turn was live: back where it was.
                restore(&session, back)
            } else if dismissal {
                // Pulse's own ignore never fakes green "Running": the vendor's
                // prompt may still be waiting in its terminal.
                Self.set(&session, .dismissedWait(sinceMs: ms), at: ms, event: event)
            } else {
                Self.set(&session, .working, at: ms, event: event)
            }
            return true
        case .yourTurn:
            // Seen, and its process is gone: nothing keeps it.
            Self.set(&session, session.closed ? .ended(atMs: ms) : .idle, at: ms, event: event)
            return true
        case .dismissedWait, .idle, .working, .ended:
            return false
        }
    }

    /// An empty resolution, for one session-less session: cleared, heard.
    private mutating func resolve(_ key: SessionKey, record: AttentionRecord) -> Bool {
        let ms = record.ms
        guard var session = sessions[key],
              Self.clear(&session, at: ms, dismissal: record.kind == .dismiss, event: record.event)
        else { return false }
        if ms >= session.lastEventMs { session.lastEvent = record.event }
        session.lastEventMs = max(session.lastEventMs, ms)
        let effect: Effect = record.kind == .done ? .resolved
            : record.event == AttentionRecord.seenEvent ? .seen : .dismissed
        Self.hear(&session, Heard(ms: ms, event: record.event, effect: effect))
        sessions[key] = session
        return true
    }

    /// Whether an activity line answers a block: a `tool` line of the
    /// block's own speaker (the main agent's for the main agent's block, the
    /// subagent's for its own) does unless both name a tool and the names
    /// differ (a parallel tool finishing is not the answer); a `status`
    /// line never does (work going on — a retry, a recoverable error — is
    /// not the person answering), and no step does for an agent whose
    /// module sends every reply (`AgentSpec.stepsAnswerBlocks`).
    package static func answers(_ record: AttentionRecord, _ block: Block) -> Bool {
        guard record.kind == .tool, record.agent.stepsAnswerBlocks else { return false }
        guard String(record.sub.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) == block.sub else { return false }
        let tool = record.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        if tool.isEmpty || block.tool.isEmpty { return true }
        return tool.caseInsensitiveCompare(block.tool) == .orderedSame
    }

    // MARK: - Processes

    /// The process `pid` exited: every live session it ran has ended.
    @discardableResult
    package mutating func processExited(pid: Int32, atMs: Int64) -> Bool {
        guard pid > 0 else { return false }
        var changed = false
        for (key, session) in sessions where session.closedPid == pid { sessions[key]?.closedPid = 0 }
        for (key, session) in sessions where session.pid == pid && !session.isEnded {
            var copy = session
            Self.close(&copy, at: max(atMs, session.lastEventMs), event: "")
            sessions[key] = copy
            changed = true
        }
        return changed
    }

    /// Ends every live session whose process is gone — found at a launch or
    /// a scan, not seen exiting, so it ended when it was last heard from.
    @discardableResult
    package mutating func endSessions(whosePidIsDead isAlive: (Int32) -> Bool) -> Bool {
        endSessions(whoseProcessIsGone: { !isAlive($0.pid) })
    }

    /// Ends every live session with a pid for which `gone` says its process
    /// is not there any more — dead, or the pid now belongs to a
    /// different process (`AgentProcesses.stillRuns`).
    @discardableResult
    package mutating func endSessions(whoseProcessIsGone gone: (Session) -> Bool) -> Bool {
        var changed = false
        for (key, session) in sessions where session.pid > 0 && !session.isEnded && gone(session) {
            var copy = session
            Self.close(&copy, at: session.lastEventMs, event: "")
            sessions[key] = copy
            changed = true
        }
        return changed
    }

    /// The pids of live sessions — what the exit watch follows.
    package var livePids: Set<Int32> {
        Set(sessions.values.filter { $0.pid > 0 && !$0.isEnded }.map(\.pid))
    }

    // MARK: - Facts

    /// What a session said lately, read at render time — never part of the
    /// projection, so a burst of tool lines moves no row. Empty for a key
    /// the book does not hold (a process-only row).
    package func facts(for key: SessionKey) -> SessionFacts {
        sessions[key]?.facts ?? SessionFacts()
    }

    // MARK: - Bounds

    /// Drops sessions quiet for longer than `retentionMs` (unless their
    /// process lives), and keeps at most
    /// `maxSessions` (ended ones go first, then the quietest).
    @discardableResult
    package mutating func prune(nowMs: Int64) -> Bool {
        let before = sessions
        let beforeCallers = callers
        // A session of a one-session agent whose process is known and lives
        // is kept however quiet it is: its exit ends it. (A process that
        // runs many sessions would keep every one of them forever.) Dropping it would leave its process
        // unclaimed — the same terminal back as a process-only row.
        sessions = sessions.filter { _, session in
            nowMs - session.lastEventMs <= Self.retentionMs
                || (session.pid > 1 && !session.isEnded && session.agent.spec.singleSessionPerProcess)
        }
        if sessions.count > Self.maxSessions {
            let keep = sessions.values
                .sorted { a, b in
                    if a.isEnded != b.isEnded { return !a.isEnded }
                    if a.lastEventMs != b.lastEventMs { return a.lastEventMs > b.lastEventMs }
                    return a.key > b.key
                }
                .prefix(Self.maxSessions)
                .map(\.key)
            let kept = Set(keep)
            sessions = sessions.filter { kept.contains($0.key) }
        }
        // A subagent whose caller is gone goes with it.
        callers = callers.filter { sessions[SessionKey($0.key.agent, $0.value)] != nil }
        return sessions != before || callers != beforeCallers
    }
}
