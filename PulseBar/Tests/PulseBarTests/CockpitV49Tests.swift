import Foundation
import PulseKit
import Testing

@Suite("v49 Cockpit Kernel & Control Bridge")
struct CockpitV49Tests {
    private func makeTempDir(_ prefix: String = "pulse-v49") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Synchronous Permission Decision Bridge (AF_UNIX SOCK_STREAM)

    @Test("DecisionBridgeServer and Client deliver allow, deny, and timeout passthrough cleanly")
    func decisionBridgeAllowDenyTimeout() async throws {
        let dir = try makeTempDir("pdb")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = DecisionBridgeServer(directory: dir)
        defer { server.stop() }

        let started = server.start(onRequest: { req in
            if req.tool == "Bash" {
                _ = server.respond(id: req.id, action: .allow)
            } else if req.tool == "Write" {
                _ = server.respond(id: req.id, action: .deny, reason: "Blocked by test")
            }
            // Any other tool intentionally left unanswered to verify timeout passthrough.
        })
        #expect(started)

        let expectedKey = SessionKey(agent: .claude, sessionID: "s-sync", cwd: "/tmp/p")
        let allowReq = DecisionRequest(
            id: "req-1",
            tsMs: 1_700_000_000_000,
            agent: .claude,
            sessionID: "s-sync",
            cwd: "/tmp/p",
            tool: "Bash",
            prompt: "swift test",
            timeoutSec: 45
        )
        #expect(allowReq.sessionKey == expectedKey)
        #expect(allowReq.expiresAtMs == 1_700_000_045_000)

        let allowResp = await Task.detached {
            DecisionBridgeClient.request(allowReq, directory: dir, timeoutSeconds: 2.0)
        }.value
        #expect(allowResp?.action == .allow)

        let denyReq = DecisionRequest(
            id: "req-2",
            tsMs: 1_700_000_000_000,
            agent: .claude,
            sessionID: "s-sync",
            cwd: "/tmp/p",
            tool: "Write",
            prompt: ".env",
            timeoutSec: 45
        )
        let denyResp = await Task.detached {
            DecisionBridgeClient.request(denyReq, directory: dir, timeoutSeconds: 2.0)
        }.value
        #expect(denyResp?.action == .deny)
        #expect(denyResp?.reason == "Blocked by test")

        let timeoutReq = DecisionRequest(
            id: "req-3",
            tsMs: 1_700_000_000_000,
            agent: .claude,
            sessionID: "s-sync",
            cwd: "/tmp/p",
            tool: "Read",
            prompt: "README.md",
            timeoutSec: 45
        )
        let timeoutResp = await Task.detached {
            DecisionBridgeClient.request(timeoutReq, directory: dir, timeoutSeconds: 0.25)
        }.value
        #expect(timeoutResp == nil)
    }

    // MARK: - Strict Command-Position & Tri-State VerificationDetector

    @Test("VerificationDetector rejects non-command mentions and stays honest when exit code is unknown")
    func verificationStrictAndTriState() {
        #expect(VerificationDetector.detect(tool: "Bash", target: "git commit -m \"fix pytest failure\"", isError: false, exitCodeKnown: true, nowMs: 1000) == nil)
        #expect(VerificationDetector.detect(tool: "Bash", target: "rg pytest PulseBar/", isError: false, exitCodeKnown: true, nowMs: 1000) == nil)

        let passed = VerificationDetector.detect(tool: "Bash", target: "cd PulseBar && swift test --filter Auth", isError: false, exitCodeKnown: true, nowMs: 1000)
        #expect(passed?.command == "swift test")
        #expect(passed?.status == .passed)

        let failed = VerificationDetector.detect(tool: "Bash", target: "pytest tests/test_auth.py", isError: true, exitCodeKnown: true, errorExcerpt: "AssertionError: 401 != 200", nowMs: 1000)
        #expect(failed?.status == .failed)
        #expect(failed?.errorExcerpt == "AssertionError: 401 != 200")

        let ran = VerificationDetector.detect(tool: "shell", target: "npm test", isError: false, exitCodeKnown: false, nowMs: 1000)
        #expect(ran?.status == .ran)
        #expect(ran?.passed == false)
    }

    // MARK: - LandingPlanner Fixes (iTerm2 UUID + AXWindow + Zellij Daemon)

    @Test("LandingPlanner strips w0t1p0: prefix from ITERM_SESSION_ID and emits axWindow for editors/Ghostty")
    func landingPlannerITermAndAXWindow() {
        #expect(LandingPlanner.normalizeITermSessionID("w0t1p0:ABCD-1234-EF56") == "ABCD-1234-EF56")
        #expect(LandingPlanner.normalizeITermSessionID("ABCD-1234-EF56") == "ABCD-1234-EF56")
        #expect(LandingPlanner.normalizeITermSessionID("bad;rm -rf /") == nil)

        let ghosttyHandle = LandingHandle(tty: "/dev/ttys005", termProgram: "ghostty", hostBundleID: "com.mitchellh.ghostty")
        let plan = LandingPlanner.plan(handle: ghosttyHandle, cwd: "/tmp/my-repo", pid: 100, agent: .claude, sessionID: "s1")
        let hasAX = plan.steps.contains { step in
            if case .axWindow(let cwd, _) = step { return cwd == "/tmp/my-repo" }
            return false
        }
        #expect(hasAX)

        let zellijDaemon = LandingHandle(zellijPane: "7", zellijSession: "dev")
        let zPlan = LandingPlanner.plan(handle: zellijDaemon, cwd: "/tmp/p", pid: 0, agent: .claude, sessionID: "s1")
        #expect(zPlan.precision == .exact)
    }

