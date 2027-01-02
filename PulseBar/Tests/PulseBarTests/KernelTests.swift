import Foundation
import PulseKit
import Testing

@Suite("Verification, landing, hooks and history")
struct KernelTests {
    private func makeTempDir(_ prefix: String = "pulse-kernel") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

    @Test("An exit code is believed only when it is the check's own", arguments: [
        ("swift test", false, VerificationStatus.passed), ("swift test", true, .failed),
        ("cd app && swift test 2>&1", false, .passed), ("cd app && swift test", true, .failed),
        ("swift build && swift test", true, .failed), ("swift test && git push", false, .passed),
        ("swift test && git push", true, .ran), ("npm install && npm test", true, .ran),
        ("swift test 2>&1 | tail -20", false, .ran), ("set -o pipefail; swift test | tail", false, .passed),
        ("npm test || true", false, .ran), ("pytest; echo done", false, .ran), ("pytest &", false, .ran),
        ("npm test -- -t 'a | b; c'", false, .passed), ("cargo test | grep FAILED", true, .ran),
        ("echo one; npm test", false, .passed), ("set -e; npm test; echo ok", false, .passed),
    ])
    func verificationIsNotGuessed(_ line: String, _ isError: Bool, _ status: VerificationStatus) {
        #expect(VerificationDetector.detect(tool: "Bash", target: line, isError: isError, nowMs: 1)?.status == status)
    }

