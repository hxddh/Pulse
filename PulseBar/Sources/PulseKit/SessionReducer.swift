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
    package var hasBackgroundWork: Bool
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
    package var deniedCount: Int
    package var tasks: [String: String]
    package var waitingQueue: [WaitingPrompt]
    package var dismissedWait: DismissedWait?
    package var heldTurn: HeldTurn?
    package var preWait: PreWaitSnapshot?
    package var closed: Bool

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
        deniedCount: Int = 0,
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
        self.deniedCount = deniedCount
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
             lastEventMs, turnStartMs, latestVerification, deniedCount, tasks,
             waitingQueue, dismissedWait, heldTurn, preWait, closed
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
        deniedCount = try c.decodeIfPresent(Int.self, forKey: .deniedCount) ?? 0
        tasks = try c.decodeIfPresent([String: String].self, forKey: .tasks) ?? [:]
        waitingQueue = try c.decodeIfPresent([WaitingPrompt].self, forKey: .waitingQueue) ?? []
        dismissedWait = try c.decodeIfPresent(DismissedWait.self, forKey: .dismissedWait)
        heldTurn = try c.decodeIfPresent(HeldTurn.self, forKey: .heldTurn)
        preWait = try c.decodeIfPresent(PreWaitSnapshot.self, forKey: .preWait)
        closed = try c.decodeIfPresent(Bool.self, forKey: .closed) ?? false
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

        // Reopen a closed result if fresh live activity arrives from a running process.
        if session.closed && !isSubagent && event.pid > 0 && (event.kind == .working || event.kind == .tool || event.kind.waitKind != nil) {
            session.closed = false
            session.pid = event.pid
            session.pidStartMs = ProcessMonitor.processStartMs(pid: event.pid)
        }

        // Apply state transition.
        switch event.kind {
        case .start:
            if !isSubagent {
                if TitleHeuristics.isUsefulTitle(event.message) {
                    session.explicitName = ContentSanitizer.flatten(event.message, maxChars: 80)
                }
                if session.landing.attachID == nil {
                    if !session.status.isWorking && !session.status.isReady {
                        session.status = .idle(.atPrompt)
                        session.waitingQueue.removeAll()
                        session.heldTurn = nil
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
            if !rawPrompt.isEmpty {
                let flattenedPrompt = ContentSanitizer.flatten(rawPrompt, maxChars: 240)
                session.currentPrompt = flattenedPrompt
                if session.firstPrompt == nil, let title = TitleHeuristics.cleanPromptTitle(rawPrompt) {
                    session.firstPrompt = title
                }
            }
            startNewTurn(on: &session, at: event.tsMs)
            if event.agent.singleSessionPerProcess && event.pid > 0 {
                retireEarlierSessions(onPID: event.pid, agent: event.agent, keeping: key)
            }

        case .tool:
            let toolName = event.tool?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTool = !(toolName?.isEmpty ?? true)

            if !isSubagent && !hasTool && !event.message.isEmpty {
                session.lastWords = TurnText.preserveHeadAndTail(event.message)
                if !session.status.isWaiting && !session.status.isWorking {
                    resumeOrStartTurn(on: &session, at: event.tsMs)
                }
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
                    session.latestVerification = signal
                }
                updatePlan(on: &session, meta: event.meta)
            }

            if session.status.isWaiting {
                answerWaitIfMatching(on: &session, speaker: event.subagentID, tool: toolName, at: event.tsMs)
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
                    resumeOrStartTurn(on: &session, at: event.tsMs)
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

        case .status:
            if event.meta.autoDenied {
                session.deniedCount += 1
            }
            if !isSubagent {
                updatePlan(on: &session, meta: event.meta)
            }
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
            } else if !isSubagent, let tool = event.tool, !tool.isEmpty, !session.status.isWaiting {
                resumeOrStartTurn(on: &session, at: event.tsMs)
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
            let words = event.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? session.lastWords
                : TurnText.preserveHeadAndTail(event.message)
            session.lastWords = words

            if case .waiting(let activeWait) = session.status,
               event.tsMs - activeWait.raisedAtMs < Self.echoGraceMs
            {
                session.heldTurn = HeldTurn(
                    failed: failed,
                    endedAtMs: event.tsMs,
                    summary: words,
                    hasBackgroundWork: event.meta.hasBackgroundWork
                )
            } else {
                finishTurn(
                    on: &session,
                    failed: failed,
                    endedAtMs: event.tsMs,
                    summary: words,
                    hasBackgroundWork: event.meta.hasBackgroundWork
                )
            }

        case .idle:
            if !isSubagent {
                if session.status.isWorking || session.status.isWaiting {
                    finishTurn(
                        on: &session,
                        failed: false,
                        endedAtMs: event.tsMs,
                        summary: session.lastWords,
                        hasBackgroundWork: false
                    )
                }
            }

        case .stopped:
            if !isSubagent && !session.status.isReady {
                session.waitingQueue.removeAll()
                session.heldTurn = nil
                session.preWait = nil
                session.turnStartMs = nil
                session.status = .idle(.atPrompt)
            }

        case .end:
            if isSubagent {
                resolveWait(on: &session, speaker: event.subagentID, at: event.tsMs, viaDismiss: false)
                break
            }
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
        guard let index = reviewedHistory.firstIndex(where: { $0.key == key && $0.outcome.endedAtMs == endedAtMs })
        else { return nil }
        reviewedHistory[index].outcome.diffSummary = summary
        return reviewedHistory[index]
    }

    /// When and where each session worked: turns going on, results, and reviewed turns.
    package var workStretches: [WorkStretch] {
        var out: [WorkStretch] = []
        func add(_ key: SessionKey, _ agent: AgentID, _ cwd: String, _ start: Int64?, _ end: Int64?, unseen: Bool) {
            guard let start, start > 0, !cwd.isEmpty else { return }
            out.append(WorkStretch(key: key, agent: agent, cwd: cwd, startMs: start, endMs: end, unseen: unseen))
        }
        for session in sessions.values {
            switch session.status {
            case .working(let work):
                add(session.key, session.agent, session.cwd, session.turnStartMs ?? work.startedAtMs, nil, unseen: false)
            case .waiting:
                add(session.key, session.agent, session.cwd, session.turnStartMs, nil, unseen: false)
            case .ready(let outcome):
                add(session.key, session.agent, session.cwd, outcome.startedAtMs, outcome.endedAtMs, unseen: true)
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
                summary: TurnText.preserveHeadAndTail(failedError),
                hasBackgroundWork: false
            )
        } else if let completedSummary, !completedSummary.isEmpty, session.status.isWorking {
            let preserved = TurnText.preserveHeadAndTail(completedSummary)
            session.lastWords = preserved
            finishTurn(
                on: &session,
                failed: false,
                endedAtMs: nowMs,
                summary: preserved,
                hasBackgroundWork: false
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

    package mutating func markProcessExited(pid: Int32) {
        guard pid > 0 else { return }
        for (key, var session) in sessions where session.pid == pid && !session.closed {
            // It ended its turn and quit at once: that result still counts.
            if let held = session.heldTurn {
                finishTurn(
                    on: &session, failed: held.failed, endedAtMs: held.endedAtMs, summary: held.summary,
                    hasBackgroundWork: held.hasBackgroundWork
                )
            }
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
                    summary: held.summary,
                    hasBackgroundWork: held.hasBackgroundWork
                )
                sessions[key] = session
                promotedReady.append(key)
                continue
            }

            if case .working = session.status {
                let timeout = session.pid == 0 ? Self.pidlessWorkingTimeoutMs : Self.workingSilentIdleMs
                if nowMs - session.lastEventMs >= timeout {
                    session.status = .idle(.atPrompt)
                    session.turnStartMs = nil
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
                let shouldPrune = session.closed || session.pid == 0 || !session.agent.singleSessionPerProcess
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
            guard let existing = sessions[key], existing.agent == agent, existing.pid == pid else { continue }
            if existing.status.isWaiting { continue }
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

    private func startNewTurn(on session: inout SessionRecord, at tsMs: Int64) {
        session.waitingQueue.removeAll()
        session.dismissedWait = nil
        session.heldTurn = nil
        session.preWait = nil
        session.turnStartMs = tsMs
        session.latestVerification = nil
        session.deniedCount = 0
        session.tasks.removeAll()
        session.status = .working(WorkingState(startedAtMs: tsMs))
    }

    /// Resumes an active turn after `.idle(.dismissed)` without wiping turnStartMs/verification/tasks;
    /// otherwise starts a clean new turn.
    private func resumeOrStartTurn(on session: inout SessionRecord, at tsMs: Int64) {
        if case .idle(.dismissed) = session.status, let existingStart = session.turnStartMs {
            session.status = .working(session.interruptedWork ?? WorkingState(startedAtMs: existingStart))
            session.preWait = nil
            return
        }
        startNewTurn(on: &session, at: tsMs)
    }

    private func finishTurn(
        on session: inout SessionRecord,
        failed: Bool,
        endedAtMs: Int64,
        summary: String,
        hasBackgroundWork: Bool
    ) {
        let duration: Int64? = session.turnStartMs.map { max(0, endedAtMs - $0) }
        let capturedSteps: [TurnStep]
        if case .working(let w) = session.status {
            capturedSteps = w.recentSteps
        } else {
            capturedSteps = session.interruptedWork?.recentSteps ?? []
        }
        session.waitingQueue.removeAll()
        session.heldTurn = nil
        session.preWait = nil
        session.turnStartMs = nil
        let outcome = TurnOutcome(
            failed: failed,
            endedAtMs: endedAtMs,
            durationMs: duration,
            summary: summary,
            prompt: session.currentPrompt ?? session.firstPrompt,
            verification: session.latestVerification,
            diffSummary: nil,
            deniedCount: session.deniedCount,
            hasBackgroundWork: hasBackgroundWork,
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
        case .idle(.dismissed) where session.interruptedWork != nil: break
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

    private func answerWaitIfMatching(on session: inout SessionRecord, speaker: String?, tool: String?, at tsMs: Int64) {
        guard !session.waitingQueue.isEmpty else { return }
        let before = session.waitingQueue.count
        session.waitingQueue.removeAll { wait in
            guard tsMs >= wait.raisedAtMs else { return false }
            if wait.subagentID != speaker { return false }
            if let waitTool = wait.tool, !waitTool.isEmpty, let runTool = tool, !runTool.isEmpty {
                return waitTool.caseInsensitiveCompare(runTool) == .orderedSame
            }
            return true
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
                summary: held.summary,
                hasBackgroundWork: held.hasBackgroundWork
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
    package static let longTurnThresholdMs: Int64 = 60_000

    private var knownWaits: [SessionKey: Int64] = [:]
    private var knownResults: [SessionKey: Int64] = [:]
    private var activeBatchIDs: [String: Set<SessionKey>] = [:]
    private var queuedDuringQuiet: [SessionKey: PendingBanner] = [:]
    private var initialized = false

    package init() {}

    package mutating func plan(
        projection: InboxProjection,
        settings: PulseSettings,
        frontmostSessionKey: SessionKey?,
        panelOpen: Bool,
        nowMs: Int64
    ) -> (post: [PendingBanner], withdrawIDs: [String]) {
        var currentWaits: [SessionKey: (InboxItem, WaitingPrompt)] = [:]
        var currentResults: [SessionKey: (InboxItem, TurnOutcome)] = [:]

        for item in projection.items {
            switch item.record.status {
            case .waiting(let w):
                currentWaits[item.record.key] = (item, w)
            case .ready(let o):
                currentResults[item.record.key] = (item, o)
            default:
                break
            }
        }

        if !initialized {
            initialized = true
            for (k, (_, w)) in currentWaits { knownWaits[k] = w.raisedAtMs }
            for (k, (_, o)) in currentResults { knownResults[k] = o.endedAtMs }
            return ([], [])
        }

        var withdraw: [String] = []
        for (k, ts) in knownWaits where currentWaits[k]?.1.raisedAtMs != ts {
            withdraw.append(Self.waitBannerID(key: k, tsMs: ts))
            knownWaits.removeValue(forKey: k)
            queuedDuringQuiet.removeValue(forKey: k)
        }
        for (k, ts) in knownResults where currentResults[k]?.1.endedAtMs != ts {
            withdraw.append(Self.resultBannerID(key: k, tsMs: ts))
            knownResults.removeValue(forKey: k)
            queuedDuringQuiet.removeValue(forKey: k)
        }
        // Withdraw any batch notification once all its constituent results have been seen.
        for (batchID, keys) in activeBatchIDs {
            if keys.allSatisfy({ currentResults[$0] == nil }) {
                withdraw.append(batchID)
                activeBatchIDs.removeValue(forKey: batchID)
            }
        }

        let quiet = settings.isQuiet(at: nowMs)
        var toPost: [PendingBanner] = []

        if !quiet && !queuedDuringQuiet.isEmpty {
            let pending = Array(queuedDuringQuiet.values)
            queuedDuringQuiet.removeAll()
            toPost.append(contentsOf: pending)
        }

        for (key, (item, wait)) in currentWaits {
            guard knownWaits[key] != wait.raisedAtMs else { continue }
            knownWaits[key] = wait.raisedAtMs
            if frontmostSessionKey == key { continue }
            let banner = PendingBanner(
                id: Self.waitBannerID(key: key, tsMs: wait.raisedAtMs),
                kind: .wait(key, item.record.agent, item.record.displayTitle, wait.kind, wait.prompt),
                sessionKey: key,
                isTimeSensitive: true
            )
            if quiet {
                queuedDuringQuiet[key] = banner
            } else {
                toPost.append(banner)
            }
        }

        let thresholdMs = Int64(max(0, settings.longTurnThresholdSec)) * 1000
        var newResults: [(SessionKey, InboxItem, TurnOutcome)] = []
        for (key, (item, outcome)) in currentResults {
            guard knownResults[key] != outcome.endedAtMs else { continue }
            knownResults[key] = outcome.endedAtMs
            guard settings.notifyLongTurns else { continue }
            if panelOpen || frontmostSessionKey == key { continue }
            let isLong = thresholdMs == 0 || (outcome.durationMs ?? 0) >= thresholdMs
            guard outcome.failed || isLong else { continue }
            newResults.append((key, item, outcome))
        }

        if newResults.count > 1 {
            let keys = newResults.map(\.0)
            let batchID = "pulse.batch.\(nowMs)"
            activeBatchIDs[batchID] = Set(keys)
            let banner = PendingBanner(
                id: batchID,
                kind: .resultBatch(count: newResults.count, keys: keys),
                sessionKey: nil,
                isTimeSensitive: newResults.contains { $0.2.failed }
            )
            if quiet {
                if let firstKey = keys.first { queuedDuringQuiet[firstKey] = banner }
            } else {
                toPost.append(banner)
            }
        } else if let (key, item, outcome) = newResults.first {
            let banner = PendingBanner(
                id: Self.resultBannerID(key: key, tsMs: outcome.endedAtMs),
                kind: .result(key, item.record.agent, item.record.displayTitle, outcome.failed, outcome.summary),
                sessionKey: key,
                isTimeSensitive: outcome.failed
            )
            if quiet {
                queuedDuringQuiet[key] = banner
            } else {
                toPost.append(banner)
            }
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
