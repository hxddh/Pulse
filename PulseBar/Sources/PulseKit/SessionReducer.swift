import Foundation

// MARK: - Session Record & Reducer State

package struct DismissedWait: Equatable, Hashable, Codable, Sendable {
    package var kind: WaitKind
    package var prompt: String
    package var raisedAtMs: Int64
    package var dismissedAtMs: Int64
}

package struct HeldTurn: Equatable, Hashable, Codable, Sendable {
    package var failed: Bool
    package var endedAtMs: Int64
    package var summary: String
}

package enum PreWaitSnapshot: Equatable, Hashable, Codable, Sendable {
    case ready(TurnOutcome)
    case idle(IdleReason)
    /// The turn the wait interrupted: its steps go on after the answer.
    case working(WorkingState)
}

/// Complete, minimal state for one conversation. Zero dead/write-only fields.
package struct SessionRecord: Equatable, Hashable, Codable, Sendable, Identifiable {
    package var id: SessionKey { key }
    package var key: SessionKey
    package var agent: AgentID
    package var sessionID: String
    package var cwd: String
    package var branch: String?
    package var pid: Int32
    package var pidStartMs: Int64?
    package var landing: LandingHandle
    package var status: SessionStatus
    package var explicitName: String?
    package var firstPrompt: String?
    package var currentPrompt: String?
    package var lastWords: String
    package var lastEventMs: Int64
    package var turnStartMs: Int64?
    package var latestVerification: VerificationSignal?
    package var tasks: [String: String]
    package var waitingQueue: [WaitingPrompt]
    package var dismissedWait: DismissedWait?
    package var heldTurn: HeldTurn?
    package var preWait: PreWaitSnapshot?
    package var closed: Bool
    /// When the last turn ended or was stopped; nil once another began.
    package var settledAtMs: Int64?
    /// What was already changed in the folder as this turn, or the one just finished, began.
    package var startState: DirtyState?
    /// A result nobody has seen, from which work went on: it comes back unless that work ends in one of its own.
    package var unseenResult: TurnOutcome?
    /// Folders this turn's steps named in full, and the ones it moved to: its work may be in another repository.
    package var turnFolders: [String] = []
    /// Typed while the turn ran (Claude), and not taken up by it yet.
    package var queuedPrompt: String?
    /// When set aside by a queued prompt, the live session key this result came from.
    package var setAsideFrom: SessionKey? = nil

    package var originKey: SessionKey { setAsideFrom ?? key }
    package var originSessionID: String {
        if let origin = setAsideFrom, origin.scope == .session { return origin.identifier }
        return sessionID
    }

    package init(
        key: SessionKey,
        agent: AgentID,
        sessionID: String,
        cwd: String = "",
        branch: String? = nil,
        pid: Int32 = 0,
        pidStartMs: Int64? = nil,
        landing: LandingHandle = LandingHandle(),
        status: SessionStatus = .idle(.atPrompt),
        explicitName: String? = nil,
        firstPrompt: String? = nil,
        currentPrompt: String? = nil,
        lastWords: String = "",
        lastEventMs: Int64 = 0,
        turnStartMs: Int64? = nil,
        latestVerification: VerificationSignal? = nil,
        tasks: [String: String] = [:],
        waitingQueue: [WaitingPrompt] = [],
        dismissedWait: DismissedWait? = nil,
        heldTurn: HeldTurn? = nil,
        preWait: PreWaitSnapshot? = nil,
        closed: Bool = false
    ) {
        self.key = key
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.branch = branch
        self.pid = pid
        self.pidStartMs = pidStartMs
        self.landing = landing
        self.status = status
        self.explicitName = explicitName
        self.firstPrompt = firstPrompt
        self.currentPrompt = currentPrompt
        self.lastWords = lastWords
        self.lastEventMs = lastEventMs
        self.turnStartMs = turnStartMs
        self.latestVerification = latestVerification
        self.tasks = tasks
        self.waitingQueue = waitingQueue
        self.dismissedWait = dismissedWait
        self.heldTurn = heldTurn
        self.preWait = preWait
        self.closed = closed
    }

    private enum CodingKeys: String, CodingKey {
        case key, agent, sessionID, cwd, branch, pid, pidStartMs, landing, status,
             explicitName, firstPrompt, currentPrompt, lastWords,
             lastEventMs, turnStartMs, latestVerification, tasks,
             waitingQueue, dismissedWait, heldTurn, preWait, closed, settledAtMs, startState, unseenResult, turnFolders,
             queuedPrompt, setAsideFrom
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(SessionKey.self, forKey: .key)
        agent = try c.decode(AgentID.self, forKey: .agent)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        pid = try c.decodeIfPresent(Int32.self, forKey: .pid) ?? 0
        pidStartMs = try c.decodeIfPresent(Int64.self, forKey: .pidStartMs)
        landing = try c.decodeIfPresent(LandingHandle.self, forKey: .landing) ?? LandingHandle()
        status = try c.decode(SessionStatus.self, forKey: .status)
        explicitName = try c.decodeIfPresent(String.self, forKey: .explicitName)
        firstPrompt = try c.decodeIfPresent(String.self, forKey: .firstPrompt)
        currentPrompt = try c.decodeIfPresent(String.self, forKey: .currentPrompt)
        lastWords = try c.decodeIfPresent(String.self, forKey: .lastWords) ?? ""
        lastEventMs = try c.decodeIfPresent(Int64.self, forKey: .lastEventMs) ?? 0
        turnStartMs = try c.decodeIfPresent(Int64.self, forKey: .turnStartMs)
        latestVerification = try c.decodeIfPresent(VerificationSignal.self, forKey: .latestVerification)
        tasks = try c.decodeIfPresent([String: String].self, forKey: .tasks) ?? [:]
        waitingQueue = try c.decodeIfPresent([WaitingPrompt].self, forKey: .waitingQueue) ?? []
        dismissedWait = try c.decodeIfPresent(DismissedWait.self, forKey: .dismissedWait)
        heldTurn = try c.decodeIfPresent(HeldTurn.self, forKey: .heldTurn)
        preWait = try c.decodeIfPresent(PreWaitSnapshot.self, forKey: .preWait)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        settledAtMs = try c.decodeIfPresent(Int64.self, forKey: .settledAtMs)
        startState = try c.decodeIfPresent(DirtyState.self, forKey: .startState)
        unseenResult = try c.decodeIfPresent(TurnOutcome.self, forKey: .unseenResult)
        turnFolders = try c.decodeIfPresent([String].self, forKey: .turnFolders) ?? []
        queuedPrompt = try c.decodeIfPresent(String.self, forKey: .queuedPrompt)
        setAsideFrom = try c.decodeIfPresent(SessionKey.self, forKey: .setAsideFrom)
    }

    package var displayTitle: String {
        if let name = explicitName, TitleHeuristics.isUsefulTitle(name) {
            return name
        }
        if let prompt = currentPrompt, TitleHeuristics.isUsefulTitle(prompt) {
            return prompt
        }
        if let prompt = firstPrompt, TitleHeuristics.isUsefulTitle(prompt) {
            return prompt
        }
        if let project = TitleHeuristics.projectName(cwd: cwd) {
            return project
        }
        return agent.displayName
    }

    /// The turn a wait interrupted, while it waits or after the wait was dismissed.
    var interruptedWork: WorkingState? {
        if case .working(let work) = preWait { return work }
        return nil
    }

    package var projectName: String? {
        TitleHeuristics.projectName(cwd: cwd)
    }

    package var attachCommand: String? {
        guard let attachID = landing.attachID, !attachID.isEmpty else { return nil }
        return "claude attach \(attachID)"
    }
}

// MARK: - Projection