    @Test func whatIsLeftRunningOrFollowedByMoreHasNotPassed() throws {
        func status(_ input: [String: Any]) throws -> VerificationStatus? {
            let payload: [String: Any] = ["session_id": "s", "cwd": "/tmp", "hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": input]
            let event = HookReceiver.buildEvent(
                agent: .claude, eventName: "PostToolUse", stdin: String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self),
                nowMs: 1, environment: [:], overridePID: 0, overrideLanding: LandingHandle()
            )
            return VerificationDetector.detect(
                tool: event.tool, target: event.message, isError: event.isError, exitCodeKnown: event.meta.exitCodeKnown ?? true, nowMs: 1
            )?.status
        }
        #expect(try status(["command": "npm test"]) == .passed)
        #expect(try status(["command": "npm test", "run_in_background": true]) == .ran)
        #expect(try status(["command": "npm test\necho done"]) == .ran)
    }

    @Test("Ordinary words are not taken for secrets", arguments: [
        "修复 token: 有效期从1h改为24h并补充测试", "新增 --password 参数，默认从环境变量读取。测试通过",
        "api-key: 缺失时现在返回401错误，不再崩溃。", "Fixed the Cookie: SameSite=Lax attribute on login, added 3 tests",
        "Added --password validation to the CLI", "TOKEN_TTL=86400", "if TOKEN==nil", "PWD=/Users/me/project2/src",
        "https://x.dev/?key=user123", "mysql tests use -pretty",
    ])
    func proseIsLeftAlone(_ text: String) {
        #expect(ContentSanitizer.redact(text) == text)
    }

    @Test("Secrets are still taken out, with Chinese right after them too", arguments: [
        "token: abc123def456ghi789有效", "api-key: 9f8e7d6c5b4a", "--password=supersecretvalue", "Cookie: sid=abc123; csrf=x9y8z7",
        "密码 PASSWORD=hunter2，已更新", "mysql -u root -phunter2",
    ])
    func secretsAreTakenOut(_ text: String) {
        let out = ContentSanitizer.redact(text)
        #expect(out.contains("[REDACTED]"))
        for secret in ["abc123", "9f8e7d6c", "supersecret", "x9y8z7", "hunter2"] { #expect(!out.contains(secret)) }
    }

    @Test func aLongTokenCostsLittle() {
        let long = String(repeating: "ab-c_d1", count: 4_000)
        let start = ContinuousClock.now
        _ = ContentSanitizer.redact(long)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func whatTheProgramWroteIsNoTitle() {
        #expect(TitleHeuristics.cleanPromptTitle("# AGENTS.md instructions for /Users/me/app\n<INSTRUCTIONS>") == nil)
        #expect(TitleHeuristics.cleanPromptTitle("<local-command-caveat>Caveat: these") == nil)
        #expect(TitleHeuristics.cleanPromptTitle("<3 the new look, now fix the tests") != nil)
    }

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

    // MARK: - Agent Hooks

    @Test("Hooks interpret Claude PreToolUse, Codex apply_patch, Cursor beforeSubmitPrompt, and approval flags left by 49.x are offered as an update")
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

        let installer = HookInstaller(homeDirectory: root, pulseDirectory: pulseDir, runnerBinaryURL: URL(fileURLWithPath: "/bin/echo"))
        func state() -> InstallState? {
            installer.inspectAll(diagnostics: StoreDiagnostics()).first(where: { $0.agent == .claude })?.state
        }
        _ = installer.install(.claude)
        #expect(state() == .installed)

        // What 49.x wrote: a hook Claude waits for, asking Pulse to decide.
        let settings = root.appendingPathComponent(".claude/settings.json")
        let old = try String(contentsOf: settings, encoding: .utf8)
            .replacingOccurrences(of: "claude PermissionRequest", with: "claude PermissionRequest --sync-decision --decision-timeout=45")
        #expect(old.contains("--sync-decision"))
        try old.write(to: settings, atomically: true, encoding: .utf8)
        #expect(state()?.isNeedsUpdate == true)

        _ = installer.install(.claude)
        #expect(state() == .installed)
        #expect(try !String(contentsOf: settings, encoding: .utf8).contains("--sync-decision"))
    }

    // MARK: - Durable 14-Day History, Subagent Callers & Archive

    @Test("SQLiteStore persists 14-day searchable reviewed turns and subagent callers")
    func sqliteDurableHistory() throws {
        let dir = try makeTempDir("sql49")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteStore(directory: dir)
        let key = SessionKey(agent: .claude, sessionID: "s-hist", cwd: "/tmp/payments")
        let outcome = TurnOutcome(
            failed: false,
            endedAtMs: 2_000_000,
            summary: "Migrated Stripe webhook verification to HMAC-SHA256.",
            prompt: "Harden webhook signature checks",
            steps: [TurnStep(seq: 1, tool: "Edit", target: "Webhook.swift", isError: false, tsMs: 1_999_000)]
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
        #expect(found[0].outcome.steps.count == 1)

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
        _ = planner30.plan(projection: .empty, settings: settings30, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0)
        let (banners30, _) = planner30.plan(projection: proj, settings: settings30, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0 + 36_000)
        #expect(banners30.count == 1)

        var planner60 = NotificationPlanner()
        var settings60 = PulseSettings()
        settings60.longTurnThresholdSec = 60
        _ = planner60.plan(projection: .empty, settings: settings60, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0)
        let (banners60, _) = planner60.plan(projection: proj, settings: settings60, frontmostSessionKey: nil, resultsOnScreen: false, nowMs: t0 + 36_000)
        #expect(banners60.isEmpty)

        book.apply(PulseEvent(tsMs: t0 + 40_000, agent: .claude, kind: .archive, eventName: "pulse.archive", sessionID: "s1", cwd: "/tmp/p"))
        #expect(book.project(nowMs: t0 + 41_000).items.isEmpty)
        #expect(book.reviewedHistory.count == 1)
    }

    @Test("v54: compound failures never misattribute, set +o pipefail disables pipefail, a check run again with an unknown end is no longer .failed, and $ inside secrets is redacted")
    func v54VerificationAndRedaction() {
        let now: Int64 = 1_700_000_000_000
        // A distinct check AFTER the chosen check (`eslint` after `swift test`) may have caused the failure: stay `.ran`.
        let compound1 = VerificationDetector.detect(tool: "Bash", target: "swift test && eslint src/", isError: true, nowMs: now)
        #expect(compound1?.status == .ran)
        // A prerequisite check BEFORE the chosen check (`cargo check && cargo test`) failing still fails verification.
        let compound2 = VerificationDetector.detect(tool: "Bash", target: "cargo check && cargo test", isError: true, nowMs: now)
        #expect(compound2?.status == .failed)
        // set +o pipefail turns pipefail off again; grep exiting 1 on 0 matches must not mark pytest failed.
        #expect(VerificationDetector.exitSpeaks(for: "set -o pipefail; set +o pipefail; pytest | tail", isError: true) == false)
        #expect(VerificationDetector.exitSpeaks(for: "set -o pipefail; pytest | grep FAILED", isError: true) == false)
        #expect(VerificationDetector.exitSpeaks(for: "set -o pipefail; pytest | tail -n 20", isError: true) == true)

        // Fixed, and run again through `tail`: nothing says it still fails. Another check's unknown end says nothing of it.
        let failed = VerificationSignal(command: "swift test", status: .failed, summary: "swift test", recordedAtMs: now)
        let ran = VerificationSignal(command: "swift test", status: .ran, summary: "swift test | tail", recordedAtMs: now + 1000)
        #expect(VerificationDetector.replaces(ran, failed))
        let other = VerificationSignal(command: "npm test", status: .ran, summary: "npm test | tail", recordedAtMs: now + 1000)
        #expect(!VerificationDetector.replaces(other, failed))

        // Unquoted env secrets containing `$` after index 0 are redacted, while `$VAR` references stay readable.
        #expect(ContentSanitizer.redact("DB_PASSWORD=a$secret99").contains("[REDACTED]"))
        #expect(!ContentSanitizer.redact("DB_PASSWORD=a$secret99").contains("secret99"))
        #expect(ContentSanitizer.redact("DB_PASSWORD=$MY_DB_PASS") == "DB_PASSWORD=$MY_DB_PASS")
    }

    @Test("Several lines are read as the shell reads them: text that names a command is no command", arguments: [
        ("cat > notes.md <<'EOF'\nHow to check:\nswift test\nEOF", nil),
        ("cat <<-END > a\n\tit's fine\n\tEND\nswift test", .passed),
        ("git commit -m \"Fix totals\n\nnpm test passes\"", nil),
        ("git commit -m 'fix; npm test'", nil),
        ("# run the tests\nswift test", .passed),
        ("cd app\r\nswift test", .passed),
        ("swift test \\\n  --filter Foo", .passed),
        ("cd app &&\nswift test", .passed),
        ("if true; then\n  swift test\nfi", .ran),
        ("for p in a b; do\n  swift test --package-path $p\ndone", .ran),
    ] as [(String, VerificationStatus?)])
    func severalLines(command: String, status: VerificationStatus?) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "session_id": "s", "cwd": "/tmp/app", "tool_name": "Bash", "tool_input": ["command": command],
        ] as [String: Any])
        let event = HookReceiver.buildEvent(
            agent: .claude, eventName: "PostToolUse", stdin: String(decoding: data, as: UTF8.self), nowMs: 1000, overridePID: 0,
            overrideLanding: LandingHandle()
        )
        let signal = VerificationDetector.detect(
            tool: event.tool, target: event.message, isError: false, exitCodeKnown: event.meta.exitCodeKnown ?? true, nowMs: 1
        )
        #expect(signal?.status == status, "\(event.message)")
    }

    @Test("A key in a patch hides its own lines; code that names one hides nothing after it")
    func keysInPatches() {
        let begin = "-----BEGIN " + "RSA PRIVATE KEY-----", end = "-----END " + "RSA PRIVATE KEY-----"
        for newline in ["\n", "\r\n"] {
            let key = ["@@ -0,0 +1,5 @@", "+" + begin, "+MIIEpAIBAAKCAQEA7bq", "+c2hvcnQ=", "+" + end, "+after", "-old", ""].joined(separator: newline)
            let hidden = ContentSanitizer.redactPatch(key)
            #expect(!hidden.contains("MIIE") && !hidden.contains("c2hv"))
            #expect(hidden.contains("+after") && hidden.contains("-old"))
            #expect(hidden.utf8.filter { $0 == 10 }.count == key.utf8.filter { $0 == 10 }.count, "every line keeps its place")
        }
        let named = "+let begin = \"\(begin)\"\n+let next = 1\ndiff --git a/x b/x\n-a\n+b\n"
        #expect(ContentSanitizer.redactPatch(named) == named)
        let inline = "+KEY=\"\(begin)\\nMIIEpAIBAAKCAQEA7bqMIIEpAIB\\n\(end)\"\n+b"
        #expect(!ContentSanitizer.redactPatch(inline).contains("MIIE"))
        #expect(ContentSanitizer.redactPatch(inline).hasSuffix("\n+b"))
    }
}
