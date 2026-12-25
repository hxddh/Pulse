import Foundation
import PulseKit
import Testing

@Suite("AgentHooks, JSONC Patcher & Installer")
struct AgentHooksTests {
    @Test("Claude accepts standard timestamp field (v46 time-bomb fixed) and still rejects Cursor foreign host")
    func claudeForeignHostAndTimestamp() {
        let claudeWithTimestamp = """
        {"session_id":"s1","cwd":"/tmp/proj","hook_event_name":"UserPromptSubmit","timestamp":"2026-12-25T00:00:00Z","prompt":"Fix bug"}
        """
        let ev1 = HookReceiver.buildEvent(agent: .claude, eventName: "UserPromptSubmit", stdin: claudeWithTimestamp, nowMs: 1000, overridePID: 0, overrideLanding: LandingHandle())
        #expect(ev1.kind == .working)
        #expect(ev1.message == "Fix bug")

        let cursorRunningClaude = """
        {"session_id":"s1","cwd":"/tmp/proj","cursor_version":"1.2.0","prompt":"Not Claude"}
        """
        let ev2 = HookReceiver.buildEvent(agent: .claude, eventName: "UserPromptSubmit", stdin: cursorRunningClaude, nowMs: 1000, overridePID: 0, overrideLanding: LandingHandle())
        #expect(ev2.kind == .ignored)
        #expect(ev2.message.contains("another host"))
    }

    @Test("Qwen respects dontAsk mode and extracts ask_user question text")
    func qwenDontAskAndAskUser() {
        let dontAsk = """
        {"session_id":"q1","cwd":"/tmp/p","permission_mode":"dontAsk","tool_name":"Bash","tool_input":{"command":"rm -rf x"}}
        """
        let ev1 = HookReceiver.buildEvent(agent: .qwen, eventName: "PermissionRequest", stdin: dontAsk, nowMs: 1000, overridePID: 0, overrideLanding: LandingHandle())
        #expect(ev1.kind == .ignored)

        let askUser = """
        {"session_id":"q1","cwd":"/tmp/p","tool_name":"ask_user_question","tool_input":{"questions":[{"question":"Use SQLite WAL?"}]}}
        """
        let ev2 = HookReceiver.buildEvent(agent: .qwen, eventName: "PermissionRequest", stdin: askUser, nowMs: 1000, overridePID: 0, overrideLanding: LandingHandle())
        #expect(ev2.kind == .question)
        #expect(ev2.message == "Use SQLite WAL?")
    }

    @Test("Oversized truncated payloads only salvage PostToolUse, never PermissionRequest")
    func largePayloadSafety() {
        let truncatedPerm = "{\"session_id\":\"s1\",\"cwd\":\"/tmp\",\"tool_name\":\"Bash\",\"permission_mode\":\"dont"
        let evPerm = HookReceiver.buildEvent(agent: .claude, eventName: "PermissionRequest", stdin: truncatedPerm, nowMs: 1000, overridePID: 0, overrideLanding: LandingHandle())
        #expect(evPerm.kind == .ignored)

        let truncatedPost = "{\"session_id\":\"s1\",\"cwd\":\"/tmp\",\"tool_name\":\"Bash\",\"tool_response\":\"" + String(repeating: "x", count: 500)
        let evPost = HookReceiver.buildEvent(agent: .claude, eventName: "PostToolUse", stdin: truncatedPost, nowMs: 1000, overridePID: 0, overrideLanding: LandingHandle())
        #expect(evPost.kind == .tool)
        #expect(evPost.tool == "Bash")
    }

    @Test("JSONPatcher parses JSONC comments/trailing commas and handles apostrophe paths")
    func jsoncAndApostrophePaths() throws {
        let jsonc = """
        \u{FEFF}{
          // user comment
          "theme": "dark",
          /* block comment */
          "model": "sonnet",
        }
        """
        let obj = try JSONPatcher.parseObject(jsonc)
        #expect(obj["theme"] as? String == "dark")
        #expect(obj["model"] as? String == "sonnet")

        let path = "/Users/O'Brien/Library/Application Support/Pulse/pulse-hook"
        let cmd = "\(JSONPatcher.shellQuote(path)) claude Stop"
        let extracted = JSONPatcher.extractPulseLauncherPath(from: cmd)
        #expect(extracted == path)
    }

    @Test("HookInstaller installs, detects apostrophe home without staleLauncher, and reverts byte-for-byte")
    func installerRoundTripAndRevert() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-home-O'Brien-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        let pulseDir = root.appendingPathComponent("PulseSupport", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let originalSettings = "{\n  \"theme\": \"dark\"\n}\n"
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try originalSettings.write(to: settingsURL, atomically: true, encoding: .utf8)

        let installer = HookInstaller(homeDirectory: root, pulseDirectory: pulseDir, runnerBinaryURL: URL(fileURLWithPath: "/bin/echo"))
        let res = installer.install(.claude)
        guard case .success = res else {
            Issue.record("install failed: \(res)")
            return
        }

        let inspected = installer.inspectAll(diagnostics: StoreDiagnostics())
        let claudeConn = inspected.first(where: { $0.agent == .claude })
        #expect(claudeConn?.state == .installed)

        // Uninstall restores the exact original bytes!
        let unRes = installer.uninstall(.claude)
        guard case .success = unRes else {
            Issue.record("uninstall failed: \(unRes)")
            return
        }
        let restored = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(restored == originalSettings)
    }

    @Test("ContentSanitizer redacts API keys, Bearer headers, and DB passwords")
    func credentialRedaction() {
        let raw = "PGPASSWORD=supersecret curl -H 'Authorization: Bearer tok_1234567890abcdef12345' https://user:pass@api.example.com sk-ant-1234567890abcdef12345"
        let clean = ContentSanitizer.redact(raw)
        #expect(!clean.contains("supersecret"))
        #expect(!clean.contains("tok_1234567890"))
        #expect(!clean.contains("user:pass"))
        #expect(!clean.contains("sk-ant-1234567890"))
    }
}
