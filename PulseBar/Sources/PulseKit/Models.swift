import CryptoKit
import Foundation

// MARK: - Agents

package enum AgentTier: String, Codable, Sendable {
    case tier1
    case tier2
}

package enum AgentID: String, CaseIterable, Codable, Hashable, Comparable, Sendable {
    case claude
    case codex
    case cursor
    case opencode
    case qwen
    case copilot
    case pi
    case droid

    package static func < (lhs: AgentID, rhs: AgentID) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    private var sortRank: Int {
        switch self {
        case .claude: 0
        case .codex: 1
        case .cursor: 2
        case .opencode: 3
        case .qwen: 4
        case .copilot: 5
        case .pi: 6
        case .droid: 7
        }
    }

    package var tier: AgentTier {
        switch self {
        case .claude, .codex, .cursor, .opencode: .tier1
        case .qwen, .copilot, .pi, .droid: .tier2
        }
    }

    package var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor / Grok Build" // renamed 2026-11-30; its folder and its hooks stay Cursor's
        case .opencode: "OpenCode"
        case .qwen: "Qwen Code"
        case .copilot: "Copilot CLI"
        case .pi: "Pi"
        case .droid: "Droid"
        }
    }

    package var shortName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        case .qwen: "Qwen"
        case .copilot: "Copilot"
        case .pi: "Pi"
        case .droid: "Droid"
        }
    }

    package var iconName: String { rawValue }

    /// Whether this agent can report genuine user-blocking prompts via hooks.
    package var reportsWaits: Bool {
        switch self {
        case .claude, .opencode, .qwen, .copilot, .pi, .droid: true
        case .codex, .cursor: false
        }
    }

    /// Whether one OS process runs at most one active conversation at a time.
    package var singleSessionPerProcess: Bool {
        switch self {
        case .claude, .codex, .copilot, .pi, .qwen: true
        case .cursor, .opencode, .droid: false
        }
    }

    package static func parse(_ raw: String) -> AgentID? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let direct = AgentID(rawValue: lower) { return direct }
        switch lower {
        case "claude-code", "claude_code": return .claude
        case "cursor-agent", "cursor_agent": return .cursor
        case "qwen-code", "qwen_code": return .qwen
        case "github-copilot", "copilot-cli": return .copilot
        case "factory", "factory-droid", "factory_droid": return .droid
        default: return nil
        }
    }
}

// MARK: - Session Identity

/// Typed, path-safe session key. Its `description` never exposes filesystem paths.
package struct SessionKey: Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
    package enum Scope: String, Codable, Hashable, Sendable {
        case session
        case folder
        case process
    }

    package let agent: AgentID
    package let scope: Scope
    package let identifier: String

    package init(agent: AgentID, sessionID: String, cwd: String = "") {
        self.agent = agent
        let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            self.scope = .session
            self.identifier = trimmed
        } else {
            self.scope = .folder
            let normalized = Self.normalizePath(cwd)
            self.identifier = Self.shortHash(normalized)
        }
    }

    package init(agent: AgentID, processID: Int32) {
        self.agent = agent
        self.scope = .process
        self.identifier = String(processID)
    }

    package init(agent: AgentID, scope: Scope, identifier: String) {
        self.agent = agent
        self.scope = scope
        self.identifier = identifier
    }

    package var description: String {
        switch scope {
        case .session: "\(agent.rawValue):s:\(identifier)"
        case .folder: "\(agent.rawValue):f:\(identifier)"
        case .process: "\(agent.rawValue):p:\(identifier)"
        }
    }

    package var shortDigest: String {
        Self.shortHash(description)
    }

    package static func < (lhs: SessionKey, rhs: SessionKey) -> Bool {
        if lhs.agent != rhs.agent { return lhs.agent < rhs.agent }
        if lhs.scope.rawValue != rhs.scope.rawValue { return lhs.scope.rawValue < rhs.scope.rawValue }
        return lhs.identifier < rhs.identifier
    }

    package static func normalizePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    package static func shortHash(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Unified 4-State Model

package enum WaitKind: String, Codable, Hashable, Sendable {
    case permission
    case question
    case input
}

package struct WaitingPrompt: Equatable, Hashable, Codable, Sendable {
    package var kind: WaitKind
    package var prompt: String
    package var tool: String?
    package var raisedAtMs: Int64
    package var subagentID: String?

    package init(
        kind: WaitKind,
        prompt: String,
        tool: String? = nil,
        raisedAtMs: Int64,
        subagentID: String? = nil
    ) {
        self.kind = kind
        self.prompt = prompt
        self.tool = tool
        self.raisedAtMs = raisedAtMs
        self.subagentID = subagentID
    }
}

package enum VerificationStatus: String, Codable, Hashable, Sendable {
    case passed
    case failed
    case ran
}

package struct VerificationSignal: Equatable, Hashable, Codable, Sendable {
    package var command: String
    package var status: VerificationStatus
    package var passed: Bool { status == .passed }
    package var summary: String?
    package var errorExcerpt: String?
    package var recordedAtMs: Int64

    package init(
        command: String,
        passed: Bool,
        summary: String? = nil,
        errorExcerpt: String? = nil,
        recordedAtMs: Int64
    ) {
        self.command = command
        self.status = passed ? .passed : .failed
        self.summary = summary
        self.errorExcerpt = errorExcerpt
        self.recordedAtMs = recordedAtMs
    }

    package init(
        command: String,
        status: VerificationStatus,
        summary: String? = nil,
        errorExcerpt: String? = nil,
        recordedAtMs: Int64
    ) {
        self.command = command
        self.status = status
        self.summary = summary
        self.errorExcerpt = errorExcerpt
        self.recordedAtMs = recordedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case command, status, passed, summary, errorExcerpt, recordedAtMs
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decode(String.self, forKey: .command)
        if let st = try c.decodeIfPresent(VerificationStatus.self, forKey: .status) {
            status = st
        } else {
            let legacyPassed = try c.decodeIfPresent(Bool.self, forKey: .passed) ?? false
            status = legacyPassed ? .passed : .failed
        }
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        errorExcerpt = try c.decodeIfPresent(String.self, forKey: .errorExcerpt)
        recordedAtMs = try c.decode(Int64.self, forKey: .recordedAtMs)
    }

    package func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(command, forKey: .command)
        try c.encode(status, forKey: .status)
        try c.encode(passed, forKey: .passed)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(errorExcerpt, forKey: .errorExcerpt)
        try c.encode(recordedAtMs, forKey: .recordedAtMs)
    }
}