package struct InboxItem: Equatable, Hashable, Sendable, Identifiable {
    package var id: SessionKey { record.key }
    package var record: SessionRecord
    package var landingPlan: LandingPlan
    package var sharedFolderAgents: [String]

    package init(
        record: SessionRecord,
        landingPlan: LandingPlan,
        sharedFolderAgents: [String] = []
    ) {
        self.record = record
        self.landingPlan = landingPlan
        self.sharedFolderAgents = sharedFolderAgents
    }
}

package struct InboxProjection: Equatable, Sendable {
    package var items: [InboxItem]
    package var lamp: LampState
    package var waitingCount: Int
    package var readyCount: Int
    package var failedCount: Int
    package var workingCount: Int
    package var quietCount: Int
    package var reviewedHistory: [ReviewedTurn]

    package static let empty = InboxProjection(
        items: [],
        lamp: .quiet,
        waitingCount: 0,
        readyCount: 0,
        failedCount: 0,
        workingCount: 0,
        quietCount: 0,
        reviewedHistory: []
    )

    package var activeItems: [InboxItem] {
        items.filter { !$0.record.status.isQuiet }
    }

    package var quietItems: [InboxItem] {
        items.filter { $0.record.status.isQuiet }
    }
}

// MARK: - Pure Reducer (SessionBook)

