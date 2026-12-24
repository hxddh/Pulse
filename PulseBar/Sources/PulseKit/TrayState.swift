import Foundation

/// The tray, as one pure value: the session book and the process table in;
/// every row, the lamp, the menu-bar title, the counts and the Waiting edges
/// out.
///
/// `SessionBook` holds what the events said. `project` turns it into rows
/// (`sessionRows`: one per session worth showing, plus a process-only row for
/// each agent process no session has claimed) and then into the tray
/// (`assemble`: sort, lamp, title, counts, edges). It never reads a clock, a
/// file or a setting — the `Context` carries all of them — so the same world
/// always projects the same value, and plain equality says "nothing moved":
/// a row carries its status, never a step or a clock that moves with every
/// tool line (those are `SessionFacts`, read at render time).
///
/// Time rules, said by the row's why (`TrayRowModel.why`):
///
/// - a session whose pid is known stays in its state while the process
///   lives (an exit ends it); with no pid, a session quiet for `idleBoundMs`
///   is shown as recent — Pulse cannot tell it is still there;
/// - a working session that has said nothing for `silentBoundMs` is recent
///   even while its process lives (an interrupted turn sends no Stop —
///   it is stalled for a while, never orange for ever); only an agent that
///   reports each tool's start and end can be stalled
///   (`AgentID.silenceCanStall`) — any other states facts only;
/// - a turn is owed for `idleBoundMs`, then it is recent;
/// - an ended session is not listed: it leaves the moment it ends;
/// - one row per conversation: of an agent that runs one session per
///   process, only the newest session on a live pid is listed (unless an
///   older one still waits), and one at its prompt stays while its process
///   lives;
/// - any other recent session (at its prompt in a process that runs many,
///   with no known process, or past a bound) stays listed for
///   `recentWindowMs` after its last event, then it leaves the list: one
///   Cursor or OpenCode process runs many sessions all day.
package struct TrayState: Equatable {
    package static let idleBoundMs: Int64 = 30 * 60 * 1000
    package static let recentWindowMs: Int64 = 15 * 60 * 1000
    /// A result stays until it is looked at, continued or its session ends —
    /// or, when none of that is heard, for this long: the book's own bound.
    package static let resultBoundMs: Int64 = SessionBook.retentionMs
    /// A working session with no event for this long is recent, whatever
    /// its process: past the stall, Pulse has no word from it at all.
    package static let silentBoundMs: Int64 = 2 * 60 * 60 * 1000
    /// A raise closer than this to the previous one on the same row is the
    /// same ask said twice — Claude raises one approval as both a
    /// `PermissionRequest` and a `Notification`, in an order that is not
    /// ours — unless the session did something in between.
    package static let reraiseSlackMs: Int64 = SessionBook.sameAskMs

    /// Outside-world facts, captured once per projection.
    package struct Context {
        package var nowMs: Int64
        package var lang: ResolvedLanguage = .en
        /// Seconds of silence that make a working session stalled; 0 off.
        package var stalledSeconds: Double = AgentRow.stalledSeconds
        /// The previous projection's open waits (`waitingSince`): a row not
        /// in it, or one whose wait is a new raise, is a Waiting edge.
        package var previousWaits: [SessionKey: Int64] = [:]
        /// Remaining quiet-mode snooze label when active (reflected in menu-bar tooltip).
        package var quietRemaining: String? = nil

        package init(
            nowMs: Int64,
            lang: ResolvedLanguage = .en,
            stalledSeconds: Double = AgentRow.stalledSeconds,
            previousWaits: [SessionKey: Int64] = [:],
            quietRemaining: String? = nil
        ) {
            self.nowMs = nowMs
            self.lang = lang
            self.stalledSeconds = stalledSeconds
            self.previousWaits = previousWaits
            self.quietRemaining = quietRemaining
        }
    }

    /// Every row, in the tray's order: the tray lists every session and
    /// scrolls.
    package var rows: [AgentRow] = []
    /// The lamp, the menu-bar title and tooltip, the counts.
    package var snapshot = PulseSnapshot()
    /// The tick's tier.
    package var activity: ProbeSchedule.Activity = .empty
    /// When each open wait was raised, by row — the next projection's
    /// `previousWaits`.
    package var waitingSince: [SessionKey: Int64] = [:]
    /// Rows that became blocked since the previous projection — reported,
    /// not acted on: `WaitNotifier` owns notification policy.
    package var newlyBlocked: [AgentRow] = []

    /// The book and the processes, as the tray.
    package static func project(
        book: SessionBook,
        processes: [AgentProcesses.Hit],
        context: Context
    ) -> TrayState {
        let rows = sessionRows(book: book, processes: processes, context: context)
        return assemble(
            rows: rows,
            context: context,
            activityMs: book.sessions.mapValues(\.activityMs)
        )
    }

    // MARK: - Rows

    /// One row per session worth showing, then one per agent process no
    /// session has claimed. Unsorted.
    package static func sessionRows(
        book: SessionBook,
        processes: [AgentProcesses.Hit],
        context: Context
    ) -> [AgentRow] {
        let nowMs = context.nowMs
        var out: [AgentRow] = []
        var claimed: [AgentID: [SessionBook.Session]] = [:]
        let byPid = Dictionary(processes.flatMap { hit in hit.family.map { ($0, hit) } }, uniquingKeysWith: { first, _ in first })
        let current = currentOnProcess(book)

        for session in book.sessions.values.sorted(by: { $0.key < $1.key }) {
            // An ended session leaves the tray at once: its process exited,
            // or the agent closed it (`/clear`, `/new`, a resume). One whose
            // result nobody has seen is kept by the book (`closed`).
            guard !session.isEnded else { continue }
            let live = session.pid > 1
            // A live process is claimed by its sessions whether or not they
            // are shown; a session with no process claims only by being
            // shown (a stale one must not hide a new process on a reused
            // terminal or folder).
            if live { claimed[session.agent, default: []].append(session) }
            let status = Self.status(of: session, nowMs: nowMs, stalledSeconds: context.stalledSeconds)
            // Kept for its result alone; past its day it is over.
            if session.closed {
                guard case .yourTurn = status else { continue }
            }

            // One conversation per process: for an agent that runs one
            // session per process, only the newest session on a live pid is
            // shown — an older one there is a conversation the person left
            // (unless it still waits on them).
            if live, let newest = current[ProcessSlot(session)], newest != session.key, !status.isWaiting { continue }

            // The newest session of a live process of a one-session agent
            // stays as long as that process does: one quiet row per open
            // agent. Every other recent row leaves after the window; a
            // silent one's window starts when it went silent.
            if case .recent(let reason) = status {
                // The process's one conversation stays while it lives,
                // whatever its quiet reason (at its prompt, set aside,
                // silent): it is the open agent.
                let open = live && session.agent.spec.singleSessionPerProcess && reason != .quiet
                if !open {
                    guard nowMs - recentSince(session, reason) <= recentWindowMs else { continue }
                }
            }
            // One that is over claims nothing: the agent running in that
            // folder now is another.
            if !live, !session.closed { claimed[session.agent, default: []].append(session) }

            var row = AgentRow(key: session.key, status: status)
            row.session = session.session
            row.cwd = session.cwd
            row.branch = session.branch
            row.pid = session.pid
            row.liveProcess = live
            row.task = session.shownTitle

            // How to reach it: the hook's landing handle first; the process
            // table fills only what the hook did not say.
            var landing = LandingHandle(session.landing)
            let hit = live ? byPid[session.pid] : nil
            if let hit {
                if landing.tty.isEmpty { landing.tty = LandingHandle.normalizeTTY(hit.tty) }
                if landing.term.isEmpty, hit.viaWarp { landing.term = "WarpTerminal" }
            }
            if session.closed { landing = landing.afterExit() }
            row.landing = landing
            let spec = session.agent.spec
            if !landing.attach.isEmpty { row.attachCommand = spec.background?.command(landing.attach) ?? "" }
            row.landingPlan = LandingPlan.make(
                handle: landing, cwd: row.cwd,
                pid: live ? session.pid : 0, hostApp: hit?.hostApp,
                conversation: spec.conversation.flatMap { link in
                    link.url(session: session.session).map { ($0, link.host) }
                }
            )
            out.append(row)
        }

        for hit in processes {
            // Headless runs whose argv was overwritten by `process.title` (e.g.
            // Pi subagents or RPC workers) have no TTY and no host app: never
            // surface them as unclaimed process-only ghost rows.
            if hit.agent.spec.process.requireTTYForProcessOnly, hit.tty.isEmpty, hit.hostApp == nil {
                continue
            }
            let sessions = claimed[hit.agent] ?? []
            let hitTTY = LandingHandle.normalizeTTY(hit.tty)
            let owned = sessions.contains { session in
                (session.pid > 0 && hit.family.contains(session.pid))
                    || (session.pid == 0 && !session.cwd.isEmpty && session.cwd == hit.cwd)
                    || (!hitTTY.isEmpty && LandingHandle(session.landing).tty == hitTTY)
            }
            guard !owned else { continue }
            var row = AgentRow(key: SessionKey.process(hit.agent, pid: hit.pid), status: .processOnly)
            row.cwd = hit.cwd
            row.branch = hit.branch
            row.pid = hit.pid
            row.liveProcess = true
            row.landing = LandingHandle(
                tty: hitTTY,
                term: hit.viaWarp ? "WarpTerminal" : ""
            )
            row.landingPlan = LandingPlan.make(
                handle: row.landing, cwd: row.cwd,
                pid: hit.pid, hostApp: hit.hostApp
            )
            out.append(row)
        }
        return out
    }

    /// When a session became recent: the window runs from there — a
    /// quiet, silent or aged-out session is already past its last event by
    /// a bound when it turns recent.
    private static func recentSince(_ session: SessionBook.Session, _ reason: AgentRow.RecentReason) -> Int64 {
        switch reason {
        case .silent: return session.lastEventMs + silentBoundMs
        case .quiet: return session.lastEventMs + idleBoundMs
        case .atPrompt:
            if case .yourTurn(let since) = session.state { return since + resultBoundMs }
            return session.lastEventMs
        case .ended, .dismissedWait: return session.lastEventMs
        }
    }

    /// An agent and the live process it runs in.
    private struct ProcessSlot: Hashable {
        let agent: AgentID
        let pid: Int32
        init(_ session: SessionBook.Session) {
            agent = session.agent
            pid = session.pid
        }
    }

    /// For each live process of an agent that runs one session per process,
    /// its newest session: the latest start or activity — a dismissal or a
    /// stray notice in an old conversation does not make it current; the
    /// key breaks a tie.
    private static func currentOnProcess(_ book: SessionBook) -> [ProcessSlot: SessionKey] {
        var newest: [ProcessSlot: SessionBook.Session] = [:]
        func rank(_ session: SessionBook.Session) -> Int64 { max(session.startedMs, session.activityMs) }
        for session in book.sessions.values
        where session.pid > 1 && !session.isEnded && session.agent.spec.singleSessionPerProcess {
            let slot = ProcessSlot(session)
            if let other = newest[slot],
               rank(other) > rank(session) || (rank(other) == rank(session) && other.key > session.key) {
                continue
            }
            newest[slot] = session
        }
        return newest.mapValues(\.key)
    }

    /// A session's status at `nowMs`: the book's state, moved by the time
    /// rules and the stall rule.
    package static func status(
        of session: SessionBook.Session,
        nowMs: Int64,
        stalledSeconds: Double = AgentRow.stalledSeconds
    ) -> AgentRow.Status {
        let quiet = nowMs - session.lastEventMs > idleBoundMs
        let unknownPid = session.pid <= 0
        switch session.state {
        case .blocked(let block):
            if unknownPid, quiet { return .recent(.quiet) }
            return .needsYou(block)
        case .dismissedWait:
            if unknownPid, quiet { return .recent(.quiet) }
            return .recent(.dismissedWait)
        case .working:
            if unknownPid, quiet { return .recent(.quiet) }
            if nowMs - session.lastEventMs > silentBoundMs { return .recent(.silent) }
            // Silence is evidence only from an agent whose hook reports
            // each tool's start and its end (`silenceCanStall`): from any
            // other a long tool is silent until it ends, so its row states
            // facts only — never orange. A tool said to be running is
            // silent until it ends.
            let stalled = session.agent.silenceCanStall
                && session.toolMs > 0
                && session.runningSteps.isEmpty
                && AgentRow.stalled(lastActivityMs: session.lastEventMs, nowMs: nowMs, threshold: stalledSeconds)
            return .running(stalled: stalled)
        case .yourTurn(let since):
            if nowMs - since > resultBoundMs { return .recent(.atPrompt) }
            return .yourTurn(sinceMs: since, failed: session.failedTurn)
        case .idle:
            return .recent(.atPrompt)
        case .ended(let at):
            return .recent(.ended(atMs: at))
        }
    }

    // MARK: - The tray

    /// Rows in, the tray out: sorted, the lamp, the title, the counts and
    /// the Waiting edges. `activityMs`: each session's newest activity — a
    /// later raise on a row that was waiting is news when the session moved
    /// in between (`isNewRaise`).
    package static func assemble(
        rows input: [AgentRow],
        context: Context,
        activityMs: [SessionKey: Int64] = [:]
    ) -> TrayState {
        var state = TrayState()
        // Waiting → results → stalled → running → quiet; within Waiting the
        // oldest first (unknown last), within results the newest; a real title, a live process and agent
        // priority break ties; the key makes the order total, so the same
        // world always lists the same way.
        let all = input.sorted { a, b in
            if a.isBlocked != b.isBlocked { return a.isBlocked }
            let wa = a.wait?.sinceMs ?? 0, wb = b.wait?.sinceMs ?? 0
            if a.isBlocked, wa != wb {
                if wa == 0 { return false }
                if wb == 0 { return true }
                return wa < wb
            }
            if a.rank != b.rank { return a.rank < b.rank }
            if let ra = a.turnSinceMs, let rb = b.turnSinceMs, ra != rb { return ra > rb }
            let ta = a.usefulTask != nil, tb = b.usefulTask != nil
            if ta != tb { return ta }
            if a.liveProcess != b.liveProcess { return a.liveProcess }
            let ra = AgentID.priority.firstIndex(of: a.agent) ?? 999
            let rb = AgentID.priority.firstIndex(of: b.agent) ?? 999
            if ra != rb { return ra < rb }
            return a.key < b.key
        }

        state.rows = all
        state.snapshot = snapshot(rows: all, context: context)
        state.activity = activity(rows: all)
        for row in all {
            guard let wait = row.wait, state.waitingSince[row.key] == nil else { continue }
            state.waitingSince[row.key] = wait.sinceMs
        }
        // Edges — a key that was not waiting, or one whose wait is a new
        // raise (a second ask on the same row). Keys never change
        // (`SessionKey`), so nothing has to follow one.
        state.newlyBlocked = all.filter { row in
            guard let wait = row.wait else { return false }
            guard let previous = context.previousWaits[row.key] else { return true }
            return isNewRaise(sinceMs: wait.sinceMs, previousSinceMs: previous, activityMs: activityMs[row.key] ?? 0)
        }
        return state
    }

    /// Whether a wait raised at `sinceMs` is a *new* raise on a row that was
    /// already waiting since `previousSinceMs`: a second permission, a new
    /// question. A later raise counts when the session moved after the old
    /// one (its next tool call is how a second ask begins) or when it is
    /// past the slack.
    package static func isNewRaise(sinceMs: Int64, previousSinceMs: Int64, activityMs: Int64) -> Bool {
        guard sinceMs > 0, previousSinceMs > 0, sinceMs > previousSinceMs else { return false }
        return activityMs > previousSinceMs || sinceMs - previousSinceMs > reraiseSlackMs
    }

    /// The tick's tier. By row state, like the lamp and the header — a
    /// process with no session, or a finished turn, is not work in progress.
    package static func activity(rows: [AgentRow]) -> ProbeSchedule.Activity {
        if rows.contains(where: \.isBlocked) { return .waiting }
        if rows.contains(where: \.isRunning) { return .running }
        return rows.isEmpty ? .empty : .recent
    }

    /// The lamp, the menu-bar title, the tooltip and the counts for a row
    /// list.
    private static func snapshot(
        rows all: [AgentRow],
        context: Context
    ) -> PulseSnapshot {
        let lang = context.lang
        let counts = Counts(rows: all)

        var snap = PulseSnapshot(counts: counts, projected: true)

        // Menu bar title: "2 · 4m" when something is blocked, the number of
        // results when there are several; otherwise the lamp says it all.
        if counts.blocked > 0 {
            snap.title = blockedTitle(all: all, count: counts.blocked, nowMs: context.nowMs, lang: lang)
        } else if counts.yourTurn > 1 {
            snap.title = "\(counts.yourTurn)"
        }

        // The lamp, and one sentence for the tooltip: the rule that set it
        // (`lampSentence`) — the tray names the sessions. VoiceOver says
        // the same for a coloured lamp and the state in a word for a grey
        // one.
        let rule = lampRule(counts: counts)
        snap.lamp = Lamp(rule)
        let baseTooltip = lampSentence(rule, lang: lang)
        if let quiet = context.quietRemaining, !quiet.isEmpty {
            snap.tooltip = "\(baseTooltip) · \(String(format: L10n.t(.quietActiveBadge, lang), quiet))"
        } else {
            snap.tooltip = baseTooltip
        }
        snap.accessibilityLabel = snap.lamp.isGrey ? L10n.t(rule.accessibilityKey, lang) : snap.tooltip
        return snap
    }

    private static func blockedTitle(all: [AgentRow], count blockedCount: Int, nowMs: Int64, lang: ResolvedLanguage) -> String {
        let count = "\(blockedCount)"
        let oldest = all.compactMap { $0.wait?.sinceMs }.filter { $0 > 0 }.min()
        let seconds = oldest.map { Double(nowMs - $0) / 1000 } ?? 0
        let age = L10n.duration(seconds, lang)
        return seconds < 60 ? count : GlanceTitle.fit("\(count) · \(age)", "\(count)·\(age)", count)
    }

    // MARK: - The lamp's rule

    /// The rule that set the menu-bar lamp. The sentence names the rule;
    /// the tray names the sessions.
    package enum LampRule: String, Equatable, Sendable {
        case blocked, failedTurn, yourTurn, stalled, running, processOnly, recent, idle

        /// The state in a word, as VoiceOver says a grey lamp — process
        /// only, idle — and a coloured one.
        package var accessibilityKey: L10n.Key {
            switch self {
            case .blocked: return .needsYou
            case .stalled: return .stalled
            case .running: return .running
            case .yourTurn: return .yourTurn
            case .failedTurn: return .failedTurn
            case .processOnly: return .processOnly
            case .recent, .idle: return .a11yIdle
            }
        }
    }

    /// Red when anything is blocked; blue when a result has not been looked
    /// at (a failed one first); orange only for a stalled session; green for
    /// a running one; grey otherwise — and a grey lamp says the most useful
    /// thing that is true: a live process Pulse can only see from outside
    /// (never orange, never green), then recent sessions.
    package static func lampRule(counts: Counts) -> LampRule {
        if counts.blocked > 0 { return .blocked }
        if counts.failed > 0 { return .failedTurn }
        if counts.yourTurn > 0 { return .yourTurn }
        if counts.stalled > 0 { return .stalled }
        if counts.running > 0 { return .running }
        if counts.processOnly > 0 { return .processOnly }
        if counts.recent > 0 { return .recent }
        return .idle
    }

    /// The one line the tooltip and VoiceOver say — the status item's whole
    /// tooltip.
    package static func lampSentence(_ rule: LampRule, lang: ResolvedLanguage) -> String {
        func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }
        switch rule {
        case .blocked: return t(.lampRuleBlocked)
        case .stalled: return t(.lampRuleStalled)
        case .running: return t(.lampRuleRunning)
        case .processOnly: return t(.lampRuleProcessOnly)
        case .yourTurn: return t(.lampRuleTurn)
        case .failedTurn: return t(.lampRuleFailed)
        case .recent: return t(.lampRuleRecent)
        case .idle: return t(.lampRuleIdle)
        }
    }

    /// Every row counted once, by its state — counted once per projection
    /// (`PulseSnapshot.counts`): the lamp, the menu-bar title, the header
    /// VoiceOver announces and the status item's flash all read it.
    package struct Counts: Equatable {
        package var blocked = 0
        package var running = 0
        package var stalled = 0
        /// Results nobody has looked at, the failed ones among them.
        package var yourTurn = 0
        package var failed = 0
        package var processOnly = 0
        package var recent = 0

        package init(rows: [AgentRow] = []) {
            for row in rows {
                switch row.status {
                case .needsYou: blocked += 1
                case .running(let isStalled): if isStalled { stalled += 1 } else { running += 1 }
                case .yourTurn(_, let isFailed):
                    yourTurn += 1
                    if isFailed { failed += 1 }
                case .processOnly: processOnly += 1
                case .recent: recent += 1
                }
            }
        }
    }
}

/// Menu-bar title budget (EXPERIENCE: ≤ 8 display cells; CJK = 2).
package enum GlanceTitle {
    package static let maxCells = 8

    package static func cells(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (isWide($1) ? 2 : 1) }
    }

    package static func fit(_ candidates: String...) -> String {
        for text in candidates where cells(text) <= maxCells {
            return text
        }
        return candidates.last ?? ""
    }

    private static func isWide(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2329...0x232A, 0x2E80...0xA4CF,
             0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1F64F, 0x1F900...0x1F9FF:
            return true
        default:
            return false
        }
    }
}