package struct PlanProgress: Equatable, Hashable, Codable, Sendable {
    package var done: Int
    package var total: Int
    package var activeStep: String?

    package init(done: Int, total: Int, activeStep: String? = nil) {
        self.done = done
        self.total = total
        self.activeStep = activeStep
    }
}

package enum CommitState: String, Codable, Hashable, Sendable {
    case committed
    case uncommitted
    case mixed
    case none
}

package struct DiffSummary: Equatable, Hashable, Codable, Sendable {
    package var fileCount: Int
    package var additions: Int
    package var deletions: Int
    package var commitState: CommitState
    package var commitCount: Int
    package var sharedWith: [String]
    /// Something moved that these numbers do not hold (a submodule, another worktree, a hand-resolved merge):
    /// never to be read as "nothing else changed".
    package var incomplete: Bool
    /// Some files were changed before the turn as well, or nobody looked in time to say they were not: the numbers
    /// may hold more than this turn's work.
    package var mayHoldEarlier: Bool

    package init(
        fileCount: Int,
        additions: Int,
        deletions: Int,
        commitState: CommitState,
        commitCount: Int = 0,
        sharedWith: [String] = [],
        incomplete: Bool = false,
        mayHoldEarlier: Bool = false
    ) {
        self.fileCount = fileCount
        self.additions = additions
        self.deletions = deletions
        self.commitState = commitState
        self.commitCount = commitCount
        self.sharedWith = sharedWith
        self.incomplete = incomplete
        self.mayHoldEarlier = mayHoldEarlier
    }

    private enum CodingKeys: String, CodingKey {
        case fileCount, additions, deletions, commitState, commitCount, sharedWith, incomplete, mayHoldEarlier
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileCount = try c.decode(Int.self, forKey: .fileCount)
        additions = try c.decode(Int.self, forKey: .additions)
        deletions = try c.decode(Int.self, forKey: .deletions)
        commitState = try c.decode(CommitState.self, forKey: .commitState)
        commitCount = try c.decode(Int.self, forKey: .commitCount)
        sharedWith = try c.decode([String].self, forKey: .sharedWith)
        incomplete = try c.decodeIfPresent(Bool.self, forKey: .incomplete) ?? false
        mayHoldEarlier = try c.decodeIfPresent(Bool.self, forKey: .mayHoldEarlier) ?? false
    }

    package var hasChanges: Bool {
        fileCount > 0 || commitCount > 0
    }
}

