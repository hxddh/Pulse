import Foundation
import PulseKit
import Testing

@Suite("ProcessMonitor, LandingPlanner & TranscriptEnricher")
struct ProcessLandingTranscriptTests {
    @Test("Codex records an Esc in its own file alone, and a turn begun since is running")
    func codexStop() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent(".codex/sessions/2027/01/02"), id = "0199aaaa-bbbb-7ccc-8ddd-eeeeffff0001"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func probe(_ lines: [String]) throws -> ActiveRunProbe? {
            try lines.joined(separator: "\n").write(
                to: folder.appendingPathComponent("rollout-2027-01-02T00-00-00-\(id).jsonl"), atomically: true, encoding: .utf8
            )
            return TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: id, cwd: "/tmp", homeDirectory: home)
        }
        let asked = #"{"timestamp":"2027-01-02T00:00:00.000Z","type":"event_msg","payload":{"type":"user_message","message":"do it"}}"#
        let stop = #"{"timestamp":"2027-01-02T00:00:05.250Z","type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}"#
        let stopped = try probe([asked, stop])
        #expect(stopped?.stoppedAtMs == 1_798_848_005_250)
        #expect(stopped?.failedError == nil && stopped?.completedSummary == nil)
        #expect(try probe([asked, stop, asked])?.stoppedAtMs == nil)
    }

    @Test("A pane left in the environment by another terminal is not where the agent runs")
    func inheritedPanes() {
        let left = ["TMUX_PANE": "%3", "WEZTERM_PANE": "4", "KITTY_WINDOW_ID": "5"]
        func capture(_ env: [String: String]) -> LandingHandle {
            LandingPlanner.captureFromEnvironment(env: left.merging(env) { $1 }, agent: .claude, agentPID: 1)
        }
        let editor = capture(["TERM_PROGRAM": "vscode", "TERM": "xterm-256color"])
        #expect(editor.tmuxPane == nil && editor.weztermPane == nil && editor.kittyWindow == nil)
        #expect(capture(["TERM_PROGRAM": "tmux", "TERM": "xterm-256color"]).tmuxPane == "%3")
        #expect(capture(["TERM_PROGRAM": "vscode", "TERM": "screen-256color"]).tmuxPane == "%3")
        #expect(capture(["TERM_PROGRAM": "WezTerm", "TERM": "xterm-256color"]).weztermPane == "4")
    }

    @Test("ProcessMonitor preserves paths with spaces and rejects Cursor.app Electron UI")
    func processMatchingWithSpaces() {
        let agent = ProcessMonitor.matchAgent(
            executablePath: "/Users/Jane Doe/.nvm/versions/node/v22/bin/node",
            argv: [
                "/Users/Jane Doe/.nvm/versions/node/v22/bin/node",
                "/Users/Jane Doe/Library/Application Support/@anthropic-ai/claude-code/cli.js",
            ]
        )
        #expect(agent == .claude)

        // Cursor.app main UI must never be misidentified as a ghost session.
        let cursorUI = ProcessMonitor.matchAgent(
            executablePath: "/Applications/Cursor.app/Contents/MacOS/Cursor",
            argv: ["/Applications/Cursor.app/Contents/MacOS/Cursor"]
        )
        #expect(cursorUI == nil)

        // One-shot non-interactive invocations are excluded.
        #expect(ProcessMonitor.isNonInteractiveRun(agent: .claude, argv: ["claude", "-p", "hello"]) == true)
        #expect(ProcessMonitor.isNonInteractiveRun(agent: .codex, argv: ["codex", "exec", "run tests"]) == true)
        #expect(ProcessMonitor.isNonInteractiveRun(agent: .claude, argv: ["claude", "fix", "exec"]) == false)
    }

    @Test("LandingPlanner validates inputs, prioritizes exact bundle, and fixes JetBrains Fleet bundle ID")
    func landingPlanAndHostBundles() {
        #expect(HostAppKind.jetbrains.bundleIDs.contains("com.jetbrains.fleet"))
        #expect(!HostAppKind.jetbrains.bundleIDs.contains("Fleet.app"))

        // Exact PyCharm bundle should ONLY plan for PyCharm (not IntelliJ!).
        let pycharmHandle = LandingHandle(detached: true, hostBundleID: "com.jetbrains.pycharm")
        let plan = LandingPlanner.plan(handle: pycharmHandle, cwd: "/tmp/pyproj", pid: 0, agent: .claude, sessionID: "s1")
        #expect(plan.precision == .window)
        #expect(plan.steps.first == .axWindow(cwd: "/tmp/pyproj", bundles: ["com.jetbrains.pycharm"]))
        #expect(plan.steps.contains(.editorFolder(cwd: "/tmp/pyproj", bundles: ["com.jetbrains.pycharm"])))

        // Reject invalid kitty tcp socket and invalid tmux pane.
        #expect(!LandingPlanner.isValidKittySocket("tcp:127.0.0.1:9999"))
        #expect(LandingPlanner.isValidKittySocket("unix:/tmp/kitty-123"))
        #expect(!LandingPlanner.isValidTmuxPane("; rm -rf /"))
        #expect(LandingPlanner.isValidTmuxPane("%12"))

        // Claude background session gets attach command.
        let bgHandle = LandingHandle(detached: true, attachID: "job_abc123")
        let bgPlan = LandingPlanner.plan(handle: bgHandle, cwd: "/tmp/p", pid: 0, agent: .claude, sessionID: "s1")
        #expect(bgPlan.precision == .attach)
        #expect(bgPlan.attachCommand == "claude attach job_abc123")
    }

    @Test("TranscriptEnricher reads Claude and Codex JSONL read-only and degrades gracefully")
    func transcriptEnrichment() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-transcript-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        // 1. Claude JSONL
        let cwd = "/Users/dev/my.app"
        let encoded = TranscriptEnricher.encodeClaudeProjectDir(cwd)
        let claudeFile = home.appendingPathComponent(".claude/projects/\(encoded)/sess-1.jsonl")
        try FileManager.default.createDirectory(at: claudeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let claudeContent = """
        {"type":"user","message":{"content":"Optimize SQLite WAL checkpoints"}}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Checkpoints are now batched cleanly."}]}}
        """
        try claudeContent.write(to: claudeFile, atomically: true, encoding: .utf8)

        let claudeRes = TranscriptEnricher.enrich(agent: .claude, sessionID: "sess-1", cwd: cwd, homeDirectory: home)
        #expect(claudeRes?.title == "Optimize SQLite WAL checkpoints")
        #expect(claudeRes?.lastWords == "Checkpoints are now batched cleanly.")

        // 2. Codex silent error JSONL
        let codexFile = home.appendingPathComponent(".codex/sessions/2026/12/rollout-codex-99.jsonl")
        try FileManager.default.createDirectory(at: codexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codexContent = """
        {"type":"user_message","message":"Upgrade Swift package"}
        {"type":"stream_error","message":"Rate limit exceeded"}
        """
        try codexContent.write(to: codexFile, atomically: true, encoding: .utf8)

        let codexRes = TranscriptEnricher.enrich(agent: .codex, sessionID: "codex-99", cwd: cwd, homeDirectory: home)
        #expect(codexRes?.title == "Upgrade Swift package")
        #expect(codexRes?.failedError == "Rate limit exceeded")

        // 3. Missing file degrades cleanly to nil.
        let missing = TranscriptEnricher.enrich(agent: .claude, sessionID: "does-not-exist", cwd: cwd, homeDirectory: home)
        #expect(missing == nil)
    }

    @Test("Active-run watchdog probes Codex silent errors and resets on newer user turn")
    func activeRunWatchdogProbe() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-watchdog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rollout = home.appendingPathComponent(".codex/sessions/2026/12/rollout-wd-1.jsonl")
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Turn 1 fails silently via stream_error.
        try """
        {"type":"user_message","message":"First turn"}
        {"type":"stream_error","message":"Upstream connection dropped"}
        """.write(to: rollout, atomically: true, encoding: .utf8)

        let p1 = TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: "wd-1", cwd: "/tmp/p", homeDirectory: home)
        #expect(p1?.failedError == "Upstream connection dropped")
        #expect(p1?.completedSummary == nil)

        // Turn 2 starts -> clears prior error until turn 2 settles!
        try """
        {"type":"user_message","message":"First turn"}
        {"type":"stream_error","message":"Upstream connection dropped"}
        {"type":"user_message","message":"Retry please"}
        """.write(to: rollout, atomically: true, encoding: .utf8)

        let p2 = TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: "wd-1", cwd: "/tmp/p", homeDirectory: home)
        #expect(p2?.failedError == nil)
        #expect(p2?.completedSummary == nil)

        // Turn 2 finishes via task_complete.
        try """
        {"type":"user_message","message":"Retry please"}
        {"type":"task_complete","last_agent_message":"All checks passed."}
        """.write(to: rollout, atomically: true, encoding: .utf8)

        let p3 = TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: "wd-1", cwd: "/tmp/p", homeDirectory: home)
        #expect(p3?.failedError == nil)
        #expect(p3?.completedSummary == "All checks passed.")
    }

    @Test("StatusCLI renders doctor and diff subcommands and HookInstaller manages ~/.local/bin/pulse symlink")
    func cliSubcommandsAndSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-cli-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try SQLiteStore(directory: dataDir)
        let t0: Int64 = 1_700_000_000_000
        let key = SessionKey(agent: .claude, sessionID: "cli-1", cwd: "/tmp/demo")
        _ = try store.appendEvent(PulseEvent(tsMs: t0, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "cli-1", cwd: "/tmp/demo", message: "Ship v48"))
        _ = try store.appendEvent(PulseEvent(tsMs: t0 + 1000, agent: .claude, kind: .turn, eventName: "Stop", sessionID: "cli-1", cwd: "/tmp/demo", message: "Done"))
        let diff = TurnDiff(
            repoRoot: "/tmp/demo",
            branch: "main",
            summary: DiffSummary(fileCount: 1, additions: 3, deletions: 1, commitState: .uncommitted),
            files: [DiffFile(path: "App.swift", additions: 3, deletions: 1)],
            unifiedPatch: "diff --git a/App.swift b/App.swift\n@@ -1 +1,3 @@\n+hello\n",
            capturedAtMs: t0 + 1000
        )
        try store.saveDiff(diff, forKey: key, endedAtMs: t0 + 1000)

        let doctorOut = StatusCLI.renderDoctor(directory: dataDir, nowMs: t0 + 5000)
        #expect(doctorOut.contains("Pulse Doctor"))
        #expect(doctorOut.contains("sqlite: OK"))
        #expect(doctorOut.contains("ready=1"))

        let diffOut = StatusCLI.renderDiff(query: "demo", directory: dataDir, nowMs: t0 + 5000)
        #expect(diffOut.contains("Ship v48"))
        #expect(diffOut.contains("+hello"))

        // Symlink install & clean removal
        let installer = HookInstaller(homeDirectory: home, pulseDirectory: dataDir, runnerBinaryURL: URL(fileURLWithPath: "/usr/bin/true"))
        #expect(installer.inspectCLISymlink() == .notInstalled)
        if case .failure(let err) = installer.installCLISymlink() {
            Issue.record("installCLISymlink failed: \(err)")
        }
        #expect(installer.inspectCLISymlink() == .installed)
        if case .failure(let err) = installer.removeCLISymlink() {
            Issue.record("removeCLISymlink failed: \(err)")
        }
        #expect(installer.inspectCLISymlink() == .notInstalled)
    }

    @Test("How a long Codex turn stands is read from the end of its file, not from an earlier turn at the start")
    func anEarlierEndIsNotThisTurns() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-long-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let rollout = home.appendingPathComponent(".codex/sessions/2026/12/rollout-long-1.jsonl")
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        let filler = #"{"type":"other","text":""# + String(repeating: "x", count: 1_000) + "\"}\n"
        try (
            #"{"type":"user_message","message":"First"}"# + "\n" + #"{"type":"task_complete","last_agent_message":"ANSWER ONE"}"# + "\n"
                + String(repeating: filler, count: 40) + #"{"type":"user_message","message":"Second"}"# + "\n"
                + String(repeating: filler, count: 300)
        ).write(to: rollout, atomically: true, encoding: .utf8)
        let probe = TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: "long-1", cwd: "/tmp/p", homeDirectory: home)
        #expect(probe != nil)
        #expect(probe?.completedSummary == nil)
        #expect(probe?.failedError == nil)
    }

    @Test("v54: ProcessMonitor matches cursor-agent versions, strips node/bun wrappers, and rejects MCP servers")
    func v54ProcessMonitorHardening() {
        #expect(ProcessMonitor.matchAgent(
            executablePath: "/Users/dev/.local/share/cursor-agent/versions/1.4.0/agent",
            argv: ["/Users/dev/.local/share/cursor-agent/versions/1.4.0/agent"]
        ) == .cursor)
        #expect(ProcessMonitor.matchAgent(
            executablePath: "/usr/local/bin/claude-mcp-server",
            argv: ["/usr/local/bin/claude-mcp-server"]
        ) == nil)
        #expect(ProcessMonitor.isNonInteractiveRun(
            agent: .codex,
            argv: ["/opt/homebrew/bin/node", "/opt/homebrew/bin/codex", "exec", "run tests"]
        ) == true)
        #expect(ProcessMonitor.isServiceProcess(
            agent: .opencode,
            argv: ["/opt/homebrew/bin/bun", "/Users/dev/.opencode/bin/opencode", "serve"]
        ) == true)
    }

    @Test("v54: Codex watchdog ignores transient reconnect retries and user aborts, and Claude gates Interrupt < 2.1.335")
    func v54CodexWatchdogAndClaudeVersionGate() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-v54-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rollout = home.appendingPathComponent(".codex/sessions/2027/01/rollout-retry-1.jsonl")
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        {"type":"user_message","message":"Build project"}
        {"type":"stream_error","message":"Reconnecting... 1/5"}
        """.write(to: rollout, atomically: true, encoding: .utf8)
        let p1 = TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: "retry-1", cwd: "/tmp/p", homeDirectory: home)
        #expect(p1?.failedError == nil)

        try """
        {"type":"user_message","message":"Build project"}
        {"type":"turn_aborted","reason":"interrupted"}
        """.write(to: rollout, atomically: true, encoding: .utf8)
        let p2 = TranscriptEnricher.probeActiveRun(agent: .codex, sessionID: "retry-1", cwd: "/tmp/p", homeDirectory: home)
        #expect(p2?.failedError == nil)

        // Claude version gating for Interrupt hook
        let oldDir = home.appendingPathComponent(".local/share/claude/versions/2.1.330", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        #expect(HookInstaller.claudeSupportsInterrupt(homeDirectory: home) == false)

        let newDir = home.appendingPathComponent(".local/share/claude/versions/2.1.335", isDirectory: true)
        try FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
        #expect(HookInstaller.claudeSupportsInterrupt(homeDirectory: home) == true)
    }
}