package struct SessionBook: Equatable, Sendable {
    package static let echoGraceMs: Int64 = 20_000
    /// Read later than this, a turn's own first edits would pass for what was there before.
    package static let startReadMs: Int64 = 5_000
    /// A step's hook and the turn's end run at the same moment, and the step can be written last.
    package static let lateStepMs: Int64 = 1_000
    /// Work that went on from a result nobody has seen: this long without a word, and the result is back.
    package static let resumedSilentMs: Int64 = 2 * 60 * 1000
    /// A prompt this soon after a result was queued, not written by someone who had read it.
    package static let queuedPromptMs: Int64 = 2_000
    package static let historyRetentionMs: Int64 = 14 * 24 * 60 * 60 * 1000
    /// A result nobody has looked at stays as long as one that was reviewed.
    package static let resultRetentionMs: Int64 = historyRetentionMs
    package static let multiSessionIdleMs: Int64 = 15 * 60 * 1000
    package static let pidlessWorkingTimeoutMs: Int64 = 30 * 60 * 1000
    package static let workingSilentIdleMs: Int64 = 2 * 60 * 60 * 1000
    package static let maxReviewedHistory = 80

    package private(set) var sessions: [SessionKey: SessionRecord] = [:]
    /// Maps child session keys (e.g. Droid Task subagents) to their root caller session key.
    package private(set) var subagentCallers: [SessionKey: SessionKey] = [:]
    /// Recently reviewed turns kept in memory (synced with SQLite 14-day durable history).
    package private(set) var reviewedHistory: [ReviewedTurn] = []

    package init(sessions: [SessionRecord] = [], reviewedHistory: [ReviewedTurn] = []) {
        for s in sessions {
            self.sessions[s.key] = s
        }
        self.reviewedHistory = reviewedHistory
    }

    package mutating func load(
        _ records: [SessionRecord],
        subagentCallers: [String: SessionKey] = [:],
        reviewedHistory: [ReviewedTurn]? = nil
    ) {
        sessions.removeAll(keepingCapacity: true)
        for s in records {
            sessions[s.key] = s
        }
        if !subagentCallers.isEmpty {
            self.subagentCallers.removeAll(keepingCapacity: true)
            for (rawKey, root) in subagentCallers {
                if let parsed = parseSessionKeyString(rawKey) {
                    self.subagentCallers[parsed] = root
                }
            }
        }
        if let reviewedHistory {
            self.reviewedHistory = Array(reviewedHistory.prefix(Self.maxReviewedHistory))
        }
    }

    package var serializedSubagentCallers: [String: SessionKey] {
        var out: [String: SessionKey] = [:]
        for (k, v) in subagentCallers {
            out[k.description] = v
        }
        return out
    }

    package var allSessions: [SessionRecord] {
        Array(sessions.values)
    }

    /// Restores pre-action session snapshots (`⌘Z`), taking back only the history entries that action made.
    package mutating func restoreSessions(_ snapshots: [SessionRecord], removingReviewedIDs ids: Set<String> = []) {
        for var snap in snapshots {
            // What Git said after the snapshot was taken went to the history entry.
            if case .ready(var outcome) = snap.status, outcome.diffSummary == nil {
                outcome.diffSummary = reviewedHistory
                    .first { $0.key == snap.key && $0.outcome.endedAtMs == outcome.endedAtMs }?.outcome.diffSummary
                snap.status = .ready(outcome)
            }
            sessions[snap.key] = snap
        }
        reviewedHistory.removeAll { ids.contains($0.id) }
    }

    /// Puts a reviewed turn back among the results to review. Refused (false, nothing changed) while its
    /// session is working, waiting, or holds a newer result nobody has looked at: an old turn never hides those.
    package mutating func restoreReviewedTurn(_ turn: ReviewedTurn) -> Bool {
        if var existing = sessions[turn.key] {
            guard existing.status.isIdle else { return false }
            existing.status = .ready(turn.outcome)
            existing.startState = nil
            existing.lastWords = turn.outcome.summary
            sessions[turn.key] = existing
        } else {
            sessions[turn.key] = SessionRecord(
                key: turn.key,
                agent: turn.agent,
                sessionID: turn.key.scope == .session ? turn.key.identifier : "",
                cwd: turn.cwd,
                branch: turn.branch,
                status: .ready(turn.outcome),
                explicitName: turn.title,
                currentPrompt: turn.outcome.prompt,
                lastWords: turn.outcome.summary,
                lastEventMs: turn.outcome.endedAtMs,
                latestVerification: turn.outcome.verification,
                closed: true
            )
        }
        reviewedHistory.removeAll { $0.id == turn.id }
        return true
    }

    // MARK: - Event Application

    package mutating func apply(_ rawEvent: PulseEvent) {
        guard rawEvent.kind != .ignored, rawEvent.kind != .restore else { return }

        // Resolve subagent-as-session caller mapping (e.g. Droid Task subagents).
        var event = rawEvent
        if let callerID = event.meta.callerSessionID, !callerID.isEmpty, !event.sessionID.isEmpty {
            let childKey = SessionKey(agent: event.agent, sessionID: event.sessionID, cwd: event.cwd)
            let rootKey = resolveRootCaller(SessionKey(agent: event.agent, sessionID: callerID, cwd: event.cwd))
            subagentCallers[childKey] = rootKey
            if let orphan = sessions.removeValue(forKey: childKey), let wait = orphan.waitingQueue.first {
                var root = sessions[rootKey] ?? SessionRecord(
                    key: rootKey,
                    agent: event.agent,
                    sessionID: callerID,
                    cwd: event.cwd,
                    lastEventMs: event.tsMs
                )
                if root.waitingQueue.isEmpty {
                    root.waitingQueue = [wait]
                    root.status = .waiting(wait)
                }
                sessions[rootKey] = root
            }
            event.subagentID = event.sessionID
            event.sessionID = rootKey.identifier
        } else if !event.sessionID.isEmpty {
            let candidate = SessionKey(agent: event.agent, sessionID: event.sessionID, cwd: event.cwd)
            if let mappedRoot = subagentCallers[candidate] {
                let rootKey = resolveRootCaller(mappedRoot)
                event.subagentID = event.subagentID ?? event.sessionID
                event.sessionID = rootKey.identifier
            }
        }

        // Enforce No Fake Waits: agents that cannot report waits never raise a waiting prompt.
        if event.kind.waitKind != nil && !event.agent.reportsWaits {
            return
        }

        let key = event.sessionKey
        let isSubagent = !(event.subagentID?.isEmpty ?? true)

        if event.kind == .archive {
            if var existing = sessions[key], existing.status.isReady {
                _ = markReadySeen(on: &existing, at: event.tsMs)
            }
            sessions.removeValue(forKey: key)
            return
        }

        // Certain events never manufacture a brand-new session out of thin air.
        if sessions[key] == nil {
            switch event.kind {
            case .title, .dismiss, .seen, .done, .end, .stopped, .restore, .archive:
                return
            case .turn, .failed, .idle:
                if event.sessionID.isEmpty { return }
            case .status:
                if event.tool == nil { return }
            default:
                break
            }
        }

        var session = sessions[key] ?? SessionRecord(
            key: key,
            agent: event.agent,
            sessionID: event.sessionID,
            cwd: SessionKey.normalizePath(event.cwd),
            pid: isSubagent ? 0 : event.pid,
            pidStartMs: (!isSubagent && event.pid > 1) ? ProcessMonitor.processStartMs(pid: event.pid) : nil,
            landing: isSubagent ? LandingHandle() : event.landing,
            status: .idle(.atPrompt),
            lastEventMs: event.tsMs
        )

        // Update metadata safely (subagents never hijack PID, cwd, or landing handles).
        if !isSubagent {
            if event.pid > 0 && !session.closed {
                if session.pid != event.pid || session.pidStartMs == nil {
                    session.pid = event.pid
                    session.pidStartMs = ProcessMonitor.processStartMs(pid: event.pid) ?? session.pidStartMs
                }
            }
            if !event.landing.isEmpty {
                session.landing = event.landing.merged(with: session.landing)
            }
            if !event.cwd.isEmpty && (session.cwd.isEmpty || event.kind == .start || event.kind == .working) {
                session.cwd = SessionKey.normalizePath(event.cwd)
            }
        }
        session.lastEventMs = max(session.lastEventMs, event.tsMs)

        if !isSubagent, let name = event.meta.sessionName, TitleHeuristics.isUsefulTitle(name) {
            session.explicitName = name
        }

        // Reopen a closed result if fresh live activity (or a resumed session start) arrives from a running process.
        if session.closed && !isSubagent && event.pid > 0 && (event.kind == .start || event.kind == .working || event.kind == .tool || event.kind.waitKind != nil) {
            session.closed = false
            session.pid = event.pid
            session.pidStartMs = ProcessMonitor.processStartMs(pid: event.pid)
        }

        if !isSubagent { beginQueuedTurn(on: &session, for: event) }

        // Apply state transition.
        switch event.kind {
        case .start:
            if !isSubagent {
                if TitleHeuristics.isUsefulTitle(event.message) {
                    session.explicitName = ContentSanitizer.flatten(event.message, maxChars: 80)
                }
                if session.landing.attachID == nil {
                    keepResult(on: &session)
                    if !session.status.isWorking && !session.status.isReady {
                        session.status = .idle(.atPrompt)
                        session.waitingQueue.removeAll()
                        session.heldTurn = nil
                        session.preWait = nil
                        session.turnStartMs = nil
                    }
                }
                if event.agent.singleSessionPerProcess && event.pid > 0 {
                    retireEarlierSessions(onPID: event.pid, agent: event.agent, keeping: key)
                }
            }

        case .title:
            if !isSubagent {
                let clean = ContentSanitizer.flatten(event.message, maxChars: 80)
                session.explicitName = clean.isEmpty ? nil : clean
            }

        case .working:
            if isSubagent { break }
            let rawPrompt = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = rawPrompt.isEmpty ? nil : ContentSanitizer.flatten(rawPrompt, maxChars: 240)
            keepResult(on: &session)
            if case .waiting = session.status, let work = session.interruptedWork {
                session.status = .working(work)
                session.waitingQueue.removeAll()
                session.preWait = nil
            }
            if session.status.isWorking {
                // Said while the turn goes on: it is the same turn, and what it has done stays its own.
                if let prompt {
                    // Claude says it as it is typed: whether this turn takes it up or the next one is seen only later.
                    let said = event.agent == .claude ? session.queuedPrompt : session.currentPrompt
                    let both = said.map { ContentSanitizer.flatten("\($0) · \(prompt)", maxChars: 240) } ?? prompt
                    if event.agent == .claude { session.queuedPrompt = both } else { session.currentPrompt = both }
                }
            } else {
                setResultAside(on: &session, for: rawPrompt, at: event.tsMs)
                session.currentPrompt = prompt
                startNewTurn(on: &session, at: event.tsMs)
            }
            if session.firstPrompt == nil, let title = TitleHeuristics.cleanPromptTitle(rawPrompt) {
                session.firstPrompt = title
            }
            if event.agent.singleSessionPerProcess && event.pid > 0 {
                retireEarlierSessions(onPID: event.pid, agent: event.agent, keeping: key)
            }

        case .tool where isLate(event, for: session):
            // Cursor's last words, written after its stop.
            if case .ready(var outcome) = session.status, outcome.summary.isEmpty, event.tool?.isEmpty ?? true {
                outcome.summary = TurnText.preserveHeadAndTail(event.message)
                session.lastWords = outcome.summary
                session.status = .ready(outcome)
            }

        case .status where isLate(event, for: session):
            break

        case .tool:
            let toolName = event.tool?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTool = !(toolName?.isEmpty ?? true)

            if !isSubagent && !hasTool && !event.message.isEmpty {
                if !session.status.isWaiting && !session.status.isWorking {
                    resumeOrStartTurn(on: &session, at: event.tsMs, startSeen: false)
                }
                session.lastWords = TurnText.preserveHeadAndTail(event.message)
                break
            }

            if !isSubagent {
                if let signal = VerificationDetector.detect(
                    tool: toolName,
                    target: event.message,
                    isError: event.isError,
                    exitCodeKnown: event.meta.exitCodeKnown ?? true,
                    errorExcerpt: event.meta.errorDetail,
                    nowMs: event.tsMs
                ) {
                    if VerificationDetector.replaces(signal, session.latestVerification) { session.latestVerification = signal }
                }
                updatePlan(on: &session, meta: event.meta)
            }

            if session.status.isWaiting {
                answerWaitIfMatching(on: &session, speaker: event.subagentID, tool: toolName, target: event.message, at: event.tsMs)
            }

            if !isSubagent {
                let target = ContentSanitizer.flatten(event.message, maxChars: 140)
                if case .working(var w) = session.status {
                    w.currentTool = toolName
                    w.currentTarget = target
                    w.plan = currentPlan(for: session, meta: event.meta) ?? w.plan
                    if let toolName, !toolName.isEmpty {
                        w.recordStep(
                            tool: toolName,
                            target: target,
                            isError: event.isError,
                            completed: true,
                            tsMs: event.tsMs,
                            durationMs: event.meta.durationMs,
                            errorDetail: event.meta.errorDetail
                        )
                    }
                    session.status = .working(w)
                } else if !session.status.isWaiting {
                    // The step is over: whatever it did came before anything Pulse saw.
                    resumeOrStartTurn(on: &session, at: event.tsMs, startSeen: false)
                    if case .working(var w) = session.status {
                        w.currentTool = toolName
                        w.currentTarget = target
                        w.plan = currentPlan(for: session, meta: event.meta)
                        if let toolName, !toolName.isEmpty {
                            w.recordStep(
                                tool: toolName,
                                target: target,
                                isError: event.isError,
                                completed: true,
                                tsMs: event.tsMs,
                                durationMs: event.meta.durationMs,
                                errorDetail: event.meta.errorDetail
                            )
                        }
                        session.status = .working(w)
                    }
                }
            }
            noteFolders(of: event, in: &session)

        // A subagent's steps are its own: the turn shows the one step that runs it.
        case .status where isSubagent:
            break

        case .status:
            updatePlan(on: &session, meta: event.meta)
            if case .working(var w) = session.status {
                if let tool = event.tool, !tool.isEmpty {
                    let target = ContentSanitizer.flatten(event.message, maxChars: 140)
                    w.currentTool = tool
                    w.currentTarget = target
                    w.recordStep(tool: tool, target: target, isError: false, completed: false, tsMs: event.tsMs)
                }
                if let plan = currentPlan(for: session, meta: event.meta) {
                    w.plan = plan
                }
                session.status = .working(w)
            } else if let tool = event.tool, !tool.isEmpty, !session.status.isWaiting {
                // A step about to run begins a turn only after one that was seen to end.
                resumeOrStartTurn(on: &session, at: event.tsMs, startSeen: session.settledAtMs != nil)
                if case .working(var w) = session.status {
                    let target = ContentSanitizer.flatten(event.message, maxChars: 140)
                    w.currentTool = tool
                    w.currentTarget = target
                    w.recordStep(tool: tool, target: target, isError: false, completed: false, tsMs: event.tsMs)
                    session.status = .working(w)
                }
            }

        case .permission, .question, .input:
            guard let waitKind = event.kind.waitKind else { break }
            raiseWait(
                on: &session,
                kind: waitKind,
                prompt: ContentSanitizer.flatten(event.message, maxChars: 400),
                tool: event.tool,
                subagentID: event.subagentID,
                at: event.tsMs
            )

        case .done:
            resolveWait(on: &session, speaker: event.subagentID, at: event.tsMs, viaDismiss: false)

        case .dismiss:
            if session.status.isWaiting {
                resolveWait(on: &session, speaker: nil, at: event.tsMs, viaDismiss: true)
            } else if session.status.isReady {
                if markReadySeen(on: &session, at: event.tsMs) { return }
            }

        case .seen:
            if session.status.isReady {
                if markReadySeen(on: &session, at: event.tsMs) { return }
            }

        case .turn, .failed:
            let failed = (event.kind == .failed)
            if isSubagent {
                resolveWait(on: &session, speaker: event.subagentID, at: event.tsMs, viaDismiss: false)
                break
            }
            // An error ends a turn twice: as itself, then as a turn that says nothing (or repeats lastWords).
            // Never let a trailing non-failed turn overwrite an already-failed turn or held failed turn.
            let trimmedMsg = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !failed {
                if case .ready(let outcome) = session.status, outcome.failed,
                   trimmedMsg.isEmpty || trimmedMsg == session.lastWords
                {
                    break
                }
                if let held = session.heldTurn, held.failed,
                   trimmedMsg.isEmpty || trimmedMsg == session.lastWords
                {
                    break
                }
            }
            let words = trimmedMsg.isEmpty
                ? session.lastWords
                : TurnText.preserveHeadAndTail(event.message)
            session.lastWords = words

            if case .waiting(let activeWait) = session.status,
               event.tsMs - activeWait.raisedAtMs < Self.echoGraceMs
            {
                session.heldTurn = HeldTurn(
                    failed: failed,
                    endedAtMs: event.tsMs,
                    summary: words
                )
            } else {
                finishTurn(
                    on: &session,
                    failed: failed,
                    endedAtMs: event.tsMs,
                    summary: words
                )
            }

        case .idle:
            if !isSubagent {
                if session.status.isWorking || session.status.isWaiting {
                    finishTurn(
                        on: &session,
                        failed: false,
                        endedAtMs: event.tsMs,
                        summary: session.lastWords
                    )
                }
            }

        case .stopped:
            if !isSubagent { keepResult(on: &session) }
            if !isSubagent && !session.status.isReady {
                session.settledAtMs = event.tsMs
                session.waitingQueue.removeAll()
                session.heldTurn = nil
                session.preWait = nil
                session.turnStartMs = nil
                session.startState = nil
                session.status = .idle(.atPrompt)
            }

        case .end:
            if isSubagent {
                resolveWait(on: &session, speaker: event.subagentID, at: event.tsMs, viaDismiss: false)
                break
            }
            keepResult(on: &session)
            let reason = event.meta.endReason ?? .unknown
            if session.status.isReady && !reason.isPersonInitiated {
                session.closed = true
                session.pid = 0
                session.landing = session.landing.afterExit()
            } else {
                // The person closed it at its own prompt: they saw the result there, and history keeps it.
                if session.status.isReady { _ = markReadySeen(on: &session, at: event.tsMs) }
                sessions.removeValue(forKey: key)
                return
            }

        case .ignored, .restore, .archive:
            return
        }

        sessions[key] = session
    }

    // MARK: - Maintenance & Enrichment

    package mutating func setBranch(_ branch: String, forKey key: SessionKey) {
        guard !branch.isEmpty, sessions[key] != nil else { return }
        sessions[key]?.branch = branch
    }

    /// Keeps what was already changed as a turn began (`GitDiffEngine.dirtyState`). Refused when that turn is
    /// over, or already has one, or when it was read too late to say so.
    package mutating func attachStart(_ state: DirtyState, forKey key: SessionKey, startedAtMs: Int64) {
        guard let session = sessions[key], session.turnStartMs == startedAtMs, session.startState == nil,
              state.takenAtMs - startedAtMs <= Self.startReadMs
        else { return }
        sessions[key]?.startState = state
    }

    /// Gives one turn — told by its session and when it ended — what it changed. A turn reviewed before Git
    /// answered gets it in history (returned, to be saved again); a session that has moved on is left alone.
    @discardableResult
    package mutating func attachDiffSummary(
        _ summary: DiffSummary,
        branch: String?,
        forKey key: SessionKey,
        endedAtMs: Int64
    ) -> ReviewedTurn? {
        if var session = sessions[key], case .ready(var outcome) = session.status, outcome.endedAtMs == endedAtMs {
            if let branch, !branch.isEmpty { session.branch = branch }
            outcome.diffSummary = summary
            session.status = .ready(outcome)
            sessions[key] = session
            return nil
        }
        if let setAsideKey = sessions.first(where: {
            guard $0.value.setAsideFrom == key, case .ready(let o) = $0.value.status else { return false }
            return o.endedAtMs == endedAtMs
        })?.key, var session = sessions[setAsideKey], case .ready(var outcome) = session.status {
            if let branch, !branch.isEmpty { session.branch = branch }
            outcome.diffSummary = summary
            session.status = .ready(outcome)
            sessions[setAsideKey] = session
            return nil
        }
        guard let index = reviewedHistory.firstIndex(where: {
            ($0.key == key || $0.key.identifier == "\(key.identifier)#\(endedAtMs)") && $0.outcome.endedAtMs == endedAtMs
        })
        else { return nil }
        reviewedHistory[index].outcome.diffSummary = summary
        return reviewedHistory[index]
    }

    /// When and where each session worked: turns going on, results, and reviewed turns.
    package var workStretches: [WorkStretch] {
        var out: [WorkStretch] = []
        func add(
            _ key: SessionKey, _ agent: AgentID, _ cwd: String, _ start: Int64?, _ end: Int64?, unseen: Bool,
            _ before: DirtyState? = nil, folders: [String] = [], sourceKey: SessionKey? = nil
        ) {
            guard let start, start > 0, !cwd.isEmpty else { return }
            out.append(WorkStretch(
                key: key, agent: agent, cwd: cwd, startMs: start, endMs: end, unseen: unseen,
                start: before, folders: folders, sourceKey: sourceKey
            ))
        }
        for session in sessions.values {
            switch session.status {
            case .working(let work):
                add(session.key, session.agent, session.cwd, session.turnStartMs ?? work.startedAtMs, nil, unseen: false, session.startState, sourceKey: session.setAsideFrom)
            case .waiting:
                add(session.key, session.agent, session.cwd, session.turnStartMs, nil, unseen: false, session.startState, sourceKey: session.setAsideFrom)
            case .ready(let outcome):
                add(session.key, session.agent, session.cwd, outcome.startedAtMs, outcome.endedAtMs, unseen: true, session.startState, folders: session.turnFolders, sourceKey: session.setAsideFrom)
            case .idle:
                break
            }
        }
        for turn in reviewedHistory {
            add(turn.key, turn.agent, turn.cwd, turn.outcome.startedAtMs, turn.outcome.endedAtMs, unseen: false)
        }
        return out
    }

    package mutating func applyEnrichment(
        title: String?,
        lastWords: String?,
        failedError: String?,
        completedSummary: String? = nil,
        forKey key: SessionKey,
        nowMs: Int64
    ) {
        guard var session = sessions[key] else { return }
        if session.firstPrompt == nil, let title, TitleHeuristics.isUsefulTitle(title) {
            session.firstPrompt = ContentSanitizer.flatten(title, maxChars: 80)
        }
        if let failedError, !failedError.isEmpty, session.status.isWorking {
            finishTurn(
                on: &session,
                failed: true,
                endedAtMs: nowMs,
                summary: TurnText.preserveHeadAndTail(failedError)
            )
        } else if let completedSummary, !completedSummary.isEmpty, session.status.isWorking {
            let preserved = TurnText.preserveHeadAndTail(completedSummary)
            session.lastWords = preserved
            finishTurn(
                on: &session,
                failed: false,
                endedAtMs: nowMs,
                summary: preserved
            )
        } else {
            if case .ready(var outcome) = session.status {
                if let lastWords, !lastWords.isEmpty, outcome.summary.isEmpty {
                    let preserved = TurnText.preserveHeadAndTail(lastWords)
                    outcome.summary = preserved
                    session.lastWords = preserved
                }
                session.status = .ready(outcome)
            }
        }
        sessions[key] = session
    }

    /// The person broke the turn off, and the agent told only its own record. One begun since is not that turn.
    @discardableResult
    package mutating func applyStop(at stoppedAtMs: Int64, forKey key: SessionKey) -> Bool {
        guard let session = sessions[key], case .working(let work) = session.status,
              stoppedAtMs >= session.turnStartMs ?? work.startedAtMs
        else { return false }
        apply(PulseEvent(
            tsMs: stoppedAtMs, agent: session.agent, kind: .stopped, eventName: "pulse.stopped", sessionID: session.sessionID,
            cwd: session.cwd, pid: session.pid
        ))
        return true
    }

    package mutating func markProcessExited(pid: Int32) {
        guard pid > 0 else { return }
        for (key, var session) in sessions where session.pid == pid && !session.closed {
            keepResult(on: &session)
            if session.status.isReady {
                session.closed = true
                session.pid = 0
                session.landing = session.landing.afterExit()
                sessions[key] = session
            } else {
                sessions.removeValue(forKey: key)
            }
        }
    }

    /// Advances held turns past the 20s grace window and prunes expired idle/old results.
    /// Returns keys of any held turns that just promoted to `.ready` so callers trigger diff measurement!
    @discardableResult
    package mutating func tick(nowMs: Int64) -> [SessionKey] {
        var promotedReady: [SessionKey] = []
        var toRemove: [SessionKey] = []
        for (key, var session) in sessions {
            if let held = session.heldTurn, nowMs - held.endedAtMs >= Self.echoGraceMs {
                finishTurn(
                    on: &session,
                    failed: held.failed,
                    endedAtMs: held.endedAtMs,
                    summary: held.summary
                )
                sessions[key] = session
                promotedReady.append(key)
                continue
            }

            if case .working(let work) = session.status {
                // One late step after a result, and nothing since, is no turn of its own.
                let went = session.unseenResult == nil || work.recentSteps.last?.completed == false
                let timeout = !went ? Self.resumedSilentMs : session.pid == 0 ? Self.pidlessWorkingTimeoutMs : Self.workingSilentIdleMs
                if nowMs - session.lastEventMs >= timeout {
                    if session.unseenResult != nil {
                        keepResult(on: &session)
                        sessions[key] = session
                        continue
                    }
                    // Quiet, not known to be over: a long command says nothing. If it ends after all, it is still
                    // the turn that began when it did.
                    session.preWait = .working(work)
                    session.status = .idle(.atPrompt)
                    sessions[key] = session
                    continue
                }
            }

            if case .ready(let outcome) = session.status {
                if nowMs - outcome.endedAtMs >= Self.resultRetentionMs {
                    if session.closed || session.pid == 0 {
                        toRemove.append(key)
                    } else {
                        session.status = .idle(.atPrompt)
                        sessions[key] = session
                    }
                }
                continue
            }

            if session.status.isIdle {
                let quiet = session.interruptedWork != nil && session.pid > 0
                let shouldPrune = session.closed || session.pid == 0 || (!session.agent.singleSessionPerProcess && !quiet)
                if shouldPrune && nowMs - session.lastEventMs >= Self.multiSessionIdleMs {
                    toRemove.append(key)
                }
            }
        }

        for key in toRemove {
            sessions.removeValue(forKey: key)
        }
        subagentCallers = subagentCallers.filter { sessions[$0.value] != nil }
        reviewedHistory.removeAll { nowMs - $0.reviewedAtMs >= Self.historyRetentionMs }
        return promotedReady
    }

    // MARK: - Projection

    package func project(
        discoveredProcesses: [DiscoveredProcess] = [],
        nowMs: Int64
    ) -> InboxProjection {
        var liveRecords: [SessionRecord] = Array(sessions.values)

        let claimedPIDs = Set(liveRecords.compactMap { $0.pid > 0 && !$0.closed ? $0.pid : nil })
        let claimedDirs = Set(liveRecords.compactMap { !$0.closed && $0.pid == 0 && !$0.cwd.isEmpty ? $0.cwd : nil })
        for proc in discoveredProcesses {
            if claimedPIDs.contains(proc.pid) { continue }
            if !proc.cwd.isEmpty && claimedDirs.contains(proc.cwd) { continue }
            let key = SessionKey(agent: proc.agent, processID: proc.pid)
            let landing = LandingHandle(
                tty: proc.tty,
                hostBundleID: proc.hostBundleID
            )
            let discovered = SessionRecord(
                key: key,
                agent: proc.agent,
                sessionID: "",
                cwd: proc.cwd,
                branch: proc.branch,
                pid: proc.pid,
                pidStartMs: proc.startMs,
                landing: landing,
                status: .idle(.discovered),
                lastEventMs: proc.startMs
            )
            liveRecords.append(discovered)
        }

        var activeByFolder: [String: [SessionRecord]] = [:]
        for record in liveRecords where !record.cwd.isEmpty && (record.status.isWorking || record.status.isWaiting) {
            activeByFolder[record.cwd, default: []].append(record)
        }

        var items: [InboxItem] = liveRecords.map { record in
            let plan = LandingPlanner.plan(
                handle: record.landing,
                cwd: record.cwd,
                pid: record.pid,
                agent: record.agent,
                sessionID: record.sessionID
            )
            var shared: [String] = []
            if !record.cwd.isEmpty, let peers = activeByFolder[record.cwd], peers.count > 1 {
                shared = peers
                    .filter { $0.key != record.key }
                    .map { $0.agent.shortName }
            }
            return InboxItem(record: record, landingPlan: plan, sharedFolderAgents: Array(Set(shared)).sorted())
        }

        items.sort { lhs, rhs in
            let lp = lhs.record.status.priority
            let rp = rhs.record.status.priority
            if lp != rp { return lp < rp }
            switch (lhs.record.status, rhs.record.status) {
            case (.waiting(let a), .waiting(let b)):
                if a.raisedAtMs != b.raisedAtMs { return a.raisedAtMs < b.raisedAtMs }
            case (.ready(let a), .ready(let b)):
                if a.endedAtMs != b.endedAtMs { return a.endedAtMs > b.endedAtMs }
            default:
                if lhs.record.lastEventMs != rhs.record.lastEventMs {
                    return lhs.record.lastEventMs > rhs.record.lastEventMs
                }
            }
            return lhs.record.key < rhs.record.key
        }

        var waitingCount = 0
        var oldestWait: Int64?
        var readyCount = 0
        var failedCount = 0
        var workingCount = 0
        var quietCount = 0

        for item in items {
            switch item.record.status {
            case .waiting(let w):
                waitingCount += 1
                oldestWait = oldestWait.map { min($0, w.raisedAtMs) } ?? w.raisedAtMs
            case .ready(let o):
                readyCount += 1
                if o.failed { failedCount += 1 }
            case .working:
                workingCount += 1
            case .idle:
                quietCount += 1
            }
        }

        let lamp: LampState
        if waitingCount > 0 {
            lamp = .needsYou(count: waitingCount, oldestWaitMs: oldestWait)
        } else if readyCount > 0 {
            lamp = .ready(count: readyCount, hasFailure: failedCount > 0)
        } else if workingCount > 0 {
            lamp = .active(count: workingCount)
        } else {
            lamp = .quiet
        }

        return InboxProjection(
            items: items,
            lamp: lamp,
            waitingCount: waitingCount,
            readyCount: readyCount,
            failedCount: failedCount,
            workingCount: workingCount,
            quietCount: quietCount,
            reviewedHistory: reviewedHistory
        )
    }

    // MARK: - Private Transition Helpers

    private func parseSessionKeyString(_ raw: String) -> SessionKey? {
        let parts = raw.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let agent = AgentID(rawValue: String(parts[0])) else { return nil }
        let scope: SessionKey.Scope
        switch parts[1] {
        case "s": scope = .session
        case "f": scope = .folder
        case "p": scope = .process
        default: return nil
        }
        return SessionKey(agent: agent, scope: scope, identifier: String(parts[2]))
    }

    private func resolveRootCaller(_ key: SessionKey) -> SessionKey {
        var current = key
        var visited: Set<SessionKey> = [current]
        while let next = subagentCallers[current], !visited.contains(next) {
            visited.insert(next)
            current = next
        }
        return current
    }

    private mutating func retireEarlierSessions(onPID pid: Int32, agent: AgentID, keeping currentKey: SessionKey) {
        let keys = Array(sessions.keys)
        for key in keys where key != currentKey {
            guard var existing = sessions[key], existing.agent == agent, existing.pid == pid else { continue }
            if existing.status.isWaiting { continue }
            keepResult(on: &existing)
            sessions[key] = existing
            if existing.status.isReady {
                // A new conversation in the same process does not mean the last result was read.
                sessions[key]?.closed = true
                sessions[key]?.pid = 0
                sessions[key]?.landing = existing.landing.afterExit()
                continue
            }
            sessions.removeValue(forKey: key)
        }
    }

    /// The next prompt ends the showing of a result. One the person wrote means they had read it: history keeps it.
    /// One that started by itself does not: the result stays to be seen, as an entry of its own.
    private mutating func setResultAside(on session: inout SessionRecord, for prompt: String, at tsMs: Int64) {
        guard case .ready(let outcome) = session.status else { return }
        guard tsMs - outcome.endedAtMs <= Self.queuedPromptMs || prompt.hasPrefix("<task-notification") else {
            let closed = session.closed
            session.closed = false
            _ = markReadySeen(on: &session, at: tsMs)
            session.closed = closed
            return
        }
        var kept = session
        kept.setAsideFrom = session.originKey
        kept.sessionID = "\(session.originKey.identifier)#\(outcome.endedAtMs)"
        kept.key = SessionKey(agent: session.agent, sessionID: kept.sessionID)
        kept.closed = true
        kept.pid = 0
        kept.landing = session.landing.afterExit()
        kept.unseenResult = nil
        kept.queuedPrompt = nil
        sessions[kept.key] = kept
    }

    /// Typed while Claude worked, a prompt is taken up as the next step ends; when the turn ended first (or was broken off), it begins
    /// the next turn by itself, and nothing says so but what that turn does.
    private mutating func beginQueuedTurn(on session: inout SessionRecord, for event: PulseEvent) {
        guard let queued = session.queuedPrompt, [.status, .tool, .turn, .failed].contains(event.kind) || event.kind.waitKind != nil
        else { return }
        if session.status.isWorking {
            guard event.kind == .tool else { return }
            session.queuedPrompt = nil
            session.currentPrompt = session.currentPrompt.map { ContentSanitizer.flatten("\($0) · \(queued)", maxChars: 240) } ?? queued
        } else if let ended = session.settledAtMs, !session.status.isWaiting {
            // A step that began before the end is the ended turn's, written late; an error is followed by a bare end.
            if event.kind == .tool, event.tsMs - (event.meta.durationMs ?? 0) < ended { return }
            if event.kind == .turn, case .ready(let outcome) = session.status, outcome.failed { return }
            setResultAside(on: &session, for: queued, at: ended)
            session.currentPrompt = queued
            startNewTurn(on: &session, at: ended)
        }
    }

    private func startNewTurn(on session: inout SessionRecord, at tsMs: Int64) {
        session.waitingQueue.removeAll()
        session.dismissedWait = nil
        session.heldTurn = nil
        session.preWait = nil
        session.settledAtMs = nil
        session.startState = nil
        session.turnFolders = []
        session.unseenResult = nil
        session.lastWords = ""
        session.turnStartMs = tsMs
        session.queuedPrompt = nil
        session.latestVerification = nil
        session.tasks.removeAll()
        session.status = .working(WorkingState(startedAtMs: tsMs))
    }

    /// Work with no prompt before it. It goes on with the turn whose wait was dismissed, or whose result nobody
    /// has looked at (a stop hook sent it back, a background task woke it); else it is a turn of its own, whose
    /// start is known only when it was `startSeen`.
    private func resumeOrStartTurn(on session: inout SessionRecord, at tsMs: Int64, startSeen: Bool) {
        // Dismissed, or quiet for so long that it was taken for over (`tick`).
        if session.status.isIdle, let work = session.interruptedWork
            ?? (session.status == .idle(.dismissed) ? session.turnStartMs.map { WorkingState(startedAtMs: $0) } : nil)
        {
            session.status = .working(work)
            session.preWait = nil
            return
        }
        if case .ready(let outcome) = session.status {
            session.settledAtMs = nil
            session.turnStartMs = outcome.startedAtMs
            session.unseenResult = outcome
            session.status = .working(WorkingState(
                startedAtMs: outcome.startedAtMs ?? tsMs, recentSteps: outcome.steps, nextStepSeq: outcome.steps.last?.seq ?? 0
            ))
            return
        }
        startNewTurn(on: &session, at: tsMs)
        if !startSeen { session.turnStartMs = nil }
    }

    private static let maxFolders = 24

    /// Where a step worked: the file it wrote, the folder its command went to, the folder it ran in.
    private func noteFolders(of event: PulseEvent, in session: inout SessionRecord) {
        let tool = (event.tool ?? "").lowercased()
        var folders: [String] = event.cwd.isEmpty ? [] : [event.cwd]
        if ["edit", "write", "create", "patch", "replace"].contains(where: tool.contains) {
            if event.message.hasPrefix("/") { folders.append((event.message as NSString).deletingLastPathComponent) }
        } else if ["bash", "shell", "exec", "terminal", "command"].contains(where: tool.contains) {
            let quotedPattern = #"(?:^|[;&|]\s*)(?:cd|git\s+-C)\s+(?:"(/[^"]+)"|'(/[^']+)'|(/[^\s"';&|]+))"#
            if let regex = try? NSRegularExpression(pattern: quotedPattern),
               let match = regex.firstMatch(in: event.message, range: NSRange(event.message.startIndex..<event.message.endIndex, in: event.message))
            {
                for group in 1...3 {
                    let r = match.range(at: group)
                    if r.location != NSNotFound, let swiftRange = Range(r, in: event.message) {
                        folders.append(String(event.message[swiftRange]))
                        break
                    }
                }
            }
        }
        for folder in folders.map(SessionKey.normalizePath) where folder != session.cwd && folder.count > 1 {
            if session.turnFolders.count < Self.maxFolders, !session.turnFolders.contains(folder) { session.turnFolders.append(folder) }
        }
    }

    /// A step written after its turn had ended is that turn's: it starts nothing.
    private func isLate(_ event: PulseEvent, for session: SessionRecord) -> Bool {
        guard event.subagentID?.isEmpty ?? true, !session.status.isWaiting, let settled = session.settledAtMs else { return false }
        // One that says how long it took also says when it began.
        if event.kind == .tool, let took = event.meta.durationMs, took > 0, event.tsMs - took < settled { return true }
        return event.tsMs <= settled + Self.lateStepMs
    }

    /// A wait in front of a finished turn, or work that went on from it, hides its result: it comes back before
    /// either is dropped.
    private func keepResult(on session: inout SessionRecord) {
        if let held = session.heldTurn {
            finishTurn(on: &session, failed: held.failed, endedAtMs: held.endedAtMs, summary: held.summary)
        } else if case .ready(let outcome) = session.preWait {
            session.waitingQueue.removeAll()
            session.preWait = nil
            session.status = .ready(outcome)
        } else if let outcome = session.unseenResult {
            session.waitingQueue.removeAll()
            session.preWait = nil
            session.turnStartMs = nil
            session.settledAtMs = outcome.endedAtMs
            session.unseenResult = nil
            session.status = .ready(outcome)
        }
    }

    private func finishTurn(
        on session: inout SessionRecord,
        failed: Bool,
        endedAtMs: Int64,
        summary: String
    ) {
        // A second end of a turn already finished keeps when it began and what it did.
        let earlier: TurnOutcome? = switch (session.status, session.preWait) {
        case (.ready(let outcome), _), (.waiting, .ready(let outcome)): outcome
        default: nil
        }
        let duration = (session.turnStartMs ?? earlier?.startedAtMs).map { max(0, endedAtMs - $0) }
        let capturedSteps: [TurnStep]
        if case .working(let w) = session.status {
            capturedSteps = w.recentSteps
        } else {
            capturedSteps = session.interruptedWork?.recentSteps ?? earlier?.steps ?? []
        }
        session.settledAtMs = endedAtMs
        session.waitingQueue.removeAll()
        session.heldTurn = nil
        session.preWait = nil
        session.turnStartMs = nil
        session.unseenResult = nil
        let outcome = TurnOutcome(
            failed: failed,
            endedAtMs: endedAtMs,
            durationMs: duration,
            summary: summary,
            prompt: session.currentPrompt ?? session.firstPrompt,
            verification: session.latestVerification,
            diffSummary: nil,
            steps: capturedSteps
        )
        session.status = .ready(outcome)
    }

    private mutating func markReadySeen(on session: inout SessionRecord, at tsMs: Int64) -> Bool {
        if case .ready(let outcome) = session.status {
            let entry = ReviewedTurn(
                key: session.key,
                agent: session.agent,
                title: session.displayTitle,
                projectName: session.projectName,
                cwd: session.cwd,
                branch: session.branch,
                outcome: outcome,
                reviewedAtMs: tsMs
            )
            reviewedHistory.removeAll { $0.key == session.key && $0.outcome.endedAtMs == outcome.endedAtMs }
            reviewedHistory.insert(entry, at: 0)
            if reviewedHistory.count > Self.maxReviewedHistory {
                reviewedHistory.removeLast(reviewedHistory.count - Self.maxReviewedHistory)
            }
        }
        session.startState = nil
        session.status = .idle(.atPrompt)
        if session.closed {
            sessions.removeValue(forKey: session.key)
            return true
        }
        return false
    }

    private func raiseWait(
        on session: inout SessionRecord,
        kind: WaitKind,
        prompt: String,
        tool: String?,
        subagentID: String?,
        at tsMs: Int64
    ) {
        // Ignore echo of a wait dismissed within 20s of dismissal unless it says something genuinely new.
        if let dismissed = session.dismissedWait,
           dismissed.kind == kind,
           tsMs - dismissed.dismissedAtMs <= Self.echoGraceMs
        {
            if prompt.isEmpty || prompt == dismissed.prompt || isGenericWaitText(prompt) {
                return
            }
        }

        if let idx = session.waitingQueue.firstIndex(where: {
            $0.kind == kind && abs(tsMs - $0.raisedAtMs) <= Self.echoGraceMs
                && ($0.subagentID == subagentID || subagentID == nil)
                // Two calls at once are two waits; one call said twice names its tool once.
                && ($0.tool == nil || tool == nil || $0.prompt == prompt)
        }) {
            var existing = session.waitingQueue[idx]
            if shouldPreferPrompt(new: prompt, over: existing.prompt) {
                existing.prompt = prompt
            }
            if existing.tool == nil, let tool, !tool.isEmpty {
                existing.tool = tool
            }
            session.waitingQueue[idx] = existing
            session.status = .waiting(session.waitingQueue[0])
            return
        }

        switch session.status {
        case .ready(let outcome): session.preWait = .ready(outcome)
        // A second prompt after a dismissed one still belongs to the interrupted turn.
        case .idle where session.interruptedWork != nil: break
        case .idle(let reason): session.preWait = .idle(reason)
        case .working(let work): session.preWait = .working(work)
        case .waiting: break
        }

        let newWait = WaitingPrompt(
            kind: kind,
            prompt: prompt,
            tool: tool,
            raisedAtMs: tsMs,
            subagentID: subagentID
        )
        session.waitingQueue.append(newWait)
        session.status = .waiting(session.waitingQueue[0])
    }

    private func answerWaitIfMatching(on session: inout SessionRecord, speaker: String?, tool: String?, target: String, at tsMs: Int64) {
        guard !session.waitingQueue.isEmpty else { return }
        let before = session.waitingQueue.count
        // An agent that reports each answer is believed: a step that may be another's answers nothing.
        let saysAnswers = AgentRegistry.reportsAnswers(session.agent)
        session.waitingQueue.removeAll { wait in
            guard tsMs >= wait.raisedAtMs else { return false }
            if wait.subagentID != speaker { return false }
            guard let waitTool = wait.tool, !waitTool.isEmpty, let runTool = tool, !runTool.isEmpty else { return !saysAnswers }
            guard waitTool.caseInsensitiveCompare(runTool) == .orderedSame else { return false }
            // "Bash: rm x" is not answered by another Bash that ran beside it.
            let ask = waitTool + ": ", ran = ContentSanitizer.flatten(target, maxChars: 400)
            guard wait.prompt.hasPrefix(ask), !ran.isEmpty else { return !saysAnswers }
            return wait.prompt.dropFirst(ask.count).prefix(60) == ran.prefix(60)
        }
        if session.waitingQueue.count != before {
            advanceAfterWaitChange(on: &session, at: tsMs, viaDismiss: false)
        }
    }

    private func resolveWait(on session: inout SessionRecord, speaker: String?, at tsMs: Int64, viaDismiss: Bool) {
        guard !session.waitingQueue.isEmpty else { return }
        if viaDismiss, let front = session.waitingQueue.first {
            session.dismissedWait = DismissedWait(
                kind: front.kind,
                prompt: front.prompt,
                raisedAtMs: front.raisedAtMs,
                dismissedAtMs: tsMs
            )
            session.waitingQueue.removeFirst()
        } else if let speaker, !speaker.isEmpty {
            session.waitingQueue.removeAll { $0.subagentID == speaker && tsMs >= $0.raisedAtMs }
        } else {
            session.waitingQueue.removeAll { tsMs >= $0.raisedAtMs }
        }
        advanceAfterWaitChange(on: &session, at: tsMs, viaDismiss: viaDismiss)
    }

    private func advanceAfterWaitChange(on session: inout SessionRecord, at tsMs: Int64, viaDismiss: Bool) {
        if let next = session.waitingQueue.first {
            session.status = .waiting(next)
            return
        }
        if let held = session.heldTurn {
            finishTurn(
                on: &session,
                failed: held.failed,
                endedAtMs: held.endedAtMs,
                summary: held.summary
            )
            return
        }
        switch session.preWait {
        case .ready(let outcome):
            session.preWait = nil
            session.status = .ready(outcome)
            return
        case .idle(let reason):
            session.preWait = nil
            session.status = .idle(reason)
            return
        case .working(let work) where !viaDismiss:
            session.preWait = nil
            session.status = .working(work)
            return
        case .working, nil:
            break
        }
        if viaDismiss {
            session.status = .idle(.dismissed)
        } else {
            session.status = .working(WorkingState(startedAtMs: session.turnStartMs ?? tsMs))
        }
    }

    private func updatePlan(on session: inout SessionRecord, meta: EventMeta) {
        if let taskID = meta.taskID, let taskStatus = meta.taskStatus {
            if taskStatus == "deleted" {
                session.tasks.removeValue(forKey: taskID)
            } else {
                session.tasks[taskID] = taskStatus
            }
        }
    }

    private func currentPlan(for session: SessionRecord, meta: EventMeta) -> PlanProgress? {
        if let direct = meta.plan { return direct }
        guard !session.tasks.isEmpty else { return nil }
        let total = session.tasks.count
        let done = session.tasks.values.filter { $0 == "completed" }.count
        return PlanProgress(done: done, total: total, activeStep: nil)
    }

    private func isGenericWaitText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.isEmpty || lower.contains("needs your permission") || lower.contains("waiting for input")
    }

    private func shouldPreferPrompt(new: String, over existing: String) -> Bool {
        if existing.isEmpty || isGenericWaitText(existing) {
            return !new.isEmpty
        }
        return !isGenericWaitText(new) && new.count > existing.count + 8
    }
}