package struct DiffFile: Equatable, Hashable, Codable, Sendable, Identifiable {
    package var id: String { path }
    package var path: String
    package var additions: Int
    package var deletions: Int
    package var isBinary: Bool
    package var isUntracked: Bool
    package var isDeleted: Bool
    /// It was already changed when the turn began: its numbers and text hold that as well.
    package var hadEarlierEdits: Bool

    package init(
        path: String,
        additions: Int,
        deletions: Int,
        isBinary: Bool = false,
        isUntracked: Bool = false,
        isDeleted: Bool = false,
        hadEarlierEdits: Bool = false
    ) {
        self.path = path
        self.additions = additions
        self.deletions = deletions
        self.isBinary = isBinary
        self.isUntracked = isUntracked
        self.isDeleted = isDeleted
        self.hadEarlierEdits = hadEarlierEdits
    }

    private enum CodingKeys: String, CodingKey {
        case path, additions, deletions, isBinary, isUntracked, isDeleted, hadEarlierEdits
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        additions = try c.decode(Int.self, forKey: .additions)
        deletions = try c.decode(Int.self, forKey: .deletions)
        isBinary = try c.decode(Bool.self, forKey: .isBinary)
        isUntracked = try c.decode(Bool.self, forKey: .isUntracked)
        isDeleted = try c.decode(Bool.self, forKey: .isDeleted)
        hadEarlierEdits = try c.decodeIfPresent(Bool.self, forKey: .hadEarlierEdits) ?? false
    }
}

/// What was already changed in a folder as a turn began.
package struct DirtyState: Equatable, Hashable, Codable, Sendable {
    package static let maxFiles = 5_000
    /// The texts kept, all together.
    package static let maxTextBytes = 8 * 1024 * 1024

    package var takenAtMs: Int64
    /// Path in the repository → what the file held ("" when it was deleted).
    package var files: [String: String]
    /// Path in the repository → mtime/ctime (ms) at snapshot time (or parent dir time when deleted).
    package var fileTimes: [String: Int64]?
    /// The commit the folder was at.
    package var head: String?
    /// What those files said, so that what the turn adds can be told from what was there. In memory alone: a turn
    /// that Pulse was restarted in does without.
    package var texts: Texts?

    package final class Texts: Sendable, Hashable {
        package let byPath: [String: Data]
        package init(_ byPath: [String: Data]) { self.byPath = byPath }
        package static func == (a: Texts, b: Texts) -> Bool { a === b }
        package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
    }

    private enum CodingKeys: String, CodingKey { case takenAtMs, files, fileTimes, head }

    package init(
        takenAtMs: Int64,
        files: [String: String],
        fileTimes: [String: Int64]? = nil,
        head: String? = nil,
        texts: [String: Data] = [:]
    ) {
        self.takenAtMs = takenAtMs
        self.files = files
        self.fileTimes = fileTimes
        self.head = head
        self.texts = texts.isEmpty ? nil : Texts(texts)
    }
}

package struct TurnCommit: Equatable, Hashable, Codable, Sendable, Identifiable {
    package var id: String { sha }
    package var sha: String
    package var subject: String

    package init(sha: String, subject: String) {
        self.sha = sha
        self.subject = subject
    }
}

package struct WorktreeCollision: Equatable, Hashable, Codable, Sendable, Identifiable {
    package var id: String { "\(worktreePath)#\(agent)" }
    package var agent: String
    package var branch: String?
    package var worktreePath: String
    package var files: [String]

    package init(agent: String, branch: String?, worktreePath: String, files: [String]) {
        self.agent = agent
        self.branch = branch
        self.worktreePath = worktreePath
        self.files = files
    }
}

package struct TurnDiff: Equatable, Codable, Sendable {
    package var repoRoot: String
    package var branch: String?
    package var summary: DiffSummary
    package var files: [DiffFile]
    package var unifiedPatch: String
    package var truncated: Bool
    package var capturedAtMs: Int64
    package var worktreeCollisions: [WorktreeCollision]
    package var commits: [TurnCommit]

    package init(
        repoRoot: String,
        branch: String?,
        summary: DiffSummary,
        files: [DiffFile],
        unifiedPatch: String,
        truncated: Bool = false,
        capturedAtMs: Int64,
        worktreeCollisions: [WorktreeCollision] = [],
        commits: [TurnCommit] = []
    ) {
        self.repoRoot = repoRoot
        self.branch = branch
        self.summary = summary
        self.files = files
        self.unifiedPatch = unifiedPatch
        self.truncated = truncated
        self.capturedAtMs = capturedAtMs
        self.worktreeCollisions = worktreeCollisions
        self.commits = commits
    }

    private enum CodingKeys: String, CodingKey {
        case repoRoot, branch, summary, files, unifiedPatch, truncated, capturedAtMs, worktreeCollisions, commits
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repoRoot = try c.decode(String.self, forKey: .repoRoot)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        summary = try c.decode(DiffSummary.self, forKey: .summary)
        files = try c.decode([DiffFile].self, forKey: .files)
        unifiedPatch = try c.decode(String.self, forKey: .unifiedPatch)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        capturedAtMs = try c.decode(Int64.self, forKey: .capturedAtMs)
        worktreeCollisions = try c.decodeIfPresent([WorktreeCollision].self, forKey: .worktreeCollisions) ?? []
        commits = try c.decodeIfPresent([TurnCommit].self, forKey: .commits) ?? []
    }
}

