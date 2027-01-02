import Foundation
import PulseKit
import Testing

@Suite("AgentHooks, JSONC Patcher & Installer")
struct AgentHooksTests {
    // `toolResult` and `toolArgs` as Copilot CLI 1.0.129 sends them.
    @Test("How a command of Copilot's and OpenCode's ended is said only when it is known", arguments: [
        (AgentID.copilot, "1 failed\\n<shellId: 0 completed with exit code 1>", VerificationStatus.failed),
        (.copilot, "ok\\n<shellId: 12 completed with exit code 0>", .passed),
        (.copilot, "<shellId: 0 completed with exit code 0>\\nstill running", .ran),
        (.opencode, #""exit_code":1,"is_error":false"#, .failed), (.opencode, #""exit_code":0,"is_error":false"#, .passed),
        (.opencode, #""is_error":false"#, .ran), (.opencode, #""is_error":true"#, .failed),
    ])
    func shellExit(agent: AgentID, said: String, expected: VerificationStatus) {
        let event = agent == .copilot
            ? HookReceiver.buildEvent(
                agent: agent, eventName: "postToolUse",
                stdin: #"{"sessionId":"s","cwd":"/p","toolName":"bash","toolArgs":{"command":"npm test"},"toolResult":{"resultType":"success","textResultForLlm":"\#(said)"}}"#,
                nowMs: 1, overridePID: 0, overrideLanding: LandingHandle()
            )
            : HookReceiver.buildEvent(
                agent: agent, eventName: "session.tool.success", stdin: #"{"sessionID":"s","directory":"/p","tool_name":"shell","target":"npm test",\#(said)}"#,
                nowMs: 1, overridePID: 0, overrideLanding: LandingHandle()
            )
        #expect(event.message == "npm test")
        let signal = VerificationDetector.detect(
            tool: event.tool, target: event.message, isError: event.isError, exitCodeKnown: event.meta.exitCodeKnown ?? true,
            errorExcerpt: event.meta.errorDetail, nowMs: 1
        )
        #expect(signal?.status == expected)
    }

    @Test("Qwen's idle with no Stop before it is a turn broken off, not a result")
    func qwenEsc() {
        func event(_ name: String, _ stdin: String, _ at: Int64) -> PulseEvent {
            HookReceiver.buildEvent(agent: .qwen, eventName: name, stdin: stdin, nowMs: at, overridePID: 0, overrideLanding: LandingHandle())
        }
        let asked = event("UserPromptSubmit", #"{"session_id":"q","cwd":"/p","prompt":"go"}"#, 1_000)
        let idle = #"{"session_id":"q","cwd":"/p","notification_type":"idle_prompt"}"#
        let key = SessionKey(agent: .qwen, sessionID: "q")
        var broken = SessionBook()
        for next in [asked, event("Notification", idle, 5_000)] { broken.apply(next) }
        #expect(broken.sessions[key]?.status == .idle(.atPrompt))
        var done = SessionBook()
        for next in [asked, event("Stop", #"{"session_id":"q","cwd":"/p","last_assistant_message":"Done."}"#, 5_000), event("Notification", idle, 5_050)] {
            done.apply(next)
        }
        guard case .ready(let outcome) = done.sessions[key]?.status else { Issue.record("no result"); return }
        #expect(outcome.summary == "Done.")
    }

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

    /// A home with Claude's settings in it, and an installer for it.
    private func home(_ settings: String?) throws -> (root: URL, settings: URL, installer: HookInstaller) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("pulse-home-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try settings?.write(to: file, atomically: true, encoding: .utf8)
        let installer = HookInstaller(
            homeDirectory: root, pulseDirectory: root.appendingPathComponent("PulseSupport"), runnerBinaryURL: URL(fileURLWithPath: "/bin/echo")
        )
        return (root, file, installer)
    }

    private func mode(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
    }

    @Test("Settings edited after installing survive an update and an uninstall", arguments: ["{\n  \"theme\": \"dark\"\n}\n", nil])
    func editsAfterInstallingSurvive(_ before: String?) throws {
        let (root, file, installer) = try home(before)
        defer { try? FileManager.default.removeItem(at: root) }
        try installer.install(.claude).get()
        var edited = try JSONPatcher.parseObject(String(contentsOf: file, encoding: .utf8))
        edited["model"] = "opus"
        try JSONPatcher.serialize(edited, bom: "", crlf: false).write(to: file, atomically: true, encoding: .utf8)
        try installer.install(.claude).get()
        try installer.uninstall(.claude).get()
        let left = try JSONPatcher.parseObject(String(contentsOf: file, encoding: .utf8))
        #expect(left["model"] as? String == "opus")
        #expect(left["theme"] as? String == (before == nil ? nil : "dark"))
        #expect(left["hooks"] == nil)
    }

    @Test("Updating twice still gives back the first file, and none when there was none", arguments: ["{ \"theme\": \"dark\" } // mine\n", nil])
    func updatingKeepsTheFirstFile(_ before: String?) throws {
        let (root, file, installer) = try home(before)
        defer { try? FileManager.default.removeItem(at: root) }
        for _ in 0..<2 { try installer.install(.claude).get() }
        #expect(mode(file) == (before == nil ? 0o600 : 0o644))
        try installer.uninstall(.claude).get()
        #expect((try? String(contentsOf: file, encoding: .utf8)) == before)
    }

    @Test("A linked settings file is written where it is, with its own mode")
    func aLinkAndItsModeAreKept() throws {
        let (root, file, installer) = try home(nil)
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = root.appendingPathComponent("dotfiles.json")
        try "{}\n".write(to: kept, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "../dotfiles.json")
        try installer.install(.claude).get()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == "../dotfiles.json")
        #expect(try String(contentsOf: kept, encoding: .utf8).contains("pulse-hook"))
        #expect(mode(kept) == 0o600)
        try installer.uninstall(.claude).get()
        #expect(try String(contentsOf: kept, encoding: .utf8) == "{}\n")
        #expect(mode(kept) == 0o600)
    }

    /// Hand-written settings: comments, an order of their own, a trailing comma, a hook of the person's.
    private static let handWritten = """
        // my settings
        {
            "zeta": 1.50, // keep this one
            /* the model
               I like */
            "alpha": [1, 2],
            "hooks": {
                // tells me when it stops
                "Stop": [{ "hooks": [{ "type": "command", "command": "say done" }] }],
            },
        }

        """

    @Test("Connecting changes nothing but Pulse's own lines", arguments: [handWritten, "{\"theme\":\"dark\"}", "{}", "// empty\n", "{\r\n\t\"a\": 1 // x\r\n}\r\n"])
    func connectingKeepsTheRest(_ before: String) throws {
        let (root, file, installer) = try home(before)
        defer { try? FileManager.default.removeItem(at: root) }
        try installer.install(.claude).get()
        let written = try String(contentsOf: file, encoding: .utf8)
        let known = try JSONPatcher.parseObject(before), now = try JSONPatcher.parseObject(written)
        for key in known.keys { #expect(now[key] != nil) }
        for line in before.split(whereSeparator: \.isNewline) where line.contains("//") || line.contains("*") || line.contains("zeta") {
            let kept = line.range(of: "//").map { line[$0.lowerBound...] } ?? line
            #expect(written.contains(kept.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        #expect(installer.inspectAll(diagnostics: StoreDiagnostics()).first { $0.agent == .claude }?.state == .installed)
        // Written the same way again, and one edit later still taken out without touching the rest.
        try installer.install(.claude).get()
        #expect(try String(contentsOf: file, encoding: .utf8) == written)
        try written.replacingOccurrences(of: "1.50", with: "2.50").write(to: file, atomically: true, encoding: .utf8)
        try installer.uninstall(.claude).get()
        let left = try String(contentsOf: file, encoding: .utf8)
        #expect(!left.contains("pulse-hook"))
        if before == Self.handWritten { #expect(left == before.replacingOccurrences(of: "1.50", with: "2.50")) }
    }

    @Test("Taking Pulse out of a file leaves every other byte", arguments: [handWritten, "{\n  \"a\": 1,\n  \"hooks\": {\n    \"Stop\": [\n      {\n        \"command\": \"x\"\n      }\n    ]\n  },\n  \"b\": 2\n}\n"])
    func removingIsTheOppositeOfAdding(_ before: String) throws {
        let entry = JSONSplice.Value.object([("command", .string("'/A b/pulse-hook' claude Stop"))])
        let written = try JSONSplice.adding([("Stop", entry), ("SessionStart", entry)], version: false, to: before)
        #expect(written != before)
        #expect(try JSONSplice.removingPulse(from: written) == before)
    }

    @Test("A Pulse hook beside the person's own in one group goes alone, wherever it stands")
    func sharedGroups() throws {
        let own = #"{"command": "mine"}"#, pulse = #"{"command": "/x/pulse-hook claude Stop"}"#
        for handlers in ["[\(pulse), \(own)]", "[\(own), \(pulse)]", "[\(pulse), \(own), \(pulse)]"] {
            let left = try JSONSplice.removingPulse(from: #"{"hooks": {"Stop": [{"hooks": \#(handlers)}]}, "z": 1}"#)
            #expect(left == #"{"hooks": {"Stop": [{"hooks": [\#(own)]}]}, "z": 1}"#)
        }
    }

    @Test("A file that cannot be read is left alone", arguments: ["{ \"a\": ", "[1]", "{ \"hooks\": [] }", "{ \"a\" 1 }"])
    func unreadableSettingsAreRefused(_ before: String) throws {
        let (root, file, installer) = try home(before)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: (any Error).self) { try installer.install(.claude).get() }
        #expect(try String(contentsOf: file, encoding: .utf8) == before)
    }

    @Test("Antigravity's hooks, which 47 left behind, go; the rest of that file stays")
    func antigravityIsCleanedUp() throws {
        let (root, _, installer) = try home(nil)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent(".gemini/config/hooks.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pulse = #""pulse": {"Stop": [{"hooks": [{"type": "command", "command": "'/a b/pulse-hook' antigravity Stop"}]}]}"#
        try "{\n  // mine\n  \"lint\": {},\n  \(pulse)\n}\n".write(to: file, atomically: true, encoding: .utf8)
        installer.tidyEarlierVersions()
        #expect(try String(contentsOf: file, encoding: .utf8) == "{\n  // mine\n  \"lint\": {}\n}\n")
        try "{\n  \(pulse)\n}\n".write(to: file, atomically: true, encoding: .utf8)
        installer.tidyEarlierVersions()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let theirs = #"{"pulse": {"Stop": [{"command": "my-pulse-hook-runner"}]}}"#
        try theirs.write(to: file, atomically: true, encoding: .utf8)
        installer.tidyEarlierVersions()
        #expect(try String(contentsOf: file, encoding: .utf8) == theirs)
    }

    @Test("Comments an earlier version wrote away come back, unless the file was edited since", arguments: [false, true])
    func commentsComeBack(edited: Bool) throws {
        let (root, file, installer) = try home(Self.handWritten)
        defer { try? FileManager.default.removeItem(at: root) }
        try installer.install(.claude).get()
        // As 51 left it: the same settings, written anew.
        let old = try JSONPatcher.serialize(JSONPatcher.parseObject(String(contentsOf: file, encoding: .utf8)))
        let ledger = root.appendingPathComponent("PulseSupport/hook-installs.json")
        var entries = try JSONSerialization.jsonObject(with: Data(contentsOf: ledger)) as? [String: Any] ?? [:]
        var all = entries["entries"] as? [String: Any] ?? [:], claude = all["claude"] as? [String: Any] ?? [:]
        claude["writtenContent"] = old
        all["claude"] = claude
        entries["entries"] = all
        try JSONSerialization.data(withJSONObject: entries).write(to: ledger)
        let now = edited ? old.replacingOccurrences(of: "say done", with: "say bye") : old
        try now.write(to: file, atomically: true, encoding: .utf8)
        installer.tidyEarlierVersions()
        let after = try String(contentsOf: file, encoding: .utf8)
        #expect(after.contains("keep this one") == !edited)
        #expect(edited ? after == now : after.contains("pulse-hook"))
    }

    @Test("Secrets are taken out, whatever they are written in", arguments: [
        "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI~", "STRIPE_SECRET_KEY=abc123~", "MY_API_KEY=zz9~", "DB_PASSWORD=hunter2~",
        "GITHUB_TOKEN='abcdef1~'", "postgres://bob:hunter2~@db/x", "redis://:hunter2~@h:6379", "{\"api_key\": \"abc123def~\"}",
        "x-api-key: abc123def~", "mysql -u root -phunter2~ db", "deploy --token abc123def~", "curl -u bob:hunter2~ https://x",
        "sk_live_0123456789abcdef", "npm_0123456789abcdefghijABCDEFGHIJ012345", "AIzaSyA0123456789abcdefghijklmnopqrstu",
        "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abc", "-----BEGIN RSA PRIVATE KEY-----\nMIIE\n-----END RSA PRIVATE KEY-----",
        "client_secret=abcd1234efgh~", "API_KEY = abcd1234efgh5678~", "password: hunter2hunter~", "password=\"correcthorsebattery~\"",
        "Server=db;User=sa;Password=Pa55word1~;", "https://x.io/v1?api_key=abcd1234~&page=2", "Cookie: theme=dark; session=abcd1234~",
        "https://hooks.slack.com/services/T0123456789/B0/abc", "ASIA0123456789ABCDEF", "sbp_0123456789abcdef0123456789",
        "pypi-AgEIcHlwaS5vcmcCJD0123456789", "mysqldump --password hunterhunter~",
    ])
    func secretsAreTakenOut(_ text: String) {
        let clean = ContentSanitizer.redact(text)
        #expect(clean.contains("[REDACTED]"))
        #expect(!clean.contains("~") && !clean.contains("0123456789") && !clean.contains("MIIE") && !clean.contains("eyJ"))
    }

    @Test("Ordinary text is left as it is", arguments: [
        "docker run -u 1000:1000 app", "sort -u a:b", "rsync --user=www:www x", "sk-loading-spinner-container", "sk-learn-pipeline-refactor",
        "Bearer authentication-middleware", "API_KEY = os.environ[\"X\"]", "ACCESS_TOKEN=<your token>", "git log -u HEAD:src/main.c",
        "MAX_TOKENS=4096", "export TOKEN=$(cat file)", "password: ask me", "http://localhost:3000/a@b",
        "token = parser2", "max_token=100000", "token: string", "/page?key=overview", "use --password instead of a file", "secret = makeSecret(key1)",
        "password: string // at least 8", "https://docs.slack.com/services/list-of-things", "tokens: 1234567890123", "pypi-package-uploader-tool",
    ])
    func ordinaryTextIsKept(_ text: String) {
        #expect(ContentSanitizer.redact(text) == text)
    }

    @Test("A session's name and its plan are cleaned of secrets as well")
    func namesAndPlansAreClean() {
        let secret = "sk-ant-1234567890abcdef12345"
        let stdin = """
        {"session_id":"s","cwd":"/tmp","session_title":"Use \(secret)","tool_name":"TodoWrite","tool_input":{"todos":[{"content":"Try \(secret)","activeForm":"Trying \(secret)","status":"in_progress"}]}}
        """
        for (agent, name) in [(AgentID.claude, "PostToolUse"), (.claude, "UserPromptSubmit"), (.claude, "SessionStart")] {
            let event = HookReceiver.buildEvent(agent: agent, eventName: name, stdin: stdin, nowMs: 1, overridePID: 0, overrideLanding: LandingHandle())
            #expect(!"\(event)".contains(secret))
            if name == "PostToolUse" { #expect(event.meta.plan?.activeStep?.contains("[REDACTED]") == true) }
            if name == "UserPromptSubmit" { #expect(event.meta.sessionName?.contains("[REDACTED]") == true) }
        }
    }

    @Test("An event whose text was cut through an emoji is still read")
    func aCutEmojiLosesNoEvent() {
        let stdin = #"{"session_id":"s","cwd":"/tmp","prompt":"whole \ud83d\ude00, a path C:\\ud83d, cut \ud83d"}"#
        let event = HookReceiver.buildEvent(agent: .claude, eventName: "UserPromptSubmit", stdin: stdin, nowMs: 1, overridePID: 0, overrideLanding: LandingHandle())
        #expect(event.kind == .working)
        #expect(event.message == "whole 😀, a path C:\\ud83d, cut \u{FFFD}")
    }
}