// MARK: - Pure Notification Planner

package struct PendingBanner: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        case wait(SessionKey, AgentID, String, WaitKind, String)
        case result(SessionKey, AgentID, String, Bool, String)
        case resultBatch(count: Int, keys: [SessionKey])
    }

    package var id: String
    package var kind: Kind
    package var sessionKey: SessionKey?
    package var isTimeSensitive: Bool
}

package struct NotificationPlanner: Sendable {
    /// Being in the terminal is not proof of looking at it: past this the banner is posted all the same.
    package static let frontmostGraceMs: Int64 = 60_000

    private struct ResultTag: Hashable, Sendable {
        var origin: SessionKey
        var endedAtMs: Int64
    }

    /// Said, or not to be said. What is put off (quiet time, its terminal in front) is not in here yet.
    private var knownWaits: [SessionKey: Int64] = [:]
    /// Maps each announced `(originKey, endedAtMs)` to the session key used for its banner ID.
    private var knownResults: [ResultTag: SessionKey] = [:]
    private var activeBatchIDs: [String: Set<ResultTag>] = [:]
    private var initialized = false

    package init() {}

    /// `resultsOnScreen`: the person is looking at Pulse, so a new result needs no banner. A wait still does.
    package mutating func plan(
        projection: InboxProjection,
        settings: PulseSettings,
        frontmostSessionKey: SessionKey?,
        resultsOnScreen: Bool,
        nowMs: Int64
    ) -> (post: [PendingBanner], withdrawIDs: [String]) {
        var currentWaits: [SessionKey: (InboxItem, WaitingPrompt)] = [:]
        var currentResults: [ResultTag: (InboxItem, TurnOutcome)] = [:]

        for item in projection.items {
            switch item.record.status {
            case .waiting(let w):
                currentWaits[item.record.key] = (item, w)
            case .ready(let o):
                let tag = ResultTag(origin: item.record.originKey, endedAtMs: o.endedAtMs)
                currentResults[tag] = (item, o)
            default:
                break
            }
        }

        if !initialized {
            initialized = true
            for (k, (_, w)) in currentWaits { knownWaits[k] = w.raisedAtMs }
            for (tag, (item, _)) in currentResults { knownResults[tag] = item.record.key }
            return ([], [])
        }

        var withdraw: [String] = []
        for (k, ts) in knownWaits where currentWaits[k]?.1.raisedAtMs != ts {
            withdraw.append(Self.waitBannerID(key: k, tsMs: ts))
            knownWaits.removeValue(forKey: k)
        }
        let resumed = Set(projection.items.compactMap { item in
            item.record.unseenResult.map { ResultTag(origin: item.record.originKey, endedAtMs: $0.endedAtMs) }
        })
        for (tag, bannerKey) in knownResults where currentResults[tag] == nil {
            withdraw.append(Self.resultBannerID(key: bannerKey, tsMs: tag.endedAtMs))
            // It may come back: said once is enough.
            if resumed.contains(tag) { continue }
            knownResults.removeValue(forKey: tag)
        }
        // Withdraw any batch notification once all its constituent turns have been seen.
        for (batchID, tags) in activeBatchIDs where tags.allSatisfy({ currentResults[$0] == nil }) {
            withdraw.append(batchID)
            activeBatchIDs.removeValue(forKey: batchID)
        }

        let quiet = settings.isQuiet(at: nowMs)
        func putOff(_ key: SessionKey, since ms: Int64) -> Bool {
            quiet || (frontmostSessionKey == key && nowMs - ms < Self.frontmostGraceMs)
        }
        var toPost: [PendingBanner] = []

        for (key, (item, wait)) in currentWaits {
            guard knownWaits[key] != wait.raisedAtMs, !putOff(key, since: wait.raisedAtMs) else { continue }
            knownWaits[key] = wait.raisedAtMs
            toPost.append(PendingBanner(
                id: Self.waitBannerID(key: key, tsMs: wait.raisedAtMs),
                kind: .wait(key, item.record.agent, item.record.displayTitle, wait.kind, wait.prompt),
                sessionKey: key,
                isTimeSensitive: true
            ))
        }

        let thresholdMs = Int64(max(0, settings.longTurnThresholdSec)) * 1000
        var newResults: [(ResultTag, SessionKey, InboxItem, TurnOutcome)] = []
        for (tag, (item, outcome)) in currentResults {
            guard knownResults[tag] == nil else { continue }
            let key = item.record.key
            let isLong = thresholdMs == 0 || (outcome.durationMs ?? 0) >= thresholdMs
            let worthSaying = settings.notifyLongTurns && !resultsOnScreen && (outcome.failed || isLong)
            if worthSaying && putOff(item.record.originKey, since: outcome.endedAtMs) { continue }
            knownResults[tag] = key
            if worthSaying { newResults.append((tag, key, item, outcome)) }
        }

        if newResults.count > 1 {
            let keys = newResults.map(\.1)
            let batchID = "pulse.batch.\(nowMs)"
            activeBatchIDs[batchID] = Set(newResults.map(\.0))
            toPost.append(PendingBanner(
                id: batchID,
                kind: .resultBatch(count: newResults.count, keys: keys),
                sessionKey: nil,
                isTimeSensitive: newResults.contains { $0.3.failed }
            ))
        } else if let (_, key, item, outcome) = newResults.first {
            toPost.append(PendingBanner(
                id: Self.resultBannerID(key: key, tsMs: outcome.endedAtMs),
                kind: .result(key, item.record.agent, item.record.displayTitle, outcome.failed, outcome.summary),
                sessionKey: key,
                isTimeSensitive: outcome.failed
            ))
        }

        return (toPost, withdraw)
    }

    package static func waitBannerID(key: SessionKey, tsMs: Int64) -> String {
        "pulse.wait.\(key.shortDigest).\(tsMs)"
    }

    package static func resultBannerID(key: SessionKey, tsMs: Int64) -> String {
        "pulse.result.\(key.shortDigest).\(tsMs)"
    }
}