package struct TurnOutcome: Equatable, Hashable, Codable, Sendable {
    package var failed: Bool
    package var endedAtMs: Int64
    package var durationMs: Int64?
    package var summary: String
    package var prompt: String?
    package var verification: VerificationSignal?
    package var diffSummary: DiffSummary?
    package var steps: [TurnStep]

    package init(
        failed: Bool,
        endedAtMs: Int64,
        durationMs: Int64? = nil,
        summary: String,
        prompt: String? = nil,
        verification: VerificationSignal? = nil,
        diffSummary: DiffSummary? = nil,
        steps: [TurnStep] = []
    ) {
        self.failed = failed
        self.endedAtMs = endedAtMs
        self.durationMs = durationMs
        self.summary = summary
        self.prompt = prompt
        self.verification = verification
        self.diffSummary = diffSummary
        self.steps = steps
    }

    private enum CodingKeys: String, CodingKey {
        case failed, endedAtMs, durationMs, summary, prompt, verification, diffSummary, steps
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        failed = try c.decode(Bool.self, forKey: .failed)
        endedAtMs = try c.decode(Int64.self, forKey: .endedAtMs)
        durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs)
        summary = try c.decode(String.self, forKey: .summary)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        verification = try c.decodeIfPresent(VerificationSignal.self, forKey: .verification)
        diffSummary = try c.decodeIfPresent(DiffSummary.self, forKey: .diffSummary)
        steps = try c.decodeIfPresent([TurnStep].self, forKey: .steps) ?? []
    }
}

extension TurnOutcome {
    /// When the turn began; nil when Pulse did not hear it start.
    package var startedAtMs: Int64? { durationMs.map { endedAtMs - $0 } }
}

/// One session's stretch of work in one folder; a turn going on has no end.
package struct WorkStretch: Equatable, Sendable {
    package var key: SessionKey
    package var agent: AgentID
    package var cwd: String
    package var startMs: Int64
    package var endMs: Int64?
    /// A result nobody has looked at.
    package var unseen: Bool
    /// What was already changed in its folder as it began; nil when nobody looked in time.
    package var start: DirtyState?
    /// Folders its steps named: some may be in another repository.
    package var folders: [String]
    /// When set aside by a queued prompt, the live session key this stretch came from.
    package var sourceKey: SessionKey?

    package var originKey: SessionKey { sourceKey ?? key }

    package init(
        key: SessionKey, agent: AgentID, cwd: String, startMs: Int64, endMs: Int64? = nil, unseen: Bool = false,
        start: DirtyState? = nil, folders: [String] = [], sourceKey: SessionKey? = nil
    ) {
        self.key = key
        self.agent = agent
        self.cwd = cwd
        self.startMs = startMs
        self.endMs = endMs
        self.unseen = unseen
        self.start = start
        self.folders = folders
        self.sourceKey = sourceKey
    }

    /// The two stretches share a moment.
    package func meets(_ other: WorkStretch) -> Bool {
        startMs <= other.endMs ?? .max && other.startMs <= endMs ?? .max
    }
}

package struct TurnStep: Equatable, Hashable, Codable, Sendable, Identifiable {
    package var id: String { "\(tsMs)-\(seq)-\(tool)" }
    package var seq: Int
    package var tool: String
    package var target: String
    package var isError: Bool
    package var completed: Bool
    package var tsMs: Int64
    package var durationMs: Int64?
    package var errorDetail: String?

    package init(
        seq: Int = 0,
        tool: String,
        target: String = "",
        isError: Bool = false,
        completed: Bool = true,
        tsMs: Int64,
        durationMs: Int64? = nil,
        errorDetail: String? = nil
    ) {
        self.seq = seq
        self.tool = tool
        self.target = target
        self.isError = isError
        self.completed = completed
        self.tsMs = tsMs
        self.durationMs = durationMs
        self.errorDetail = errorDetail
    }

    private enum CodingKeys: String, CodingKey {
        case seq, tool, target, isError, completed, tsMs, durationMs, errorDetail
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        tool = try c.decode(String.self, forKey: .tool)
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? true
        tsMs = try c.decode(Int64.self, forKey: .tsMs)
        durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs)
        errorDetail = try c.decodeIfPresent(String.self, forKey: .errorDetail)
    }
}