    // MARK: - Agent Hooks v49 Enhancements

    @Test("Hooks interpret Claude PreToolUse, Codex apply_patch, Cursor beforeSubmitPrompt, and sync approval install drift")
    func agentHooksV49() throws {
        let preTool = HookReceiver.buildEvent(
            agent: .claude,
            eventName: "PreToolUse",
            stdin: #"{"session_id":"c1","cwd":"/tmp/p","tool_name":"Bash","tool_input":{"command":"swift build"}}"#,
            nowMs: 1000,
            overridePID: 0,
            overrideLanding: LandingHandle()
        )
        #expect(preTool.kind == .status)
        #expect(preTool.tool == "Bash")

        let codexPatch = HookReceiver.buildEvent(
            agent: .codex,
            eventName: "PostToolUse",
            stdin: #"{"session_id":"cx1","cwd":"/tmp/p","tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Update File: Sources/App.swift\n@@"}}"#,
            nowMs: 1000,
            overridePID: 0,
            overrideLanding: LandingHandle()
        )
        #expect(codexPatch.kind == .tool)
        #expect(codexPatch.message.contains("App.swift"))
        #expect(codexPatch.meta.exitCodeKnown == false)

        let cursorPrompt = HookReceiver.buildEvent(
            agent: .cursor,
            eventName: "beforeSubmitPrompt",
            stdin: #"{"conversation_id":"cur1","workspace_roots":["/tmp/p"],"prompt":"Refactor auth middleware"}"#,
            nowMs: 1000,
            overridePID: 0,
            overrideLanding: LandingHandle()
        )
        #expect(cursorPrompt.kind == .working)
        #expect(cursorPrompt.message == "Refactor auth middleware")

        let root = try makeTempDir("inst")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let pulseDir = root.appendingPathComponent("Pulse")

        let installerOff = HookInstaller(homeDirectory: root, pulseDirectory: pulseDir, runnerBinaryURL: URL(fileURLWithPath: "/bin/echo"), interactiveApproval: false)
        _ = installerOff.install(.claude)
        #expect(installerOff.inspectAll(diagnostics: StoreDiagnostics()).first(where: { $0.agent == .claude })?.state == .installed)

        let installerOn = HookInstaller(homeDirectory: root, pulseDirectory: pulseDir, runnerBinaryURL: URL(fileURLWithPath: "/bin/echo"), interactiveApproval: true, approvalTimeoutSec: 45)
        let driftedState = installerOn.inspectAll(diagnostics: StoreDiagnostics()).first(where: { $0.agent == .claude })?.state
        #expect(driftedState?.isNeedsUpdate == true)

        _ = installerOn.install(.claude)
        #expect(installerOn.inspectAll(diagnostics: StoreDiagnostics()).first(where: { $0.agent == .claude })?.state == .installed)
        let written = try String(contentsOf: root.appendingPathComponent(".claude/settings.json"), encoding: .utf8)
        #expect(written.contains("--sync-decision --decision-timeout=45"))
    }

    // MARK: - Durable 14-Day History, Queued Prompts, Subagent Callers & Restore/Archive

    @Test("SQLiteStore persists 14-day searchable reviewed turns, queued prompts, and subagent callers")
    func sqliteDurableHistoryAndQueue() throws {
        let dir = try makeTempDir("sql49")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteStore(directory: dir)
        let key = SessionKey(agent: .claude, sessionID: "s-hist", cwd: "/tmp/payments")
        let outcome = TurnOutcome(
            failed: false,
            endedAtMs: 2_000_000,
            summary: "Migrated Stripe webhook verification to HMAC-SHA256.",
            prompt: "Harden webhook signature checks",
            steps: [TurnStep(seq: 1, tool: "Edit", target: "Webhook.swift", isError: false, tsMs: 1_999_000)],
            model: "claude-opus-4-6",
            contextPercent: 42
        )
        let turn = ReviewedTurn(
            key: key,
            agent: .claude,
            title: "Harden webhook signature checks",
            projectName: "payments",
            cwd: "/tmp/payments",
            branch: "feat/webhooks",
            outcome: outcome,
            reviewedAtMs: 2_001_000
        )
        try store.saveReviewedTurn(turn)

        let found = try store.searchReviewedTurns(query: "HMAC-SHA256")
        #expect(found.count == 1)
        #expect(found[0].outcome.model == "claude-opus-4-6")
        #expect(found[0].outcome.steps.count == 1)

        let qp = QueuedPrompt(sessionKey: key, text: "Now add integration tests", createdAtMs: 2_002_000)
        try store.saveQueuedPrompts([qp])
        let loadedQ = try store.loadQueuedPrompts()
        #expect(loadedQ == [qp])

        let subKey = SessionKey(agent: .claude, sessionID: "sub-99", cwd: "/tmp/payments")
        try store.saveSnapshot(sessions: [], lastSeq: 10, subagentCallers: [subKey.description: key])
        let fullSnap = try store.loadFullSnapshot()
        #expect(fullSnap.subagentCallers[subKey.description] == key)
    }

