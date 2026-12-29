import Foundation
import PulseKit
import Testing

@Suite("SessionReducer & NotificationPlanner")
struct SessionReducerTests {
    @Test("Complete turn lifecycle: working -> verification signal -> ready -> seen")
    func happyPathTurnWithVerification() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000

        book.apply(PulseEvent(
            tsMs: t0,
            agent: .claude,
            kind: .working,
            eventName: "UserPromptSubmit",
            sessionID: "s1",
            cwd: "/tmp/app",
            pid: 100,
            message: "Fix login crash"
        ))
        book.apply(PulseEvent(
            tsMs: t0 + 5_000,
            agent: .claude,
            kind: .tool,
            eventName: "PostToolUse",
            sessionID: "s1",
            cwd: "/tmp/app",
            pid: 100,
            tool: "Bash",
            isError: false,
            message: "swift test --filter AuthTests"
        ))
        book.apply(PulseEvent(
            tsMs: t0 + 130_000,
            agent: .claude,
            kind: .turn,
            eventName: "Stop",
            sessionID: "s1",
            cwd: "/tmp/app",
            pid: 100,
            message: "Fixed the crash and added regression tests."
        ))

        let proj = book.project(nowMs: t0 + 131_000)
        #expect(proj.lamp == .ready(count: 1, hasFailure: false))
        #expect(proj.items.count == 1)

        let rec = proj.items[0].record
        #expect(rec.displayTitle == "Fix login crash")
        guard case .ready(let outcome) = rec.status else {
            Issue.record("expected .ready status")
            return
        }
        #expect(!outcome.failed)
        #expect(outcome.durationMs == 130_000)
        #expect(outcome.verification?.command == "swift test")
        #expect(outcome.verification?.passed == true)