package struct ReviewedTurn: Equatable, Hashable, Codable, Sendable, Identifiable {
    package var id: String { "\(key.description)#\(reviewedAtMs)" }
    package var key: SessionKey
    package var agent: AgentID
    package var title: String
    package var projectName: String?
    package var cwd: String
    package var branch: String?
    package var outcome: TurnOutcome
    package var reviewedAtMs: Int64

    package init(
        key: SessionKey,
        agent: AgentID,
        title: String,
        projectName: String?,
        cwd: String,
        branch: String?,
        outcome: TurnOutcome,
        reviewedAtMs: Int64
    ) {
        self.key = key
        self.agent = agent
        self.title = title
        self.projectName = projectName
        self.cwd = cwd
        self.branch = branch
        self.outcome = outcome
        self.reviewedAtMs = reviewedAtMs
    }
}

package struct WorkingState: Equatable, Hashable, Codable, Sendable {
    package static let maxRecentSteps = 12

    package var startedAtMs: Int64
    package var currentTool: String?
    package var currentTarget: String?
    package var plan: PlanProgress?
    package var recentSteps: [TurnStep]
    package var nextStepSeq: Int

    package init(
        startedAtMs: Int64,
        currentTool: String? = nil,
        currentTarget: String? = nil,
        plan: PlanProgress? = nil,
        recentSteps: [TurnStep] = [],
        nextStepSeq: Int = 0
    ) {
        self.startedAtMs = startedAtMs
        self.currentTool = currentTool
        self.currentTarget = currentTarget
        self.plan = plan
        self.recentSteps = recentSteps
        self.nextStepSeq = nextStepSeq
    }

    private enum CodingKeys: String, CodingKey {
        case startedAtMs, currentTool, currentTarget, plan, recentSteps, nextStepSeq
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAtMs = try c.decode(Int64.self, forKey: .startedAtMs)
        currentTool = try c.decodeIfPresent(String.self, forKey: .currentTool)
        currentTarget = try c.decodeIfPresent(String.self, forKey: .currentTarget)
        plan = try c.decodeIfPresent(PlanProgress.self, forKey: .plan)
        recentSteps = try c.decodeIfPresent([TurnStep].self, forKey: .recentSteps) ?? []
        nextStepSeq = try c.decodeIfPresent(Int.self, forKey: .nextStepSeq) ?? recentSteps.count
    }

    package mutating func recordStep(
        tool: String,
        target: String,
        isError: Bool,
        completed: Bool,
        tsMs: Int64,
        durationMs: Int64? = nil,
        errorDetail: String? = nil
    ) {
        let cleanTool = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTool.isEmpty else { return }
        // Upgrade an in-flight matching step in place when PostToolUse completes it.
        if let last = recentSteps.last, !last.completed, last.tool.caseInsensitiveCompare(cleanTool) == .orderedSame {
            let computedDuration = durationMs ?? max(0, tsMs - last.tsMs)
            recentSteps[recentSteps.count - 1] = TurnStep(
                seq: last.seq,
                tool: cleanTool,
                target: target.isEmpty ? last.target : target,
                isError: isError,
                completed: completed,
                tsMs: tsMs,
                durationMs: computedDuration > 0 ? computedDuration : durationMs,
                errorDetail: errorDetail
            )
        } else {
            nextStepSeq += 1
            let step = TurnStep(
                seq: nextStepSeq,
                tool: cleanTool,
                target: target,
                isError: isError,
                completed: completed,
                tsMs: tsMs,
                durationMs: durationMs,
                errorDetail: errorDetail
            )
            recentSteps.append(step)
            if recentSteps.count > Self.maxRecentSteps {
                recentSteps.removeFirst(recentSteps.count - Self.maxRecentSteps)
            }
        }
    }
}

package enum IdleReason: String, Codable, Hashable, Sendable {
    case atPrompt
    case dismissed
    case discovered
}

/// The single unified session status used across kernel, store, CLI, and UI.
package enum SessionStatus: Equatable, Hashable, Codable, Sendable {
    case waiting(WaitingPrompt)
    case ready(TurnOutcome)
    case working(WorkingState)
    case idle(IdleReason)

    package var priority: Int {
        switch self {
        case .waiting: 0
        case .ready(let outcome): outcome.failed ? 1 : 2
        case .working: 3
        case .idle(.atPrompt), .idle(.dismissed): 4
        case .idle(.discovered): 5
        }
    }

    package var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }

    package var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    package var isWorking: Bool {
        if case .working = self { return true }
        return false
    }

    package var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    package var isQuiet: Bool {
        isIdle
    }
}

/// Clean 3-tier menu bar lamp (plus quiet outline).
package enum LampState: Equatable, Hashable, Codable, Sendable {
    case needsYou(count: Int, oldestWaitMs: Int64?)
    case ready(count: Int, hasFailure: Bool)
    case active(count: Int)
    case quiet
}

// MARK: - Landing Handle

