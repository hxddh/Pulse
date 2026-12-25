import Foundation
import PulseKit
import Testing

@Suite("ProcessMonitor, LandingPlanner & TranscriptEnricher")
struct ProcessLandingTranscriptTests {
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
        #expect(plan.steps.first == .editorFolder(cwd: "/tmp/pyproj", bundles: ["com.jetbrains.pycharm"]))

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
}