    @Test("SessionBook preserves steps/prompt into TurnOutcome and handles archive + custom notification threshold")
    func reducerTimelineArchiveAndThreshold() {
        var book = SessionBook()
        let t0: Int64 = 1_700_000_000_000

        book.apply(PulseEvent(tsMs: t0, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "s1", cwd: "/tmp/p", message: "Optimize SQLite queries"))
        book.apply(PulseEvent(tsMs: t0 + 1_000, agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "s1", cwd: "/tmp/p", tool: "Edit", message: "SQLiteStore.swift"))
        book.apply(PulseEvent(tsMs: t0 + 35_000, agent: .claude, kind: .turn, eventName: "Stop", sessionID: "s1", cwd: "/tmp/p", message: "Added composite index."))

        let proj = book.project(nowMs: t0 + 36_000)
        guard case .ready(let outcome) = proj.items.first?.record.status else {
            Issue.record("expected .ready")
            return
        }
        #expect(outcome.prompt == "Optimize SQLite queries")
        #expect(outcome.steps.count == 1)
        #expect(outcome.steps[0].tool == "Edit")

        var planner30 = NotificationPlanner()
        var settings30 = PulseSettings()
        settings30.longTurnThresholdSec = 30
        _ = planner30.plan(projection: .empty, settings: settings30, frontmostSessionKey: nil, panelOpen: false, nowMs: t0)
        let (banners30, _) = planner30.plan(projection: proj, settings: settings30, frontmostSessionKey: nil, panelOpen: false, nowMs: t0 + 36_000)
        #expect(banners30.count == 1)

        var planner60 = NotificationPlanner()
        var settings60 = PulseSettings()
        settings60.longTurnThresholdSec = 60
        _ = planner60.plan(projection: .empty, settings: settings60, frontmostSessionKey: nil, panelOpen: false, nowMs: t0)
        let (banners60, _) = planner60.plan(projection: proj, settings: settings60, frontmostSessionKey: nil, panelOpen: false, nowMs: t0 + 36_000)
        #expect(banners60.isEmpty)

        book.apply(PulseEvent(tsMs: t0 + 40_000, agent: .claude, kind: .archive, eventName: "pulse.archive", sessionID: "s1", cwd: "/tmp/p"))
        #expect(book.project(nowMs: t0 + 41_000).items.isEmpty)
    }

    // MARK: - Safe Git Actions

    @Test("GitDiffEngine safely stages, reverts with backup ref, and spawns linked worktree")
    func gitSafeWriteActionsAndWorktree() async throws {
        guard let git = GitDiffEngine.resolveGitBinary() else { return }
        let root = try makeTempDir("git49")
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        _ = await AsyncProcess.run(executableURL: git, arguments: ["-C", repo.path, "init", "-b", "main"], timeoutSeconds: 5)
        _ = await AsyncProcess.run(executableURL: git, arguments: ["-C", repo.path, "config", "user.email", "test@pulse.local"], timeoutSeconds: 5)
        _ = await AsyncProcess.run(executableURL: git, arguments: ["-C", repo.path, "config", "user.name", "Pulse Test"], timeoutSeconds: 5)

        let fileURL = repo.appendingPathComponent("hello.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = await AsyncProcess.run(executableURL: git, arguments: ["-C", repo.path, "add", "hello.txt"], timeoutSeconds: 5)
        _ = await AsyncProcess.run(executableURL: git, arguments: ["-C", repo.path, "commit", "-m", "initial"], timeoutSeconds: 5)

        try "v2 modified\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let staged = await GitDiffEngine.stageFile(repoRoot: repo.path, relativePath: "hello.txt")
        #expect(staged.succeeded)

        let reverted = await GitDiffEngine.revertFileWithSafetyStash(repoRoot: repo.path, relativePath: "hello.txt", isUntracked: false)
        #expect(reverted.succeeded)
        #expect(reverted.backupRef != nil)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "v1\n")

        let wtDest = root.appendingPathComponent("repo-feat-wt", isDirectory: true).path
        let wtRes = await GitDiffEngine.createWorktree(repoRoot: repo.path, branchName: "feat/wt-test", targetDirectory: wtDest)
        guard case .success(let createdPath) = wtRes else {
            Issue.record("createWorktree failed: \(wtRes)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: createdPath + "/hello.txt"))
    }
}