package struct LandingHandle: Equatable, Hashable, Codable, Sendable {
    package var detached: Bool
    package var tmuxPane: String?
    package var tmuxSocket: String?
    package var zellijPane: String?
    package var zellijSession: String?
    package var weztermPane: String?
    package var weztermSocket: String?
    package var kittyWindow: String?
    package var kittySocket: String?
    package var itermSessionID: String?
    package var warpFocusURL: String?
    package var tty: String?
    package var termProgram: String?
    package var hostBundleID: String?
    package var attachID: String?
    package var conversationURL: String?

    package init(
        detached: Bool = false,
        tmuxPane: String? = nil,
        tmuxSocket: String? = nil,
        zellijPane: String? = nil,
        zellijSession: String? = nil,
        weztermPane: String? = nil,
        weztermSocket: String? = nil,
        kittyWindow: String? = nil,
        kittySocket: String? = nil,
        itermSessionID: String? = nil,
        warpFocusURL: String? = nil,
        tty: String? = nil,
        termProgram: String? = nil,
        hostBundleID: String? = nil,
        attachID: String? = nil,
        conversationURL: String? = nil
    ) {
        self.detached = detached
        self.tmuxPane = tmuxPane
        self.tmuxSocket = tmuxSocket
        self.zellijPane = zellijPane
        self.zellijSession = zellijSession
        self.weztermPane = weztermPane
        self.weztermSocket = weztermSocket
        self.kittyWindow = kittyWindow
        self.kittySocket = kittySocket
        self.itermSessionID = itermSessionID
        self.warpFocusURL = warpFocusURL
        self.tty = tty
        self.termProgram = termProgram
        self.hostBundleID = hostBundleID
        self.attachID = attachID
        self.conversationURL = conversationURL
    }

    package var isEmpty: Bool {
        tmuxPane == nil && zellijPane == nil && weztermPane == nil && kittyWindow == nil
            && itermSessionID == nil && warpFocusURL == nil && tty == nil
            && termProgram == nil && hostBundleID == nil && attachID == nil
            && conversationURL == nil
    }

    /// After a session's process exits, strip volatile IDs (tty, tmux/zellij/wezterm/kitty panes)
    /// that can be recycled by a later terminal, keeping globally unique IDs and host info.
    package func afterExit() -> LandingHandle {
        LandingHandle(
            detached: detached,
            itermSessionID: itermSessionID,
            warpFocusURL: warpFocusURL,
            termProgram: termProgram,
            hostBundleID: hostBundleID,
            attachID: attachID,
            conversationURL: conversationURL
        )
    }

    package func merged(with fallback: LandingHandle) -> LandingHandle {
        if detached {
            return LandingHandle(
                detached: true,
                hostBundleID: hostBundleID ?? fallback.hostBundleID,
                attachID: attachID ?? fallback.attachID,
                conversationURL: conversationURL ?? fallback.conversationURL
            )
        }
        return LandingHandle(
            detached: false,
            tmuxPane: tmuxPane ?? fallback.tmuxPane,
            tmuxSocket: tmuxSocket ?? fallback.tmuxSocket,
            zellijPane: zellijPane ?? fallback.zellijPane,
            zellijSession: zellijSession ?? fallback.zellijSession,
            weztermPane: weztermPane ?? fallback.weztermPane,
            weztermSocket: weztermSocket ?? fallback.weztermSocket,
            kittyWindow: kittyWindow ?? fallback.kittyWindow,
            kittySocket: kittySocket ?? fallback.kittySocket,
            itermSessionID: itermSessionID ?? fallback.itermSessionID,
            warpFocusURL: warpFocusURL ?? fallback.warpFocusURL,
            tty: tty ?? fallback.tty,
            termProgram: termProgram ?? fallback.termProgram,
            hostBundleID: hostBundleID ?? fallback.hostBundleID,
            attachID: attachID ?? fallback.attachID,
            conversationURL: conversationURL ?? fallback.conversationURL
        )
    }
}

// MARK: - Event Protocol (NDJSON / SQLite)

package enum EventKind: String, Codable, Hashable, Sendable {
    case start
    case working
    case tool
    case status
    case permission
    case question
    case input
    case done
    case turn
    case failed
    case stopped
    case idle
    case title
    case dismiss
    case seen
    case restore
    case archive
    case end
    case ignored

    package var waitKind: WaitKind? {
        switch self {
        case .permission: .permission
        case .question: .question
        case .input: .input
        default: nil
        }
    }
}

