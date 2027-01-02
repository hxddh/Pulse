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
        let basePlan = planner.plan(projection: baseProj, settings: PulseSettings(), frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0 + 100)
        #expect(basePlan.post.isEmpty)

        // Dismiss s0 -> echo within 20s is ignored.
        book.apply(PulseEvent(tsMs: t0 + 1000, agent: .claude, kind: .dismiss, eventName: "pulse.dismiss", sessionID: "s0", cwd: "/tmp/p"))
        book.apply(PulseEvent(tsMs: t0 + 6000, agent: .claude, kind: .permission, eventName: "Notification", sessionID: "s0", cwd: "/tmp/p", message: "Claude needs your permission"))
        #expect(book.project(nowMs: t0 + 7000).waitingCount == 0)

        // New wait during quiet mode is held, then delivered when quiet ends!
        let quietSettings = PulseSettings(quietUntilMs: t0 + 60_000)
        book.apply(PulseEvent(tsMs: t0 + 10_000, agent: .claude, kind: .permission, eventName: "PermissionRequest", sessionID: "s1", cwd: "/tmp/p", message: "Bash: deploy"))
        let duringQuiet = planner.plan(projection: book.project(nowMs: t0 + 11_000), settings: quietSettings, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0 + 11_000)
        #expect(duringQuiet.post.isEmpty)

        let afterQuiet = planner.plan(projection: book.project(nowMs: t0 + 65_000), settings: quietSettings, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0 + 65_000)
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

    private func outcome(_ book: SessionBook, _ session: String = "a") -> TurnOutcome? {
        guard case .ready(let outcome)? = book.sessions[SessionKey(agent: .claude, sessionID: session, cwd: "/tmp/p")]?.status
        else { return nil }
        return outcome
    }

    @Test("A turn that ends without words does not repeat the last turn's")
    func wordsAreOfTheirOwnTurn() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "One"))
        book.apply(event(.turn, "a", at: 5_000, "One done"))
        book.apply(event(.working, "a", at: 9_000, "Two"))
        book.apply(event(.turn, "a", at: 20_000))
        #expect(outcome(book)?.summary == "")
    }

    @Test("A result behind a wait is kept when the session ends, exits or is stopped", arguments: ["end", "exit", "stop"], [true, false])
    func aResultBehindAWaitIsKept(_ how: String, _ waitFirst: Bool) {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, pid: 7, "Go"))
        let wait = event(.permission, "a", at: waitFirst ? 9_000 : 30_000, pid: 7, tool: "Bash", "Bash: ls")
        if waitFirst { book.apply(wait) }
        book.apply(event(.turn, "a", at: 10_000, pid: 7, "Done"))
        if !waitFirst { book.apply(wait) }
        switch how {
        case "end": book.apply(event(.end, "a", at: 31_000, pid: 7))
        case "exit": book.markProcessExited(pid: 7)
        default: book.apply(event(.stopped, "a", at: 31_000, pid: 7))
        }
        #expect(outcome(book)?.summary == "Done")
    }

    @Test("A step written just after its turn ended does not set it to work again", arguments: [EventKind.tool, .status])
    func aLateStepStartsNothing(_ kind: EventKind) {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.turn, "a", at: 5_000, "Done"))
        book.apply(event(kind, "a", at: 5_010, tool: "Bash", "ls"))
        #expect(outcome(book)?.summary == "Done")
        book.apply(event(.seen, "a", at: 5_100))
        book.apply(event(kind, "a", at: 5_200, tool: "Bash", "ls"))
        #expect(book.project(nowMs: t0 + 6_000).workingCount == 0)
        book.apply(event(.working, "a", at: 5_300, "At once"))
        book.apply(event(kind, "a", at: 5_400, tool: "Bash", "ls"))
        #expect(book.project(nowMs: t0 + 6_000).workingCount == 1)
    }

    @Test("A step that began before its turn ended is that turn's, however late it is written")
    func aLongStepWrittenLate() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.turn, "a", at: 10_000, "Done"))
        var late = event(.tool, "a", at: 18_000, tool: "Bash", "make")
        late.meta.durationMs = 9_000
        book.apply(late)
        #expect(outcome(book)?.summary == "Done")
    }

    @Test("A result nobody has seen comes back when nothing more comes of a later step", arguments: ["quiet", "stop", "exit", "end"])
    func aLaterStepNeverCostsAResult(_ how: String) {
        var book = SessionBook()
        var planner = NotificationPlanner()
        _ = posted(&planner, book, at: 0)
        func on(_ kind: EventKind, at ms: Int64, tool: String = "", _ message: String = "") -> PulseEvent {
            event(kind, "a", at: ms, pid: 4_000_001, tool: tool, message)
        }
        book.apply(on(.working, at: 0, "Go"))
        book.apply(on(.turn, at: 100_000, "Done"))
        #expect(posted(&planner, book, at: 100_001).count == 1)
        book.apply(on(.tool, at: 108_000, tool: "Bash", "ls"))
        #expect(book.allSessions.first?.status.isWorking == true)
        #expect(posted(&planner, book, at: 108_001).isEmpty)
        switch how {
        case "quiet":
            book.tick(nowMs: t0 + 200_000)
            #expect(book.allSessions.first?.status.isWorking == true)
            book.tick(nowMs: t0 + 228_001)
        case "stop": book.apply(on(.stopped, at: 110_000))
        case "exit": book.markProcessExited(pid: 4_000_001)
        default: book.apply(on(.end, at: 110_000))
        }
        #expect(outcome(book)?.summary == "Done")
        #expect(outcome(book)?.endedAtMs == t0 + 100_000)
        #expect(posted(&planner, book, at: 230_000).isEmpty)
    }

    @Test("Work that goes on from a result ends in its own, and a step still running is waited for")
    func resumedWorkEndsInItsOwn() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.turn, "a", at: 10_000, "First"))
        book.apply(event(.status, "a", at: 15_000, tool: "Bash", "make"))
        book.tick(nowMs: t0 + 400_000)
        #expect(book.allSessions.first?.status.isWorking == true)
        book.apply(event(.tool, "a", at: 500_000, tool: "Bash", "make"))
        book.apply(event(.turn, "a", at: 501_000, "Second"))
        #expect(outcome(book)?.summary == "Second")
        #expect(outcome(book)?.durationMs == 501_000)
        book.apply(event(.working, "a", at: 600_000, "Next"))
        book.apply(event(.stopped, "a", at: 601_000))
        #expect(outcome(book) == nil)
    }

    @Test("OpenCode says what was answered: another step of the same tool answers nothing", arguments: ["titled", "question"])
    func openCodeStaysRed(_ kind: String) {
        var book = SessionBook()
        func hook(_ name: String, _ payload: [String: Any], at ms: Int64) {
            var payload = payload
            payload["sessionID"] = "s"
            payload["directory"] = "/tmp/app"
            let stdin = String(decoding: (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(), as: UTF8.self)
            book.apply(HookReceiver.buildEvent(agent: .opencode, eventName: name, stdin: stdin, nowMs: ms, overridePID: 0, overrideLanding: LandingHandle()))
        }
        hook("message.part.updated", ["phase": "prompt", "prompt": "Go"], at: 0)
        if kind == "titled" {
            for title in ["Run tests", "Remove dist"] {
                hook("permission.asked", ["permission": "bash", "tool_name": "bash", "patterns": ["x"], "title": title], at: 1_000)
            }
            hook("permission.replied", ["pending": 1], at: 2_000)
        } else {
            hook("question.asked", ["questions": [["question": "Which database?"]]], at: 1_000)
        }
        hook("message.part.updated", ["phase": "done", "tool_name": "bash", "target": "npm test"], at: 3_000)
        #expect(book.allSessions.first?.status.isWaiting == true)
        hook(kind == "titled" ? "permission.replied" : "question.replied", ["pending": 0], at: 4_000)
        #expect(book.allSessions.first?.status.isWorking == true)
    }

    @Test("Of two commands that wait at once, running one answers only that one")
    func oneOfTwoWaitsIsAnswered() {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.permission, "a", at: 1_000, tool: "Bash", "Bash: rm x"))
        book.apply(event(.permission, "a", at: 1_100, tool: "Bash", "Bash: rm y"))
        book.apply(event(.tool, "a", at: 2_000, tool: "Bash", "ls"))
        #expect(book.project(nowMs: t0 + 3_000).waitingCount == 1)
        book.apply(event(.tool, "a", at: 3_000, tool: "Bash", "rm x"))
        #expect(book.project(nowMs: t0 + 4_000).waitingCount == 1)
        book.apply(event(.tool, "a", at: 4_000, tool: "Bash", "rm y"))
        #expect(book.project(nowMs: t0 + 5_000).waitingCount == 0)
    }

    @Test("A turn first seen at a finished step has no known start")
    func aStartNobodySawIsUnknown() {
        var book = SessionBook()
        book.apply(event(.tool, "a", at: 0, tool: "Edit", "a.swift"))
        book.apply(event(.turn, "a", at: 5_000, "Done"))
        #expect(outcome(book)?.summary == "Done")
        #expect(outcome(book)?.startedAtMs == nil)
    }

    @Test("A second end keeps when the turn began and what it did", arguments: [true, false])
    func aSecondEndKeepsTheStart(_ workBetween: Bool) {
        var book = SessionBook()
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.tool, "a", at: 1_000, tool: "Edit", "a.swift"))
        book.apply(event(.turn, "a", at: 5_000, "Done"))
        if workBetween { book.apply(event(.tool, "a", at: 8_000, tool: "Bash", "ls")) }
        book.apply(event(.turn, "a", at: 9_000, "Really done"))
        #expect(outcome(book)?.startedAtMs == t0)
        #expect(outcome(book)?.steps.map(\.tool) == (workBetween ? ["Edit", "Bash"] : ["Edit"]))
    }

    @Test("What was changed before a turn is kept with it, unless it was read too late")
    func theStartIsKeptWithItsTurn() {
        var book = SessionBook()
        let key = SessionKey(agent: .claude, sessionID: "a", cwd: "/tmp/p")
        book.apply(event(.working, "a", at: 0, "Go"))
        book.attachStart(DirtyState(takenAtMs: t0 + 60_000, files: [:]), forKey: key, startedAtMs: t0)
        #expect(book.workStretches.first?.start == nil)
        let state = DirtyState(takenAtMs: t0 + 100, files: ["a": "x"])
        book.attachStart(state, forKey: key, startedAtMs: t0)
        book.attachStart(DirtyState(takenAtMs: t0 + 900, files: ["own": "y"]), forKey: key, startedAtMs: t0)
        book.apply(event(.turn, "a", at: 5_000, "Done"))
        #expect(book.workStretches.first?.start == state)
        book.apply(event(.working, "a", at: 9_000, "Next"))
        #expect(book.workStretches.first?.start == nil)
    }

    private func posted(
        _ planner: inout NotificationPlanner, _ book: SessionBook, at offset: Int64, front: String? = nil,
        onScreen: Bool = false, quietUntil: Int64 = 0
    ) -> [PendingBanner] {
        var settings = PulseSettings(quietUntilMs: quietUntil == 0 ? 0 : t0 + quietUntil)
        settings.longTurnThresholdSec = 0
        return planner.plan(
            projection: book.project(nowMs: t0 + offset), settings: settings,
            frontmostSessionKey: front.map { SessionKey(agent: .claude, sessionID: $0, cwd: "/tmp/p") },
            resultsOnScreen: onScreen, nowMs: t0 + offset
        ).post
    }

    @Test("A wait in the terminal in front is said once that is left, or after a minute")
    func theTerminalInFrontOnlyPutsItOff() {
        var book = SessionBook()
        var planner = NotificationPlanner()
        _ = posted(&planner, book, at: 0)
        book.apply(event(.permission, "a", at: 1_000, tool: "Bash", "Bash: ls"))
        #expect(posted(&planner, book, at: 2_000, front: "a").isEmpty)
        var stayed = planner
        #expect(posted(&planner, book, at: 3_000).count == 1)
        #expect(posted(&planner, book, at: 4_000).isEmpty, "once")
        #expect(posted(&stayed, book, at: 62_000, front: "a").count == 1)
    }

    @Test("Seeing one of the results put off by quiet time does not lose the others")
    func quietTimeLosesNothing() {
        var book = SessionBook()
        var planner = NotificationPlanner()
        _ = posted(&planner, book, at: 0)
        for (i, id) in ["a", "b", "c"].enumerated() {
            book.apply(event(.working, id, at: Int64(i), "Go"))
            book.apply(event(.turn, id, at: 5_000 + Int64(i), "Done"))
        }
        #expect(posted(&planner, book, at: 6_000, quietUntil: 60_000).isEmpty)
        book.apply(event(.seen, "a", at: 7_000))
        #expect(posted(&planner, book, at: 8_000, quietUntil: 60_000).isEmpty)
        let after = posted(&planner, book, at: 61_000, quietUntil: 60_000)
        guard case .resultBatch(let count, let keys)? = after.first?.kind else { Issue.record("expected one banner for both"); return }
        #expect(count == 2)
        #expect(Set(keys.map(\.identifier)) == ["b", "c"])
    }

    @Test("A result on screen needs no banner; a wait still does")
    func onlyResultsAreQuietOnScreen() {
        var book = SessionBook()
        var planner = NotificationPlanner()
        _ = posted(&planner, book, at: 0)
        book.apply(event(.working, "a", at: 0, "Go"))
        book.apply(event(.turn, "a", at: 5_000, "Done"))
        book.apply(event(.permission, "b", at: 5_000, tool: "Bash", "Bash: ls"))
        #expect(posted(&planner, book, at: 6_000, onScreen: true).map(\.sessionKey?.identifier) == ["b"])
        #expect(posted(&planner, book, at: 7_000).isEmpty)
    }

    // MARK: - 53: what is said is so, and nothing unseen is lost

    private static let t0: Int64 = 1_700_000_000_000

    private static func event(
        _ kind: EventKind, _ at: Int64, _ message: String = "", _ agent: AgentID = .claude, session: String = "s", pid: Int32 = 100,
        tool: String? = nil, sub: String? = nil, isError: Bool = false, cwd: String = "/tmp/app"
    ) -> PulseEvent {
        PulseEvent(
            tsMs: t0 + at, agent: agent, kind: kind, eventName: "x", sessionID: session, subagentID: sub, cwd: cwd, pid: pid,
            tool: tool, isError: isError, message: message
        )
    }

    private static func outcome(_ book: SessionBook, _ agent: AgentID = .claude) -> TurnOutcome? {
        book.sessions[SessionKey(agent: agent, sessionID: "s")]?.status.result
    }

    @Test func aQueuedPromptDoesNotHideTheResultBeforeIt() throws {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "first"))
        book.apply(Self.event(.turn, 60_000, "First is done."))
        book.apply(Self.event(.working, 60_050, "second"))
        var ready = book.project(nowMs: Self.t0 + 60_100).items.filter { $0.record.status.isReady }
        #expect(ready.map(\.record.status.result?.summary) == ["First is done."])
        #expect(ready.first?.record.displayTitle == "first")
        #expect(book.sessions[SessionKey(agent: .claude, sessionID: "s")]?.status.isWorking == true)
        #expect(book.reviewedHistory.isEmpty)
        // It is seen by itself, and the second one is its own.
        let kept = try #require(ready.first?.record)
        book.apply(PulseEvent(tsMs: Self.t0 + 61_000, agent: .claude, kind: .seen, eventName: "pulse.seen", sessionID: kept.sessionID, cwd: kept.cwd))
        #expect(book.reviewedHistory.map(\.outcome.summary) == ["First is done."])
        book.apply(Self.event(.turn, 90_000, "Second is done."))
        ready = book.project(nowMs: Self.t0 + 90_100).items.filter { $0.record.status.isReady }
        #expect(ready.map(\.record.status.result?.summary) == ["Second is done."])
    }

    @Test func aPromptThePersonWroteKeepsTheResultInHistory() {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "first"))
        book.apply(Self.event(.turn, 60_000, "First is done."))
        book.apply(Self.event(.working, 95_000, "second"))
        #expect(book.reviewedHistory.map(\.outcome.summary) == ["First is done."])
        #expect(book.sessions.count == 1)
    }

    @Test func aWordInTheMiddleOfATurnDoesNotStartItAgain() throws {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "", .pi))
        book.apply(Self.event(.working, 5, "big refactor", .pi))
        book.apply(Self.event(.tool, 1_000, "a.swift", .pi, tool: "edit"))
        book.apply(Self.event(.working, 1_770_000, "the docs too", .pi))
        book.apply(Self.event(.turn, 1_800_000, "All done", .pi))
        let outcome = try #require(Self.outcome(book, .pi))
        #expect(outcome.durationMs == 1_800_000)
        #expect(outcome.steps.map(\.target) == ["a.swift"])
        #expect(outcome.prompt == "big refactor · the docs too")
        #expect(book.reviewedHistory.isEmpty)
    }

    @Test func anErrorIsNotTurnedIntoSuccessByTheIdleAfterIt() {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "go", .opencode))
        book.apply(Self.event(.failed, 5_000, "Rate limit", .opencode))
        book.apply(Self.event(.turn, 5_010, "", .opencode))
        #expect(Self.outcome(book, .opencode)?.failed == true)
        #expect(Self.outcome(book, .opencode)?.endedAtMs == Self.t0 + 5_000)
    }

    @Test func aTurnThatWasQuietForHoursIsStillThatTurn() throws {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "train it", .opencode))
        book.apply(Self.event(.tool, 1_000, "make", .opencode, tool: "bash"))
        for hour in 1...8 { book.tick(nowMs: Self.t0 + Int64(hour) * 3_600_000) }
        #expect(book.sessions.values.first?.status.isIdle == true)
        book.apply(Self.event(.turn, 8 * 3_600_000, "Trained.", .opencode))
        let outcome = try #require(Self.outcome(book, .opencode))
        #expect(outcome.durationMs == 28_800_000)
        #expect(outcome.steps.count == 1)
    }

    @Test func aSubagentsStepsStayOutOfTheTurn() {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "go"))
        book.apply(Self.event(.status, 1_000, "explore", tool: "Agent"))
        for i in 0..<14 { book.apply(Self.event(.status, 2_000 + Int64(i), "f\(i)", tool: "Read", sub: "a1")) }
        book.apply(Self.event(.turn, 9_000, "Done"))
        #expect(Self.outcome(book)?.steps.map(\.tool) == ["Agent"])
    }

    @Test func aQuestionOfPisStaysWhileAnotherStepEnds() {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "go", .pi))
        book.apply(Self.event(.question, 1_000, "Which DB?", .pi))
        book.apply(Self.event(.tool, 2_000, "ls", .pi, tool: "bash"))
        #expect(book.sessions.values.first?.status.isWaiting == true)
        book.apply(Self.event(.done, 3_000, "", .pi))
        #expect(book.sessions.values.first?.status.isWorking == true)
    }

    @Test func aFailedTestIsNotMadeGoodByABuild() {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "go"))
        book.apply(Self.event(.tool, 1_000, "swift test", tool: "Bash", isError: true))
        book.apply(Self.event(.tool, 2_000, "swift build", tool: "Bash"))
        book.apply(Self.event(.turn, 3_000, "Done"))
        #expect(Self.outcome(book)?.verification?.command == "swift test")
        #expect(Self.outcome(book)?.verification?.status == .failed)
        book.apply(Self.event(.working, 60_000, "again"))
        book.apply(Self.event(.tool, 61_000, "swift test", tool: "Bash", isError: true))
        book.apply(Self.event(.tool, 62_000, "swift test", tool: "Bash"))
        book.apply(Self.event(.turn, 63_000, "Done"))
        #expect(Self.outcome(book)?.verification?.status == .passed)
    }

    @Test func theFoldersATurnWentToAreKept() {
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "go"))
        book.apply(Self.event(.tool, 1_000, "/tmp/other/src/a.swift", tool: "Edit"))
        book.apply(Self.event(.tool, 2_000, "cd /tmp/third && git commit -m x", tool: "Bash"))
        book.apply(Self.event(.tool, 3_000, "ls", tool: "Bash", cwd: "/tmp/tree"))
        book.apply(Self.event(.turn, 9_000, "Done"))
        #expect(book.workStretches.first?.folders == ["/tmp/other/src", "/tmp/third", "/tmp/tree"])
    }

    @Test func v54QueuedResultDoesNotDuplicateBannerOrDropDiff() throws {
        var book = SessionBook()
        var planner = NotificationPlanner()
        var settings = PulseSettings()
        settings.longTurnThresholdSec = 0
        _ = planner.plan(projection: .empty, settings: settings, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: Self.t0)

        book.apply(Self.event(.working, 0, "first"))
        book.apply(Self.event(.turn, 60_000, "First is done."))
        let (firstPost, _) = planner.plan(
            projection: book.project(nowMs: Self.t0 + 60_010),
            settings: settings, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: Self.t0 + 60_010
        )
        #expect(firstPost.count == 1)

        // Queued prompt sets Turn 1 aside: no duplicate banner, no withdrawal, same originKey, and in-flight diff still attaches.
        book.apply(Self.event(.working, 60_050, "second"))
        let (secondPost, secondWithdraw) = planner.plan(
            projection: book.project(nowMs: Self.t0 + 60_100),
            settings: settings, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: Self.t0 + 60_100
        )
        #expect(secondPost.isEmpty)
        #expect(secondWithdraw.isEmpty)

        let origKey = SessionKey(agent: .claude, sessionID: "s")
        let diff = DiffSummary(fileCount: 2, additions: 10, deletions: 3, commitState: .uncommitted)
        _ = book.attachDiffSummary(diff, branch: "feat/v54", forKey: origKey, endedAtMs: Self.t0 + 60_000)
        let kept = try #require(book.sessions.values.first { $0.setAsideFrom == origKey })
        #expect(kept.status.result?.diffSummary == diff)
        #expect(kept.originKey == origKey)
        #expect(kept.originSessionID == "s")
    }

    // The events as Claude Code 2.1.358 sends them: the prompt is said as it is typed, and never again.
    @Test func whatIsTypedWhileClaudeWorksBeginsTheNextTurnWhenThisOneEndsFirst() throws {
        let key = SessionKey(agent: .claude, sessionID: "s")
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "first"))
        book.apply(Self.event(.working, 3_000, "second"))
        #expect(book.sessions[key]?.currentPrompt == "first")
        book.apply(Self.event(.turn, 8_000, "First done."))
        #expect(Self.outcome(book)?.summary == "First done.")
        book.apply(PulseEvent(tsMs: Self.t0 + 8_050, agent: .claude, kind: .status, eventName: "PreToolUse", sessionID: "s", cwd: "/p", tool: "Bash", message: "npm test"))
        #expect(book.sessions[key]?.status.isWorking == true, "the next turn has begun, within the second a late step has")
        book.apply(PulseEvent(
            tsMs: Self.t0 + 8_400, agent: .claude, kind: .tool, eventName: "PostToolUseFailure", sessionID: "s", cwd: "/p", tool: "Bash",
            isError: true, meta: EventMeta(durationMs: 200), message: "npm test"
        ))
        book.apply(Self.event(.turn, 9_000, "Second done."))
        let results = book.allSessions.compactMap(\.status.result)
        #expect(Set(results.map(\.summary)) == ["First done.", "Second done."])
        #expect(results.first { $0.summary == "First done." }?.prompt == "first")
        let second = try #require(results.first { $0.summary == "Second done." })
        #expect(second.prompt == "second" && second.verification?.status == .failed)
    }

    @Test func whatIsTypedWhileClaudeWorksJoinsTheTurnAsItsStepEnds() {
        let key = SessionKey(agent: .claude, sessionID: "s")
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "first"))
        book.apply(Self.event(.working, 3_000, "second"))
        book.apply(PulseEvent(tsMs: Self.t0 + 5_000, agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "s", cwd: "/p", tool: "Bash", message: "ls"))
        #expect(book.sessions[key]?.currentPrompt == "first · second")
        book.apply(Self.event(.turn, 8_000, "Both done."))
        // A stop hook sends it back to work: the same turn, and no new one.
        book.apply(PulseEvent(tsMs: Self.t0 + 12_000, agent: .claude, kind: .status, eventName: "PreToolUse", sessionID: "s", cwd: "/p", tool: "Bash", message: "ls"))
        book.apply(Self.event(.turn, 13_000, "Now it is."))
        #expect(book.allSessions.compactMap(\.status.result).map(\.summary) == ["Now it is."])
    }

    @Test func brokenOffWithAPromptWaitingTheNextTurnBeginsAtOnce() {
        let key = SessionKey(agent: .claude, sessionID: "s")
        var book = SessionBook()
        book.apply(Self.event(.working, 0, "first"))
        book.apply(Self.event(.working, 3_000, "second"))
        book.apply(Self.event(.stopped, 4_000, ""))
        #expect(book.sessions[key]?.status == .idle(.atPrompt))
        book.apply(PulseEvent(tsMs: Self.t0 + 4_050, agent: .claude, kind: .status, eventName: "PreToolUse", sessionID: "s", cwd: "/p", tool: "Bash", message: "ls"))
        #expect(book.sessions[key]?.status.isWorking == true && book.sessions[key]?.currentPrompt == "second")
    }

    @Test func aTurnBrokenOffInTheAgentIsNotStillRunning() {
        let key = SessionKey(agent: .codex, sessionID: "s")
        var book = SessionBook()
        book.apply(Self.event(.working, 1_000, "go", .codex))
        let early = book.applyStop(at: Self.t0 + 500, forKey: key)
        #expect(!early, "the turn before this one")
        #expect(book.sessions[key]?.status.isWorking == true)
        let stopped = book.applyStop(at: Self.t0 + 9_000, forKey: key)
        #expect(stopped)
        #expect(book.sessions[key]?.status == .idle(.atPrompt))
    }

    @Test func v54PromptlessToolPreservesQuotedFolderWithSpaces() {
        var promptless = SessionBook()
        // A promptless first tool starts the turn before noting folders, so turnFolders is not wiped.
        promptless.apply(Self.event(.tool, 1_000, #"cd "/tmp/my app" && git status"#, tool: "Bash"))
        #expect(promptless.sessions.values.first?.turnFolders == ["/tmp/my app"])

        // And a turn with a known start surfaces quoted folders with spaces in workStretches.
        var started = SessionBook()
        started.apply(Self.event(.working, 2_000, "check"))
        started.apply(Self.event(.tool, 3_000, #"cd "/tmp/my app" && git status"#, tool: "Bash"))
        started.apply(Self.event(.turn, 5_000, "Checked"))
        #expect(started.workStretches.first?.folders == ["/tmp/my app"])
    }
}

private extension SessionStatus {
    var result: TurnOutcome? {
        if case .ready(let outcome) = self { outcome } else { nil }
    }
}