        // Marking seen transitions back to idle.
        book.apply(PulseEvent(tsMs: t0 + 135_000, agent: .claude, kind: .seen, eventName: "pulse.seen", sessionID: "s1", cwd: "/tmp/app"))
        let afterSeen = book.project(nowMs: t0 + 136_000)
        #expect(afterSeen.lamp == .quiet)
        #expect(afterSeen.readyCount == 0)
    }

    @Test("No Fake Waits: Codex and Cursor never raise red waiting state")
    func noFakeWaitsForNonReportingAgents() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000
        book.apply(PulseEvent(tsMs: t0, agent: .codex, kind: .working, eventName: "UserPromptSubmit", sessionID: "c1", cwd: "/tmp/p", message: "Refactor"))
        book.apply(PulseEvent(tsMs: t0 + 1000, agent: .codex, kind: .permission, eventName: "PermissionRequest", sessionID: "c1", cwd: "/tmp/p", message: "Bash: ls"))

        let proj = book.project(nowMs: t0 + 2000)
        #expect(proj.waitingCount == 0)
        #expect(proj.workingCount == 1)
    }

    @Test("Subagent isolation: subagent never answers main wait or ends main turn")
    func subagentIsolation() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000
        book.apply(PulseEvent(tsMs: t0, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "s1", cwd: "/tmp/p", message: "Main task"))
        book.apply(PulseEvent(tsMs: t0 + 1000, agent: .claude, kind: .permission, eventName: "PermissionRequest", sessionID: "s1", cwd: "/tmp/p", tool: "Bash", message: "Bash: rm -rf build"))

        // Subagent tool and SubagentStop must NOT clear main wait or finish main turn.
        book.apply(PulseEvent(tsMs: t0 + 2000, agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "s1", subagentID: "sub-1", cwd: "/tmp/p", tool: "Bash", message: "ls"))
        book.apply(PulseEvent(tsMs: t0 + 3000, agent: .claude, kind: .turn, eventName: "SubagentStop", sessionID: "s1", subagentID: "sub-1", cwd: "/tmp/p"))

        let mid = book.project(nowMs: t0 + 4000)
        #expect(mid.waitingCount == 1)

        // Main agent running the approved tool clears the wait.
        book.apply(PulseEvent(tsMs: t0 + 5000, agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "s1", cwd: "/tmp/p", tool: "Bash", message: "rm -rf build"))
        let after = book.project(nowMs: t0 + 6000)
        #expect(after.waitingCount == 0)
        #expect(after.workingCount == 1)
    }

    @Test("Unseen result survives process exit and non-person end, but leaves on user /clear")
    func unseenResultSurvivalRules() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000
        let handle = LandingHandle(tmuxPane: "%5", itermSessionID: "w0t1p0:UUID", tty: "/dev/ttys003", hostBundleID: "com.googlecode.iterm2")

        book.apply(PulseEvent(tsMs: t0, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "s1", cwd: "/tmp/p", pid: 777, landing: handle, message: "Ship it"))
        book.apply(PulseEvent(tsMs: t0 + 5000, agent: .claude, kind: .turn, eventName: "Stop", sessionID: "s1", cwd: "/tmp/p", pid: 777, message: "Shipped!"))

        // Process exits -> unseen result stays, volatile tty/tmux stripped, iTerm UUID preserved!
        book.markProcessExited(pid: 777)
        let afterExit = book.project(nowMs: t0 + 6000)
        #expect(afterExit.readyCount == 1)
        let kept = afterExit.items[0].record
        #expect(kept.closed == true)
        #expect(kept.pid == 0)
        #expect(kept.landing.tmuxPane == nil)
        #expect(kept.landing.tty == nil)
        #expect(kept.landing.itermSessionID == "w0t1p0:UUID")

        // Second session ended by user `/clear` leaves immediately even with a result.
        book.apply(PulseEvent(tsMs: t0 + 7000, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "s2", cwd: "/tmp/p", pid: 888, message: "Test"))
        book.apply(PulseEvent(tsMs: t0 + 8000, agent: .claude, kind: .turn, eventName: "Stop", sessionID: "s2", cwd: "/tmp/p", pid: 888, message: "Done"))
        book.apply(PulseEvent(tsMs: t0 + 9000, agent: .claude, kind: .end, eventName: "SessionEnd", sessionID: "s2", cwd: "/tmp/p", pid: 888, meta: EventMeta(endReason: .clear)))

        let afterClear = book.project(nowMs: t0 + 10_000)
        #expect(afterClear.items.count == 1)
        #expect(afterClear.items[0].record.sessionID == "s1")
        #expect(book.reviewedHistory.map(\.outcome.summary) == ["Done"], "the result is still found in history")
    }

    @Test("Dismissed wait ignores 20s echo; NotificationPlanner suppresses baseline and catches up after quiet")
    func dismissedEchoAndNotificationPlanner() {
        var book = SessionBook()
        var planner = NotificationPlanner()
        let t0: Int64 = 1_700_000_000_000

        // Launch baseline: existing wait does NOT post a banner.
        book.apply(PulseEvent(tsMs: t0, agent: .claude, kind: .permission, eventName: "PermissionRequest", sessionID: "s0", cwd: "/tmp/p", message: "Bash: old"))
        let baseProj = book.project(nowMs: t0 + 100)
        let basePlan = planner.plan(projection: baseProj, settings: PulseSettings(), frontmostSessionKey: nil, panelOpen: false, nowMs: t0 + 100)
        #expect(basePlan.post.isEmpty)

        // Dismiss s0 -> echo within 20s is ignored.
        book.apply(PulseEvent(tsMs: t0 + 1000, agent: .claude, kind: .dismiss, eventName: "pulse.dismiss", sessionID: "s0", cwd: "/tmp/p"))
        book.apply(PulseEvent(tsMs: t0 + 6000, agent: .claude, kind: .permission, eventName: "Notification", sessionID: "s0", cwd: "/tmp/p", message: "Claude needs your permission"))
        #expect(book.project(nowMs: t0 + 7000).waitingCount == 0)

        // New wait during quiet mode is held, then delivered when quiet ends!
        let quietSettings = PulseSettings(quietUntilMs: t0 + 60_000)
        book.apply(PulseEvent(tsMs: t0 + 10_000, agent: .claude, kind: .permission, eventName: "PermissionRequest", sessionID: "s1", cwd: "/tmp/p", message: "Bash: deploy"))
        let duringQuiet = planner.plan(projection: book.project(nowMs: t0 + 11_000), settings: quietSettings, frontmostSessionKey: nil, panelOpen: false, nowMs: t0 + 11_000)
        #expect(duringQuiet.post.isEmpty)

        let afterQuiet = planner.plan(projection: book.project(nowMs: t0 + 65_000), settings: quietSettings, frontmostSessionKey: nil, panelOpen: false, nowMs: t0 + 65_000)
        #expect(afterQuiet.post.count == 1)
    }

    @Test("TurnText preserves both head and tail when truncating long responses")
    func turnTextNeverCutsTail() {
        let head = "First summary sentence about refactoring."
        let middle = String(repeating: "middle line content\n", count: 400)
        let tail = "Two tests still fail — should I relax the timeout?"
        let full = "\(head)\n\(middle)\n\(tail)"

        let preserved = TurnText.preserveHeadAndTail(full, maxBytes: 512)
        #expect(preserved.utf8.count <= 512)
        #expect(preserved.contains("First summary sentence"))
        #expect(preserved.contains("should I relax the timeout?"))
    }

    @Test("WorkingState records a bounded 12-step execution trail and upgrades in-flight steps")
    func liveTwelveStepExecutionTrail() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000

        book.apply(PulseEvent(tsMs: t0, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "trail-1", cwd: "/tmp/p", message: "Refactor"))
        // Start + complete step 1 (in-flight .status upgraded by .tool)
        book.apply(PulseEvent(tsMs: t0 + 100, agent: .claude, kind: .status, eventName: "PreToolUse", sessionID: "trail-1", cwd: "/tmp/p", tool: "Edit", message: "AppStore.swift"))
        book.apply(PulseEvent(tsMs: t0 + 200, agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "trail-1", cwd: "/tmp/p", tool: "Edit", isError: false, message: "AppStore.swift"))

        // Add 12 more distinct tool steps -> ring buffer caps at 12!
        for i in 1...12 {
            book.apply(PulseEvent(tsMs: t0 + Int64(i * 1000), agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "trail-1", cwd: "/tmp/p", tool: "Bash", isError: i == 3, message: "step-\(i)"))
        }

        let proj = book.project(nowMs: t0 + 15_000)
        guard case .working(let w) = proj.items.first?.record.status else {
            Issue.record("expected working state")
            return
        }
        #expect(w.recentSteps.count == WorkingState.maxRecentSteps)
        #expect(w.recentSteps.first?.target == "step-1")
        #expect(w.recentSteps.last?.target == "step-12")
        #expect(w.recentSteps[2].isError == true)
    }

    @Test("ReviewedTurn history captures marked-seen turns and supports undo & restore")
    func reviewedHistoryAndUndoRestore() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000
        let key = SessionKey(agent: .claude, sessionID: "rev-1", cwd: "/tmp/p")

        book.apply(PulseEvent(tsMs: t0, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "rev-1", cwd: "/tmp/p", pid: 42, message: "Add Liquid Glass"))
        book.apply(PulseEvent(tsMs: t0 + 5_000, agent: .claude, kind: .turn, eventName: "Stop", sessionID: "rev-1", cwd: "/tmp/p", pid: 42, message: "Adopted NSGlassEffectView."))

        let preSnapshot = book.sessions[key]!
        book.apply(PulseEvent(tsMs: t0 + 6_000, agent: .claude, kind: .seen, eventName: "pulse.seen", sessionID: "rev-1", cwd: "/tmp/p"))

        let afterSeen = book.project(nowMs: t0 + 7_000)
        #expect(afterSeen.readyCount == 0)
        #expect(afterSeen.reviewedHistory.count == 1)
        #expect(afterSeen.reviewedHistory[0].title == "Add Liquid Glass")

        // Cmd+Z undo restores pre-action snapshot and clears reviewed entry.
        book.restoreSessions([preSnapshot], removingReviewedIDs: Set(afterSeen.reviewedHistory.map(\.id)))
        let afterUndo = book.project(nowMs: t0 + 8_000)
        #expect(afterUndo.readyCount == 1)
        #expect(afterUndo.reviewedHistory.isEmpty)

        // Mark seen again, then restore directly from reviewedHistory.
        book.apply(PulseEvent(tsMs: t0 + 9_000, agent: .claude, kind: .seen, eventName: "pulse.seen", sessionID: "rev-1", cwd: "/tmp/p"))
        let revTurn = book.reviewedHistory[0]
        #expect(restored(revTurn, in: &book))
        let afterRestore = book.project(nowMs: t0 + 10_000)
        #expect(afterRestore.readyCount == 1)
        #expect(afterRestore.reviewedHistory.isEmpty)
    }

    // MARK: - Results are never lost or hidden

    private let t0: Int64 = 1_700_000_000_000

    private func restored(_ turn: ReviewedTurn, in book: inout SessionBook) -> Bool {
        book.restoreReviewedTurn(turn)
    }

    private func event(
        _ kind: EventKind, _ session: String, at offset: Int64, pid: Int32 = 0, tool: String = "", _ message: String = ""
    ) -> PulseEvent {
        PulseEvent(
            tsMs: t0 + offset, agent: .claude, kind: kind, eventName: "x", sessionID: session, cwd: "/tmp/p",
            pid: pid, tool: tool, message: message
        )
    }

    @Test("A new conversation in the same process keeps the last one's unseen result")
    func newConversationKeepsTheResult() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, pid: 7, "First"))
        book.apply(event(.turn, "a", at: 5_000, pid: 7, "First done"))
        book.apply(event(.start, "b", at: 6_000, pid: 7))
        book.apply(event(.working, "b", at: 7_000, pid: 7, "Second"))
        let proj = book.project(nowMs: t0 + 8_000)
        #expect(proj.readyCount == 1)
        #expect(proj.workingCount == 1)
        // The process going away later does not touch it either.
        book.markProcessExited(pid: 7)
        #expect(book.project(nowMs: t0 + 9_000).readyCount == 1)
    }

    @Test("An unseen result stays past a day")
    func unseenResultStaysTwoWeeks() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "First"))
        book.apply(event(.turn, "a", at: 5_000, "Done"))
        let day: Int64 = 24 * 60 * 60 * 1000
        book.tick(nowMs: t0 + 3 * day)
        #expect(book.project(nowMs: t0 + 3 * day).readyCount == 1)
        book.tick(nowMs: t0 + 15 * day)
        #expect(book.project(nowMs: t0 + 15 * day).readyCount == 0)
    }

    @Test("Putting an old turn back never hides a wait, running work or a newer result")
    func restoringNeverHidesWhatIsNow() throws {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "First"))
        book.apply(event(.turn, "a", at: 5_000, "First done"))
        book.apply(event(.seen, "a", at: 6_000))
        let old = try #require(book.reviewedHistory.first)

        book.apply(event(.working, "a", at: 7_000, "Second"))
        #expect(!restored(old, in: &book))
        book.apply(event(.permission, "a", at: 8_000, tool: "Bash", "Bash: ls"))
        #expect(!restored(old, in: &book))
        #expect(book.project(nowMs: t0 + 8_500).waitingCount == 1)
        book.apply(event(.tool, "a", at: 9_000, tool: "Bash", "ls"))
        book.apply(event(.turn, "a", at: 10_000, "Second done"))
        #expect(!restored(old, in: &book))
        #expect(book.reviewedHistory.count == 1)
        book.apply(event(.seen, "a", at: 11_000))
        #expect(restored(old, in: &book))
        #expect(book.reviewedHistory.map(\.outcome.summary) == ["Second done"])
    }

    @Test("Undo takes back one review, not the session's whole history")
    func undoTakesBackOneReview() throws {
        var book = SessionBook()
        for (i, text) in ["One", "Two"].enumerated() {
            let at = Int64(i) * 10_000
            book.apply(event(.working, "a", at: at, text))
            book.apply(event(.turn, "a", at: at + 5_000, text))
            if i == 1 { break }
            book.apply(event(.seen, "a", at: at + 6_000))
        }
        let key = SessionKey(agent: .claude, sessionID: "a", cwd: "/tmp/p")
        let before = try #require(book.sessions[key])
        let earlier = Set(book.reviewedHistory.map(\.id))
        book.apply(event(.seen, "a", at: 16_000))
        #expect(book.reviewedHistory.count == 2)
        book.restoreSessions([before], removingReviewedIDs: Set(book.reviewedHistory.map(\.id)).subtracting(earlier))
        #expect(book.reviewedHistory.map(\.outcome.summary) == ["One"])
        #expect(book.project(nowMs: t0 + 17_000).readyCount == 1)
    }

    @Test("What a turn changed goes to that turn, even after it was reviewed or a new one began")
    func changesGoToTheirOwnTurn() throws {
        var book = SessionBook()
        let key = SessionKey(agent: .claude, sessionID: "a", cwd: "/tmp/p")
        let summary = DiffSummary(fileCount: 1, additions: 2, deletions: 0, commitState: .uncommitted)
        book.apply(event(.working, "a", at: 0, "One"))
        book.apply(event(.turn, "a", at: 5_000, "One"))
        book.apply(event(.seen, "a", at: 6_000))
        book.apply(event(.working, "a", at: 7_000, "Two"))
        book.apply(event(.turn, "a", at: 9_000, "Two"))
        let filed = book.attachDiffSummary(summary, branch: nil, forKey: key, endedAtMs: t0 + 5_000)
        #expect(filed?.outcome.diffSummary == summary)
        guard case .ready(let now)? = book.sessions[key]?.status else { Issue.record("expected ready"); return }
        #expect(now.diffSummary == nil)
        let unknown = book.attachDiffSummary(summary, branch: nil, forKey: key, endedAtMs: t0 + 1)
        #expect(unknown == nil)
    }

    @Test("Steps before a permission prompt are still in the finished turn")
    func stepsSurviveAWait() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.tool, "a", at: 1_000, tool: "Edit", "a.swift"))
        book.apply(event(.permission, "a", at: 2_000, tool: "Bash", "Bash: ls"))
        book.apply(event(.tool, "a", at: 3_000, tool: "Bash", "ls"))
        book.apply(event(.turn, "a", at: 4_000, "Done"))
        guard case .ready(let outcome)? = book.project(nowMs: t0 + 5_000).items.first?.record.status else {
            Issue.record("expected ready")
            return
        }
        #expect(outcome.steps.map(\.tool) == ["Edit", "Bash"])
        #expect(outcome.startedAtMs == t0)
    }
}