package enum EndReason: String, Codable, Hashable, Sendable {
    case clear
    case logout
    case exitAtPrompt
    case quit
    case closed
    case archived
    case error
    case unknown

    /// Reasons that prove the person themselves ended the session at its prompt.
    package var isPersonInitiated: Bool {
        switch self {
        case .clear, .logout, .exitAtPrompt, .quit, .archived: true
        case .closed, .error, .unknown: false
        }
    }

    package static func parse(_ raw: String?) -> EndReason {
        guard let raw else { return .unknown }
        switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "clear", "/clear", "new", "/new": return .clear
        case "logout", "signout": return .logout
        case "prompt_input_exit", "exit", "user_exit": return .exitAtPrompt
        case "quit", "user_quit": return .quit
        case "archived", "archive": return .archived
        case "closed", "close", "other": return .closed
        case "error", "crash": return .error
        default: return .unknown
        }
    }
}

package struct EventMeta: Equatable, Hashable, Codable, Sendable {
    package var plan: PlanProgress?
    package var taskID: String?
    package var taskStatus: String?
    package var endReason: EndReason?
    package var sessionName: String?
    package var callerSessionID: String?
    package var durationMs: Int64?
    package var errorDetail: String?
    package var exitCodeKnown: Bool?

    package init(
        plan: PlanProgress? = nil,
        taskID: String? = nil,
        taskStatus: String? = nil,
        endReason: EndReason? = nil,
        sessionName: String? = nil,
        callerSessionID: String? = nil,
        durationMs: Int64? = nil,
        errorDetail: String? = nil,
        exitCodeKnown: Bool? = nil
    ) {
        self.plan = plan
        self.taskID = taskID
        self.taskStatus = taskStatus
        self.endReason = endReason
        self.sessionName = sessionName
        self.callerSessionID = callerSessionID
        self.durationMs = durationMs
        self.errorDetail = errorDetail
        self.exitCodeKnown = exitCodeKnown
    }

    private enum CodingKeys: String, CodingKey {
        case plan, taskID, taskStatus, endReason, sessionName, callerSessionID, durationMs, errorDetail, exitCodeKnown
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan = try c.decodeIfPresent(PlanProgress.self, forKey: .plan)
        taskID = try c.decodeIfPresent(String.self, forKey: .taskID)
        taskStatus = try c.decodeIfPresent(String.self, forKey: .taskStatus)
        endReason = try c.decodeIfPresent(EndReason.self, forKey: .endReason)
        sessionName = try c.decodeIfPresent(String.self, forKey: .sessionName)
        callerSessionID = try c.decodeIfPresent(String.self, forKey: .callerSessionID)
        durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs)
        errorDetail = try c.decodeIfPresent(String.self, forKey: .errorDetail)
        exitCodeKnown = try c.decodeIfPresent(Bool.self, forKey: .exitCodeKnown)
    }

    package var isEmpty: Bool {
        plan == nil && taskID == nil && taskStatus == nil && endReason == nil && sessionName == nil && callerSessionID == nil
            && durationMs == nil && errorDetail == nil && exitCodeKnown == nil
    }
}

package struct PulseEvent: Equatable, Codable, Sendable {
    package var seq: Int64
    package var tsMs: Int64
    package var agent: AgentID
    package var kind: EventKind
    package var eventName: String
    package var sessionID: String
    package var subagentID: String?
    package var cwd: String
    package var pid: Int32
    package var landing: LandingHandle
    package var tool: String?
    package var isError: Bool
    package var meta: EventMeta
    package var message: String

    package init(
        seq: Int64 = 0,
        tsMs: Int64,
        agent: AgentID,
        kind: EventKind,
        eventName: String,
        sessionID: String = "",
        subagentID: String? = nil,
        cwd: String = "",
        pid: Int32 = 0,
        landing: LandingHandle = LandingHandle(),
        tool: String? = nil,
        isError: Bool = false,
        meta: EventMeta = EventMeta(),
        message: String = ""
    ) {
        self.seq = seq
        self.tsMs = tsMs
        self.agent = agent
        self.kind = kind
        self.eventName = eventName
        self.sessionID = sessionID
        self.subagentID = subagentID
        self.cwd = cwd
        self.pid = pid
        self.landing = landing
        self.tool = tool
        self.isError = isError
        self.meta = meta
        self.message = message
    }

    package var sessionKey: SessionKey {
        SessionKey(agent: agent, sessionID: sessionID, cwd: cwd)
    }
}

// MARK: - Settings

package enum ShortcutPreset: String, CaseIterable, Codable, Sendable {
    case ctrlOptCmdP
    case optCmdP
    case ctrlOptSpace

    package var label: String {
        switch self {
        case .ctrlOptCmdP: "⌃⌥⌘P"
        case .optCmdP: "⌥⌘P"
        case .ctrlOptSpace: "⌃⌥Space"
        }
    }
}

package struct CustomShortcut: Equatable, Hashable, Codable, Sendable {
    package var keyCode: UInt32
    package var carbonModifiers: UInt32
    package var displayLabel: String

    package init(keyCode: UInt32, carbonModifiers: UInt32, displayLabel: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.displayLabel = displayLabel
    }
}

package struct PulseSettings: Equatable, Codable, Sendable {
    package var shortcutEnabled: Bool
    package var shortcut: ShortcutPreset
    package var customShortcut: CustomShortcut?
    package var notifyLongTurns: Bool
    package var longTurnThresholdSec: Int
    package var notifySound: Bool
    package var notifyFailureSound: Bool
    package var quietUntilMs: Int64
    package var dismissedSetup: Bool
    package var transcriptEnrichment: Bool
    package var panelPinned: Bool
    package var workbenchPinned: Bool
    package var preferredEditorBundle: String
    package var groupByProject: Bool
    /// Pulse has shown itself once.
    package var greeted: Bool

    package init(
        shortcutEnabled: Bool = true,
        shortcut: ShortcutPreset = .ctrlOptCmdP,
        customShortcut: CustomShortcut? = nil,
        notifyLongTurns: Bool = true,
        longTurnThresholdSec: Int = 60,
        notifySound: Bool = true,
        notifyFailureSound: Bool = true,
        quietUntilMs: Int64 = 0,
        dismissedSetup: Bool = false,
        transcriptEnrichment: Bool = true,
        panelPinned: Bool = false,
        workbenchPinned: Bool = false,
        preferredEditorBundle: String = "",
        groupByProject: Bool = false,
        greeted: Bool = false
    ) {
        self.shortcutEnabled = shortcutEnabled
        self.shortcut = shortcut
        self.customShortcut = customShortcut
        self.notifyLongTurns = notifyLongTurns
        self.longTurnThresholdSec = longTurnThresholdSec
        self.notifySound = notifySound
        self.notifyFailureSound = notifyFailureSound
        self.quietUntilMs = quietUntilMs
        self.dismissedSetup = dismissedSetup
        self.transcriptEnrichment = transcriptEnrichment
        self.panelPinned = panelPinned
        self.workbenchPinned = workbenchPinned
        self.preferredEditorBundle = preferredEditorBundle
        self.groupByProject = groupByProject
        self.greeted = greeted
    }

    private enum CodingKeys: String, CodingKey {
        case shortcutEnabled, shortcut, customShortcut, notifyLongTurns, longTurnThresholdSec,
             notifySound, notifyFailureSound, quietUntilMs, dismissedSetup, transcriptEnrichment,
             panelPinned, workbenchPinned, preferredEditorBundle, groupByProject, greeted
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shortcutEnabled = try c.decodeIfPresent(Bool.self, forKey: .shortcutEnabled) ?? true
        shortcut = try c.decodeIfPresent(ShortcutPreset.self, forKey: .shortcut) ?? .ctrlOptCmdP
        customShortcut = try c.decodeIfPresent(CustomShortcut.self, forKey: .customShortcut)
        notifyLongTurns = try c.decodeIfPresent(Bool.self, forKey: .notifyLongTurns) ?? true
        longTurnThresholdSec = try c.decodeIfPresent(Int.self, forKey: .longTurnThresholdSec) ?? 60
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .notifySound) {
            notifySound = b
        } else if let s = try? c.decodeIfPresent(String.self, forKey: .notifySound) {
            notifySound = (s != "none" && !s.isEmpty)
        } else {
            notifySound = true
        }
        notifyFailureSound = try c.decodeIfPresent(Bool.self, forKey: .notifyFailureSound) ?? true
        quietUntilMs = try c.decodeIfPresent(Int64.self, forKey: .quietUntilMs) ?? 0
        dismissedSetup = try c.decodeIfPresent(Bool.self, forKey: .dismissedSetup) ?? false
        transcriptEnrichment = try c.decodeIfPresent(Bool.self, forKey: .transcriptEnrichment) ?? true
        panelPinned = try c.decodeIfPresent(Bool.self, forKey: .panelPinned) ?? false
        workbenchPinned = try c.decodeIfPresent(Bool.self, forKey: .workbenchPinned) ?? false
        preferredEditorBundle = try c.decodeIfPresent(String.self, forKey: .preferredEditorBundle) ?? ""
        groupByProject = try c.decodeIfPresent(Bool.self, forKey: .groupByProject) ?? false
        greeted = try c.decodeIfPresent(Bool.self, forKey: .greeted) ?? false
    }

    package func isQuiet(at nowMs: Int64) -> Bool {
        quietUntilMs > nowMs
    }

    package static func load(from directory: URL) -> PulseSettings {
        (try? Data(contentsOf: directory.appendingPathComponent("settings.json")))
            .flatMap { try? JSONDecoder().decode(PulseSettings.self, from: $0) } ?? PulseSettings()
    }
}
