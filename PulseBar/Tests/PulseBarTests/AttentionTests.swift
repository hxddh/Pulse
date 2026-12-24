import Foundation
import Testing
import XCTest
@testable import PulseApp
@testable import PulseKit

// Attention: the protocol read into the session book, the hook receiver,
// the event log, the hooks installer.

/// The event log as the book reads it: every complete v9 line, in order.
final class AttentionBookTests: XCTestCase {
    private let now: Int64 = 1_700_000_000_000

    /// v9 lines from rows written `agent kind ms message session cwd front
    /// pid landing tool sub` (missing trailing fields empty), numbered
    /// from 1.
    static func tsv(_ rows: [[String]]) -> String {
        rows.enumerated().map { index, row in
            let c = row + Array(repeating: "", count: max(0, 11 - row.count))
            return [String(index + 1), c[2], c[0], c[1], "", c[4], c[10], c[5], c[7], c[6], c[8], c[9], "", "", "", "", c[3]]
                .joined(separator: "\t")
        }.joined(separator: "\n") + "\n"
    }

    private func tsv(_ rows: [[String]]) -> String { Self.tsv(rows) }

    private func book(_ text: String) -> SessionBook {
        var book = SessionBook()
        for line in text.split(whereSeparator: \.isNewline) {
            if let record = AttentionRecord(line: line) { book.apply(record, nowMs: now) }
        }
        return book
    }

    private func state(_ book: SessionBook, _ key: SessionKey) -> String {
        HookFeed.word(book.sessions[key]?.state)
    }

    private func block(_ book: SessionBook, _ key: SessionKey) -> Block? {
        if case .blocked(let block) = book.sessions[key]?.state { return block }
        return nil
    }

    func testTheLatestEventDecidesTheSession() {
        let b = book(tsv([
            ["claude", "permission", "\(now - 5000)", "first", "s1", "/p"],
            ["claude", "question", "\(now - 1000)", "second", "s1", "/p"],
        ]))
        XCTAssertEqual(state(b, SessionKey(.claude, "s1")), "blocked:question")
        XCTAssertEqual(block(b, SessionKey(.claude, "s1"))?.ask, "second")
    }

    func testDoneAnswersTheSession() {
        let b = book(tsv([
            ["claude", "permission", "\(now - 5000)", "approve", "s1", "/p"],
            ["claude", "done", "\(now - 1000)", "", "s1", ""],
        ]))
        XCTAssertEqual(state(b, SessionKey(.claude, "s1")), "working")
    }

    /// A `done` clears exactly what it names: an empty session, only the
    /// session-less entries — never every session of that agent.
    func testASessionlessDoneClearsOnlyTheSessionlessEntry() {
        let b = book(tsv([
            ["claude", "permission", "\(now - 5000)", "a", "s1", "/p"],
            ["claude", "permission", "\(now - 4000)", "b", "s2", "/q"],
            ["claude", "permission", "\(now - 3000)", "c", "", "/r"],
            ["claude", "done", "\(now - 1000)", "", "", ""],
        ]))
        XCTAssertEqual(state(b, SessionKey(.claude, "s1")), "blocked:permission", "the sessions' own waits stay")
        XCTAssertEqual(state(b, SessionKey(.claude, "s2")), "blocked:permission")
        XCTAssertEqual(state(b, SessionKey(.claude, "", cwd: "/r")), "working")
    }

    /// A dismissal's `done` names the row's folder: it clears the
    /// session-less wait in that folder and leaves the agent's session-less
    /// wait in another folder red.
    func testASessionlessDoneWithAFolderClearsOnlyThatFolder() {
        let b = book(tsv([
            ["copilot", "permission", "\(now - 5000)", "a", "", "/r"],
            ["copilot", "permission", "\(now - 4000)", "b", "", "/q"],
            ["copilot", "done", "\(now - 1000)", "", "", "/r"],
        ]))
        XCTAssertEqual(state(b, SessionKey(.copilot, "", cwd: "/r")), "working")
        XCTAssertEqual(state(b, SessionKey(.copilot, "", cwd: "/q")), "blocked:permission")
    }

    /// The last step: the newest tool line that names a tool, rebuilt by
    /// replaying the log; a tool line with no tool (Cursor, OpenCode
    /// activity) is no step.
    func testTheLastToolStepIsKept() throws {
        var rows = [["claude", "working", "\(now - 60_000)", "Fix the login test", "s1", "/p"]]
        for index in 0..<7 {
            rows.append(["claude", "tool", "\(now - 50_000 + Int64(index) * 1000)", "target \(index)", "s1", "/p", "", "", "", "Tool\(index)"])
        }
        rows.append(["claude", "tool", "\(now - 1000)", "", "s1", "/p"])
        let session = try XCTUnwrap(book(tsv(rows)).sessions[SessionKey(.claude, "s1")])
        XCTAssertEqual(session.lastStep?.tool, "Tool6")
        XCTAssertEqual(session.lastStep?.target, "target 6")
        XCTAssertEqual(session.lastStep?.ms, now - 44_000)
        XCTAssertEqual(session.turnSteps, 7)
        XCTAssertEqual(session.turnStartMs, now - 60_000, "the prompt started the turn")
        XCTAssertEqual(session.title, "Fix the login test")
        XCTAssertEqual(session.lastPrompt, "Fix the login test")
    }

    /// The title is the first prompt that says something; "continue" is
    /// the latest prompt, never the title. A new prompt starts a new turn.
    func testTheTitleIsTheFirstMeaningfulPrompt() throws {
        let b = book(tsv([
            ["codex", "working", "\(now - 9000)", "继续", "x1", "/p"],
            ["codex", "working", "\(now - 8000)", "Port the parser to Swift", "x1", "/p"],
            ["codex", "turn", "\(now - 5000)", "Ported.", "x1", "/p"],
            ["codex", "working", "\(now - 2000)", "continue", "x1", "/p"],
        ]))
        let session = try XCTUnwrap(b.sessions[SessionKey(.codex, "x1")])
        XCTAssertEqual(session.title, "Port the parser to Swift")
        XCTAssertEqual(session.lastPrompt, "continue")
        XCTAssertEqual(session.turnStartMs, now - 2000)
        XCTAssertEqual(session.lastWords, "Ported.", "the last words stay until the next turn says something")
    }

    /// A `failed` turn is the session's last error — its last words are
    /// left alone — until the next prompt.
    func testAFailedTurnIsTheLastErrorUntilTheNextPrompt() throws {
        let failed = tsv([
            ["claude", "turn", "\(now - 9000)", "All green.", "s1", "/p"],
            ["claude", "working", "\(now - 8000)", "Ship it", "s1", "/p"],
            ["claude", "failed", "\(now - 5000)", "API Error: Rate limit reached", "s1", "/p"],
        ])
        let session = try XCTUnwrap(book(failed).sessions[SessionKey(.claude, "s1")])
        XCTAssertEqual(session.lastError, "API Error: Rate limit reached")
        XCTAssertEqual(session.lastWords, "All green.")
        XCTAssertEqual(HookFeed.word(session.state), "turn", "a failed turn is your turn, never red")
        let next = failed + tsv([["claude", "working", "\(now - 1000)", "Try again", "s1", "/p"]])
        XCTAssertEqual(book(next).sessions[SessionKey(.claude, "s1")]?.lastError, "")
    }

    func testStopKeepsAFreshPermissionWithinGrace() {
        // The order of Claude's events is not ours; a turn ending moments
        // after a permission was raised must not wipe it.
        let b = book(tsv([
            ["claude", "permission", "\(now - 1000)", "approve", "s1", "/p"],
            ["claude", "turn", "\(now)", "", "s1", ""],
        ]))
        XCTAssertEqual(state(b, SessionKey(.claude, "s1")), "blocked:permission", "recent permission survives a Stop")
    }

    func testStopClearsAnAgedPermissionAndLeavesYourTurn() {
        let old = now - SessionBook.stopGraceMs - 5000
        let b = book(tsv([
            ["claude", "permission", "\(old)", "approve", "s1", "/p"],
            ["claude", "turn", "\(now)", "", "s1", ""],
        ]))
        XCTAssertEqual(state(b, SessionKey(.claude, "s1")), "turn", "the permission is gone; what is left is not red")
    }

    /// A wait whose process Pulse cannot see is not red forever: past the
    /// idle bound it is shown as recent (the projection's rule).
    func testAnUnprovableWaitGoesQuietAfterTheIdleBound() throws {
        let b = book(tsv([["claude", "permission", "\(now - 1000)", "old", "s1", "/p"]]))
        let session = try XCTUnwrap(b.sessions[SessionKey(.claude, "s1")])
        XCTAssertEqual(
            TrayState.status(of: session, nowMs: now),
            .needsYou(Block(kind: .permission, ask: "old", sinceMs: now - 1000, tool: "old"))
        )
        XCTAssertEqual(TrayState.status(of: session, nowMs: now + TrayState.idleBoundMs + 1), .recent(.quiet))
    }

    func testUnknownKindNeverRaisesWaiting() {
        XCTAssertTrue(book(tsv([["claude", "subagent_start", "\(now)", "", "s1", "/p"]])).sessions.isEmpty)
        let b = book(tsv([["copilot", "totally_fake_kind", "\(now)", "nope", "s1", "/p"]]))
        XCTAssertTrue(b.sessions.isEmpty, "free-text kinds must never light Waiting")
    }

    func testProtocolHeaderIsIgnoredAsComment() {
        let b = book(AttentionProtocol.Header(next: 1, gen: "g1").line + tsv([
            ["copilot", "waiting", "\(now - 1000)", "Need choice", "j1", "/w"],
        ]))
        XCTAssertEqual(Array(b.sessions.keys), [SessionKey(.copilot, "j1")])
        XCTAssertEqual(state(b, SessionKey(.copilot, "j1")), "blocked:waiting")
    }

    func testCommentsAndShortRowsAreSkipped() {
        XCTAssertTrue(book("# header\nclaude\tpermission\n\n").sessions.isEmpty)
    }

    /// v9 is exactly seventeen columns, with a positive `seq`. A shorter
    /// line (a v8 line of fifteen), a longer one, or one without a number is
    /// not read.
    func testALineWithAnotherColumnCountIsNotRead() throws {
        let v9 = "7\t\(now - 1000)\tclaude\tpermission\tPermissionRequest\ts1\t\t/p\t4242\t\ttmux:%3\tBash\t\t\t\t\tBash: ls\n"
        let v8 = "7\t\(now - 1000)\tclaude\tpermission\tPermissionRequest\ts1\t\t/p\t4242\t\ttmux:%3\tBash\t\t\tBash: ls\n"
        let long = "7\t\(now - 1000)\tclaude\tpermission\tPermissionRequest\ts1\t\t/p\t4242\t\ttmux:%3\tBash\t\t\t\t\tBash: ls\t\n"
        let unnumbered = "0\t\(now - 1000)\tclaude\tpermission\tPermissionRequest\ts1\t\t/p\t4242\t\ttmux:%3\tBash\t\t\t\t\tBash: ls\n"
        XCTAssertTrue(book(v8).sessions.isEmpty, "a v8 line is not read")
        XCTAssertTrue(book(long).sessions.isEmpty)
        XCTAssertTrue(book(unnumbered).sessions.isEmpty)
        let session = try XCTUnwrap(book(v9).sessions[SessionKey(.claude, "s1")])
        XCTAssertEqual(session.pid, 4242)
        XCTAssertEqual(session.landing, "tmux:%3")
        XCTAssertEqual(block(book(v9), SessionKey(.claude, "s1"))?.tool, "Bash")
        XCTAssertEqual(block(book(v9), SessionKey(.claude, "s1"))?.ask, "Bash: ls")
    }

    /// A hand-written blocked line for an agent whose hooks cannot
    /// report a block is not a wait; its turn still is its turn.
    func testAWaitingNoneAgentIsNeverBlockedByALine() {
        let b = book(tsv([
            ["codex", "permission", "\(now - 3000)", "approve", "x1", "/p"],
            ["cursor", "question", "\(now - 2000)", "which?", "c1", "/p"],
            ["codex", "turn", "\(now - 1000)", "", "x2", "/p"],
        ]))
        XCTAssertEqual(Array(b.sessions.keys), [SessionKey(.codex, "x2")])
        XCTAssertEqual(state(b, SessionKey(.codex, "x2")), "turn")
    }

    /// The lifecycle kinds each say what the session does next. An end with
    /// no reason ends the session, not the result nobody has looked at.
    func testStartWorkingAndEndAfterATurn() {
        let ended = book(tsv([
            ["claude", "working", "\(now - 5000)", "", "s1", "/p"],
            ["claude", "end", "\(now - 1000)", "", "s1", "/p"],
        ]))
        XCTAssertEqual(state(ended, SessionKey(.claude, "s1")), "ended")
        let expected = ["start": "idle", "working": "working", "end": "turn"]
        for (kind, word) in expected {
            let b = book(tsv([
                ["claude", "turn", "\(now - 5000)", "", "s1", "/p"],
                ["claude", kind, "\(now - 1000)", "", "s1", "/p"],
            ]))
            XCTAssertEqual(state(b, SessionKey(.claude, "s1")), word, kind)
        }
    }

    func testALaterSilentEventDoesNotEraseTheReason() throws {
        // One approval makes Claude raise both Notification and
        // PermissionRequest; only one carries text and the order is not ours.
        let b = book(tsv([
            ["claude", "permission", "\(now - 2000)", "Bash: npm run build", "c1", "/w"],
            ["claude", "permission", "\(now - 1000)", "", "c1", "/w"],
        ]))
        let wait = try XCTUnwrap(block(b, SessionKey(.claude, "c1")))
        XCTAssertEqual(wait.ask, "Bash: npm run build")
        XCTAssertEqual(wait.sinceMs, now - 2000, "a same-kind re-raise inside the grace is the same block — the first raise owns the clock")
    }
}

final class PulseHookReceiverTests: XCTestCase {
    private var tempHome: URL!
    /// This test's own event log — an explicit file, never a global
    /// override (suites run in parallel).
    private var log: URL!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-hook-recv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        log = tempHome.appendingPathComponent(EventLog.fileName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempHome)
    }

    /// A fixed answer for the agent pid and landing handles.
    private let located: (AgentID, [String: String]) -> (pid: Int32, landing: String) = { _, _ in
        (4242, "tmux:%3;tty:/dev/ttys004")
    }

    /// Run one vendor event through the receiver, as its installed hook does.
    /// `argv`: the agent process's arguments, as the receiver would read
    /// them — never this Mac's real process table.
    @discardableResult
    private func deliver(
        _ agent: String, _ event: String, _ payload: String,
        locate: ((AgentID, [String: String]) -> (pid: Int32, landing: String))? = nil,
        argv: [String]? = nil
    ) -> Int32 {
        var arguments = ["PulseBar", "--hook", agent]
        if !event.isEmpty { arguments.append(event) }
        return PulseHookReceiver.run(
            arguments: arguments, stdin: payload, logURL: log, locate: locate ?? located,
            argumentsOf: { _, _ in argv }
        )
    }

    /// Every line the receiver wrote, `ignored` ones too.
    private func heard() -> [AttentionRecord] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { AttentionRecord(line: $0) }
    }

    /// The lines that are state.
    private func records() -> [AttentionRecord] {
        heard().filter { $0.kind != .ignored }
    }

    /// Why each ignored line was ignored.
    private func ignored() -> [String] {
        heard().filter { $0.kind == .ignored }.map(\.message)
    }

    /// Everything but activity.
    private func blocksAndTurns() -> [AttentionRecord] {
        records().filter { !$0.kind.isActivity }
    }

    private func kinds() -> [String] {
        blocksAndTurns().map(\.kind.rawValue)
    }

    // MARK: - The protocol's own words

    /// A line's kind is one of the v9 kinds, spelled as written — no alias,
    /// no vendor word, no guess.
    func testTheLogReadsOnlyTheV8Kinds() {
        for kind in AttentionKind.allCases {
            XCTAssertEqual(AttentionProtocol.kind(kind.rawValue), kind)
        }
        for word in ["stop", "idle_prompt", "elicitation_dialog", "permission_prompt", "agent-turn-complete",
                     "exec_approval_request", "activity", "Permission", " turn", ""] {
            XCTAssertNil(AttentionProtocol.kind(word), word)
        }
        XCTAssertNotEqual(AttentionProtocol.kind("idle")?.isBlocking, true,
                          "Claude's idle_prompt is a 60 s timer after every finished turn — not a block")
    }

    /// v9: seventeen columns — `seq ms agent kind event session sub cwd pid
    /// front landing tool err took cat meta message` — and a record survives
    /// its own line.
    func testAV8RecordRoundTrips() throws {
        let record = AttentionRecord(
            agent: .claude, kind: .permission, ms: 1_800_000_000_000,
            message: "Bash: npm test", session: "s1", cwd: "/w", front: false,
            pid: 4242, landing: "tmux:%3;tty:/dev/ttys004", tool: "Bash", event: "PermissionRequest", seq: 42,
            sub: "agent-7"
        )
        let columns = record.line.split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertEqual(columns.count, AttentionProtocol.columnCount)
        XCTAssertEqual(columns.map(String.init), [
            "42", "1800000000000", "claude", "permission", "PermissionRequest", "s1", "agent-7", "/w", "4242", "0",
            "tmux:%3;tty:/dev/ttys004", "Bash", "", "", "", "", "Bash: npm test",
        ])
        XCTAssertEqual(AttentionRecord(line: record.line), record)
        let step = AttentionRecord(agent: .pi, kind: .tool, ms: 1, message: "swift test", session: "p1", tool: "bash", seq: 3, failed: true, tookMs: 1500)
        let stepColumns = step.line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(stepColumns[12], "1", "err")
        XCTAssertEqual(stepColumns[13], "1500", "took")
        XCTAssertEqual(AttentionRecord(line: step.line), step)
        XCTAssertEqual(AttentionRecord(line: "1\t1\tpi\ttool\t\tp\t\t/p\t\t\t\tbash\tyes\t-4\t\t\tls")?.failed, false, "only 1 is a failure")
        XCTAssertEqual(AttentionRecord(line: "1\t1\tpi\ttool\t\tp\t\t/p\t\t\t\tbash\tyes\t-4\t\t\tls")?.tookMs, 0, "a duration is positive")
        XCTAssertNil(AttentionRecord(line: "1\t1\tpi\ttool\t\tp\t\t/p\t\t\t\tbash\t\t\tShell\t\tls")?.category, "a category is spelled as the protocol spells it")
        let unknown = AttentionRecord(agent: .codex, kind: .turn, ms: 1, seq: 1)
        XCTAssertEqual(AttentionRecord(line: unknown.line), unknown, "empty columns stay empty")
        XCTAssertNil(AttentionRecord(line: AttentionRecord(agent: .codex, kind: .turn, ms: 1).line), "a line with no seq is not read")
        XCTAssertNil(AttentionRecord(line: "1\t1\tclaude\tpermission\t\ts\t\t/p\t\t\t\t\t\t\t\tx"), "a sixteen-column line is not read")
        XCTAssertNil(AttentionRecord(line: "1\t1\tgoose\tpermission\t\ts\t\t/p\t\t\t\t\t\t\t\t\tx"), "an unknown agent is not read")
        XCTAssertEqual(AttentionRecord(line: "1\t1\tcursor-agent\tturn\tstop\ts\t\t/p\t\t\t\t\t\t\t\t\t")?.agent, .cursor, "an alias reads as its agent")
        let header = AttentionProtocol.Header(next: 43, gen: "g42")
        XCTAssertTrue(header.line.hasPrefix("# pulse-events v11 next=43 gen=g42 "))
        XCTAssertTrue(header.line.hasSuffix("\n"))
        XCTAssertEqual(AttentionProtocol.Header(line: header.line.trimmingCharacters(in: .newlines)), header)
        XCTAssertNil(AttentionProtocol.Header(line: "# pulse-events v8 next=43 gen=g42 (seq)"), "a v8 log has no v11 header")
        XCTAssertNil(AttentionProtocol.Header(line: "# pulse-events v11 gen=g42"), "a header names its next seq")
        XCTAssertEqual(AttentionProtocol.kind("tool"), .tool)
        XCTAssertFalse(AttentionKind.tool.isOpen)
        XCTAssertTrue(AttentionKind.failed.isOpen)
        XCTAssertFalse(AttentionKind.ignored.isOpen)
    }

    // MARK: - Claude (code.claude.com/docs/en/hooks)

    func testClaudePermissionRequestIsABlockThatNamesTheAsk() throws {
        deliver("claude", "PermissionRequest", #"""
        {"session_id":"c9","transcript_path":"/Users/me/.claude/projects/w/c9.jsonl","cwd":"/w",
         "permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash",
         "tool_input":{"command":"npm run build","description":"Build"}}
        """#)
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(record.kind, .permission)
        XCTAssertEqual(record.event, "PermissionRequest", "the vendor's own event name")
        XCTAssertEqual(record.seq, 1, "the first line of a new log")
        XCTAssertEqual(record.message, "Bash: npm run build")
        XCTAssertEqual(record.session, "c9")
        XCTAssertEqual(record.cwd, "/w")
        XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains("c9.jsonl"), "a transcript path is never written")
        XCTAssertEqual(record.pid, 4242)
        XCTAssertEqual(record.landing, "tmux:%3;tty:/dev/ttys004")
    }

    /// One vendor event in, one line out, per agent: the v9 kind it writes
    /// and its words — or an `ignored` line, and why, for an event Pulse does
    /// not install (a gating one, Codex's early PermissionRequest, the
    /// protocol's own word), and for a notice that is not the session's
    /// own (a Copilot background agent's idle).
    func testEachAgentsEventWritesOneLine() throws {
        let notInstalled = PulseHookReceiver.Ignored.notInstalled.rawValue
        let cases: [(agent: String, event: String, payload: String, kind: AttentionKind, message: String?)] = [
            ("claude", "PermissionRequest", #"{"session_id":"c1","cwd":"/w","tool_name":"AskUserQuestion","tool_input":{}}"#, .question, nil),
            ("claude", "PostToolUseFailure", #"{"session_id":"s1","cwd":"/w","tool_name":"Bash","tool_input":{"command":"npm test"},"error":"exit 1"}"#, .tool, "npm test"),
            ("claude", "PreToolUse", #"{"session_id":"c2","cwd":"/w","tool_name":"Bash"}"#, .ignored, notInstalled),
            ("codex", "UserPromptSubmit", #"{"session_id":"x1","turn_id":"t1","cwd":"/w","hook_event_name":"UserPromptSubmit","prompt":"Add a retry"}"#, .working, "Add a retry"),
            ("codex", "Stop", #"{"session_id":"x1","turn_id":"t1","transcript_path":null,"cwd":"/w","model":"gpt-5","stop_hook_active":false,"last_assistant_message":"Done."}"#, .turn, "Done."),
            ("codex", "PermissionRequest", #"{"session_id":"x4","tool_name":"Bash"}"#, .ignored, notInstalled),
            ("codex", "permission", #"{"session_id":"x3","message":"Approve shell"}"#, .ignored, notInstalled),
            ("cursor", "permission", #"{"conversation_id":"cu1","message":"approve"}"#, .ignored, notInstalled),
            ("cursor", "beforeShellExecution", #"{"conversation_id":"cu1","command":"rm -rf build"}"#, .ignored, notInstalled),
            ("cursor", "afterTabFileEdit", #"{"conversation_id":"cu2","file_path":"/w/a"}"#, .ignored, notInstalled),
            ("copilot", "notification", #"{"sessionId":"cp1","cwd":"/w","message":"Copilot wants to run: npm test","title":"Permission needed","notification_type":"permission_prompt"}"#, .permission, "Copilot wants to run: npm test"),
            ("copilot", "notification", #"{"sessionId":"cp1","cwd":"/w","message":"Which branch?","notification_type":"elicitation_dialog"}"#, .question, "Which branch?"),
            ("copilot", "notification", #"{"sessionId":"cp1","cwd":"/w","message":"Background agent idle","notification_type":"agent_idle"}"#, .ignored, nil),
            ("copilot", "agentStop", #"{"sessionId":"cp1","cwd":"/w","transcriptPath":"/Users/me/.copilot/session-state/cp1/events.jsonl","stopReason":"end_turn"}"#, .turn, nil),
            ("pi", "tool_execution_update", #"{"session_id":"p2","cwd":"/w"}"#, .ignored, notInstalled),
            ("pi", "agent_end", #"{"session_id":"p2","cwd":"/w"}"#, .ignored, notInstalled),
            ("pi", "turn_end", #"{"session_id":"p2","cwd":"/w"}"#, .ignored, notInstalled),
        ]
        for item in cases {
            try? FileManager.default.removeItem(at: log)
            deliver(item.agent, item.event, item.payload)
            let lines = heard()
            let name = "\(item.agent) \(item.event)"
            XCTAssertEqual(lines.count, 1, name)
            let line = try XCTUnwrap(lines.first, name)
            XCTAssertEqual(line.kind, item.kind, name)
            XCTAssertEqual(line.event, item.event, "\(name): heard under its own name")
            if let message = item.message { XCTAssertEqual(line.message, message, name) }
            XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains(".jsonl"), "\(name): a transcript path is never written")
        }
    }

    /// The question itself, not the tool's name — and the tool
    /// column says which tool will answer it.
    func testClaudeAskUserQuestionSaysTheQuestion() throws {
        deliver("claude", "PermissionRequest", #"""
        {"session_id":"c2","cwd":"/w","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion",
         "tool_input":{"questions":[{"question":"Which database should the cache use?","header":"DB",
         "options":[{"label":"Redis"},{"label":"SQLite"}],"multiSelect":false}]}}
        """#)
        deliver("claude", "PermissionRequest", ##"""
        {"session_id":"c3","cwd":"/w","hook_event_name":"PermissionRequest","tool_name":"ExitPlanMode",
         "tool_input":{"plan":"\n## Move the cache to Redis\n1. Add the client"}}
        """##)
        let question = try XCTUnwrap(records().first { $0.session == "c2" })
        XCTAssertEqual(question.kind, .question)
        XCTAssertEqual(question.message, "Which database should the cache use?")
        XCTAssertEqual(question.tool, "AskUserQuestion")
        let plan = try XCTUnwrap(records().first { $0.session == "c3" })
        XCTAssertEqual(plan.kind, .permission)
        XCTAssertEqual(plan.message, "Move the cache to Redis")
        XCTAssertEqual(Claude.planSummary("\n## Move the cache\n- step"), "Move the cache")
    }

    func testClaudeNotificationTypesMapByMeaning() {
        func note(_ type: String) {
            deliver("claude", "Notification", #"{"session_id":"n-\#(type)","cwd":"/w","hook_event_name":"Notification","message":"Claude needs your input","notification_type":"\#(type)"}"#)
        }
        note("permission_prompt")
        note("elicitation_dialog")
        note("agent_needs_input")
        note("idle_prompt")
        note("auth_success")
        XCTAssertEqual(kinds(), ["permission", "question", "idle"])
        XCTAssertEqual(ignored(), [
            PulseHookReceiver.Ignored.otherSession.rawValue,
            PulseHookReceiver.Ignored.silent.rawValue,
        ], "agent_needs_input may be another session's wait (agent view, a teammate, a billing notice); auth_success says nothing Pulse shows — each says so")
    }

    /// A permission request nobody can be shown — `dontAsk`, or `claude -p`
    /// without a permission host — is denied by Claude itself: an ignored
    /// line, never a red lamp. A `-p` run with `--permission-prompt-tool`
    /// (an SDK host) does ask.
    func testClaudeRequestNobodyCanSeeIsIgnored() {
        let request = #"{"session_id":"p1","cwd":"/w","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#
        let dontAsk = #"{"session_id":"p2","cwd":"/w","hook_event_name":"PermissionRequest","permission_mode":"dontAsk","tool_name":"Bash","tool_input":{"command":"ls"}}"#
        deliver("claude", "PermissionRequest", dontAsk, argv: ["claude"])
        deliver("claude", "PermissionRequest", request, argv: ["claude", "-p", "clean up"])
        deliver("claude", "PermissionRequest", request, argv: ["claude", "--print", "clean up"])
        XCTAssertEqual(kinds(), [])
        XCTAssertEqual(ignored(), Array(repeating: PulseHookReceiver.Ignored.noPrompt.rawValue, count: 3))
        XCTAssertEqual(heard().filter { $0.kind == .ignored }.map(\.session), ["p2", "p1", "p1"], "the session it was about")
        deliver("claude", "PermissionRequest", request, argv: ["claude", "-p", "--permission-prompt-tool", "stdio"])
        deliver("claude", "PermissionRequest", request, argv: ["claude", "--permission-prompt-tool=mcp__host__ask", "-p"])
        deliver("claude", "PermissionRequest", request, argv: ["claude", "--resume"])
        deliver("claude", "PermissionRequest", request, argv: nil)
        XCTAssertEqual(kinds(), ["permission", "permission", "permission", "permission"])
        let rule = AgentID.claude.spec.process
        XCTAssertTrue(rule.cannotPrompt(argv: ["/Users/me/.local/bin/claude", "-p", "hi"]))
        XCTAssertFalse(rule.cannotPrompt(argv: ["claude", "fix -p in the parser"]), "whole arguments only")
        XCTAssertFalse(AgentID.codex.spec.process.cannotPrompt(argv: ["codex", "-p", "work"]), "only an agent that says so")
    }

    /// A tool call that reached Claude as an abort (`is_interrupt`) is the
    /// person stopping the run, not a failed step.
    func testClaudeInterruptedToolIsStopped() throws {
        deliver("claude", "PostToolUseFailure", #"{"session_id":"s1","cwd":"/w","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"sleep 100"},"error":"Interrupted","is_interrupt":true}"#)
        deliver("claude", "PostToolUseFailure", #"{"session_id":"s1","cwd":"/w","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"npm test"},"error":"exit 1","is_interrupt":false}"#)
        XCTAssertEqual(records().map(\.kind), [.stopped, .tool])
        XCTAssertEqual(records().first?.message, "", "no words")
        XCTAssertEqual(records().last?.failed, true)
    }

    /// A step says what ran: an Agent call by its description (else its
    /// type), a Skill by its name, an MCP tool as "server · tool" — the
    /// tool's own name kept whole when the server's is long.
    func testClaudeStepsNameTasksSkillsAndMCPTools() {
        deliver("claude", "PostToolUse", #"{"session_id":"s1","cwd":"/w","tool_name":"Agent","tool_input":{"description":"Find API endpoints","prompt":"Look everywhere","subagent_type":"Explore"}}"#)
        deliver("claude", "PostToolUse", #"{"session_id":"s1","cwd":"/w","tool_name":"Task","tool_input":{"prompt":"Look","subagent_type":"Explore"}}"#)
        deliver("claude", "PostToolUse", #"{"session_id":"s1","cwd":"/w","tool_name":"Skill","tool_input":{"skill":"pdf","args":"report.pdf"}}"#)
        deliver("claude", "PostToolUse", #"{"session_id":"s1","cwd":"/w","tool_name":"mcp__memory__create_entities","tool_input":{"query":"cache"}}"#)
        deliver("claude", "PermissionRequest", #"{"session_id":"s2","cwd":"/w","tool_name":"Agent","tool_input":{"description":"Refactor auth","subagent_type":"general-purpose"}}"#)
        let tools = records().filter { $0.kind == .tool }
        XCTAssertEqual(tools.map(\.tool), ["Agent", "Task", "Skill", "memory · create_entities"])
        XCTAssertEqual(tools.map(\.message), ["Find API endpoints", "Explore", "pdf", "cache"])
        XCTAssertEqual(records().first { $0.kind == .permission }?.message, "Agent: Refactor auth")
        XCTAssertEqual(PulseHookReceiver.toolLabel("Bash"), "Bash")
        XCTAssertEqual(PulseHookReceiver.toolLabel("mcp__"), "mcp__")
        let longServer = "mcp__" + String(repeating: "s", count: 70) + "__download_file_content"
        let label = PulseHookReceiver.toolLabel(longServer)
        XCTAssertTrue(label.hasSuffix(" · download_file_content"), label)
        XCTAssertLessThanOrEqual(label.count, 64)
        XCTAssertEqual(PulseHookReceiver.toolLabel("mcp__x__" + String(repeating: "t", count: 70)).count, 64, "a tool name past the bound is the name alone, bounded")
    }

    /// Auto mode's denial and an automatic compaction are work going on —
    /// status lines with Pulse's own words, no tool column (a status that
    /// names a tool says it runs now) and none of the payload's prose; a
    /// manual `/compact` is the person at the prompt.
    func testClaudeDenialAndCompactionAreStatus() {
        deliver("claude", "PermissionDenied", #"{"session_id":"s1","cwd":"/w","permission_mode":"auto","tool_name":"Bash","tool_input":{"command":"rm -rf /tmp/build"},"reason":"[Irreversible Local Destruction]"}"#)
        deliver("claude", "PostCompact", #"{"session_id":"s1","cwd":"/w","trigger":"auto","compact_summary":"We discussed secrets"}"#)
        deliver("claude", "PostCompact", #"{"session_id":"s1","cwd":"/w","trigger":"manual","compact_summary":"We discussed secrets"}"#)
        let status = records().filter { $0.kind == .status }
        XCTAssertEqual(status.map(\.message), ["auto mode denied Bash", "compacted"])
        XCTAssertEqual(status.map(\.tool), ["", ""])
        XCTAssertEqual(status.map(\.event), ["PermissionDenied", "PostCompact"])
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.silent.rawValue])
        XCTAssertFalse(heard().contains { $0.message.contains("secrets") || $0.message.contains("Irreversible") })
    }

    /// A subagent's own start and end carry its `agent_id` (the line's
    /// sub); one that names none is never the main agent's.
    func testClaudeSubagentLifecycleCarriesItsId() {
        deliver("claude", "SubagentStart", #"{"session_id":"s1","cwd":"/w","agent_id":"agent-abc","agent_type":"Explore"}"#)
        deliver("claude", "SubagentStop", #"{"session_id":"s1","cwd":"/w","agent_id":"agent-abc","agent_type":"Explore","last_assistant_message":"Found 12","background_tasks":[{"id":"t1","type":"shell","status":"running"}]}"#)
        deliver("claude", "SubagentStop", #"{"session_id":"s1","cwd":"/w","agent_type":""}"#)
        XCTAssertEqual(records().map(\.kind), [.start, .turn])
        XCTAssertEqual(records().map(\.sub), ["agent-abc", "agent-abc"])
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.silent.rawValue])
    }

    /// Codex: Interrupt is the person stopping the turn; a subagent's
    /// prompt and its SubagentStop carry its `agent_id` — its own task and
    /// end, never the person's.
    func testCodexInterruptAndSubagents() {
        deliver("codex", "Interrupt", #"{"session_id":"t1","turn_id":"1","cwd":"/w","hook_event_name":"Interrupt","model":"m","permission_mode":"default"}"#)
        deliver("codex", "UserPromptSubmit", #"{"session_id":"t1","turn_id":"2","agent_id":"th-9","agent_type":"worker","cwd":"/w","prompt":"Index the repo"}"#)
        deliver("codex", "SubagentStop", #"{"session_id":"t1","turn_id":"2","agent_id":"th-9","agent_type":"worker","cwd":"/w","stop_hook_active":false,"last_assistant_message":"done"}"#)
        XCTAssertEqual(records().map(\.kind), [.stopped, .working, .turn])
        XCTAssertEqual(records().map(\.sub), ["", "th-9", "th-9"])
        XCTAssertEqual(records().map(\.event), ["Interrupt", "UserPromptSubmit", "SubagentStop"])
    }

    func testClaudeLifecycleAndTurn() {
        deliver("claude", "SessionStart", #"{"session_id":"s1","cwd":"/w","hook_event_name":"SessionStart","source":"startup"}"#)
        deliver("claude", "UserPromptSubmit", #"{"session_id":"s1","cwd":"/w","hook_event_name":"UserPromptSubmit","prompt":"Fix the login"}"#)
        deliver("claude", "PostToolUse", #"{"session_id":"s1","cwd":"/w","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"/w/a.swift"}}"#)
        deliver("claude", "Stop", #"{"session_id":"s1","cwd":"/w","hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"All tests pass."}"#)
        deliver("claude", "SessionEnd", #"{"session_id":"s1","cwd":"/w","hook_event_name":"SessionEnd","reason":"exit"}"#)
        XCTAssertEqual(records().map(\.kind.rawValue), ["start", "working", "tool", "turn", "end"], "one log, every event in order")
        XCTAssertEqual(records().map(\.seq), [1, 2, 3, 4, 5], "numbered in the order the lock granted")
        XCTAssertEqual(records().map(\.event), ["SessionStart", "UserPromptSubmit", "PostToolUse", "Stop", "SessionEnd"])
        XCTAssertEqual(records().first { $0.kind == .turn }?.message, "All tests pass.")
        XCTAssertEqual(records().first { $0.kind == .working }?.message, "Fix the login", "the prompt is the title's source")
        let tool = try? XCTUnwrap(records().first { $0.kind == .tool })
        XCTAssertEqual(tool?.tool, "Edit")
        XCTAssertEqual(tool?.message, "/w/a.swift")
        XCTAssertEqual(tool?.pid, 4242, "a tool line names its process too")
        XCTAssertNil(tool?.front, "front is only asked for what is owed")
    }

    /// A hook whose parent had exited is re-parented to
    /// launchd; pid 1 is never written.
    func testPidOneIsNeverWritten() throws {
        deliver("claude", "Stop", #"{"session_id":"s1","cwd":"/w"}"#, locate: { _, _ in (1, "") })
        let raw = try String(contentsOf: log, encoding: .utf8)
        let line = try XCTUnwrap(raw.split(separator: "\n").first { !$0.hasPrefix("#") })
        XCTAssertEqual(line.split(separator: "\t", omittingEmptySubsequences: false)[8], "")
        XCTAssertEqual(records().first?.pid, 0)
        let parents: [Int32: Int32] = [300: 1]
        XCTAssertEqual(
            HookLanding.agentPID(agent: .claude, start: 1, parentOf: { parents[$0] }, argumentsOf: { _ in nil }),
            0,
            "the chain starts at launchd: unknown"
        )
    }

    /// Claude's StopFailure: a `failed` turn, with the error in its own
    /// words.
    func testClaudeStopFailureCarriesItsError() throws {
        deliver("claude", "StopFailure", #"{"session_id":"s1","cwd":"/w","hook_event_name":"StopFailure","error":"rate_limit","last_assistant_message":"API Error: Rate limit reached"}"#)
        let line = try XCTUnwrap(records().first)
        XCTAssertEqual(line.kind, .failed)
        XCTAssertEqual(line.tool, "")
        XCTAssertEqual(line.message, "API Error: Rate limit reached")
        XCTAssertEqual(PulseHookReceiver.errorMessage(from: ["error": "rate_limit"]), "rate_limit")
        XCTAssertEqual(PulseHookReceiver.errorMessage(from: ["error": ["message": "boom"]]), "boom")
    }

    /// The event is the installed command's argument; an entry that names
    /// none writes nothing — the payload's own name is not read.
    func testAnEntryThatNamesNoEventWritesNothing() {
        deliver("claude", "", #"{"hook_event_name":"PermissionRequest","tool_name":"Edit","tool_input":{"file_path":"/w/a"},"session_id":"c1"}"#)
        XCTAssertEqual(kinds(), [])
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.noEvent.rawValue])
    }

    // MARK: - Copilot CLI (github/docs hooks-reference.md)

    /// Copilot sends `toolArgs` as a JSON string: its command or path is the
    /// step's target. An unrecoverable error ends the turn with its message.
    func testCopilotToolArgsAsAStringNameTheTarget() throws {
        deliver("copilot", "userPromptSubmitted", #"{"sessionId":"cp2","cwd":"/w","prompt":"Run the tests"}"#)
        deliver("copilot", "postToolUse", #"{"sessionId":"cp2","cwd":"/w","toolName":"bash","toolArgs":"{\"command\":\"npm test\",\"description\":\"Run tests\"}"}"#)
        deliver("copilot", "postToolUse", #"{"sessionId":"cp2","cwd":"/w","toolName":"view","toolArgs":"{\"path\":\"/w/README.md\"}"}"#)
        deliver("copilot", "errorOccurred", #"{"sessionId":"cp2","cwd":"/w","recoverable":false,"error":{"message":"Model unavailable","name":"Error"}}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.working, .tool, .tool, .failed])
        XCTAssertEqual(lines[0].message, "Run the tests")
        XCTAssertEqual(lines[1].tool, "bash")
        XCTAssertEqual(lines[1].message, "npm test")
        XCTAssertEqual(lines[2].message, "/w/README.md")
        XCTAssertEqual(lines[3].message, "Model unavailable")
        XCTAssertNil(PulseHookReceiver.toolInput(["toolArgs": "not json"]))
    }

    /// Copilot: a `-p` run's `initialPrompt` names the session; a
    /// subagent's start is a status of that subagent's; an automatic
    /// compaction is work going on, a manual one says nothing.
    func testCopilotStartPromptSubagentAndCompaction() throws {
        deliver("copilot", "sessionStart", #"{"sessionId":"cp3","cwd":"/w","source":"new","initialPrompt":"Bump the version\nand tag it"}"#)
        deliver("copilot", "subagentStart", #"{"sessionId":"cp3","cwd":"/w","transcriptPath":"/t","agentName":"explore","agentDisplayName":"Explore"}"#)
        deliver("copilot", "preCompact", #"{"sessionId":"cp3","cwd":"/w","transcriptPath":"/t","trigger":"auto","customInstructions":""}"#)
        deliver("copilot", "preCompact", #"{"sessionId":"cp3","cwd":"/w","transcriptPath":"/t","trigger":"manual","customInstructions":""}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.start, .status, .status])
        XCTAssertEqual(lines[0].message, "Bump the version and tag it", "the run's prompt is its name")
        XCTAssertEqual(lines[1].sub, "", "the main agent says it started one: no speaker by that name ever speaks again")
        XCTAssertEqual(lines[1].meta.agentType, "explore")
        XCTAssertEqual(lines[1].message, "subagent started")
        XCTAssertEqual(lines[1].tool, "")
        XCTAssertEqual(lines[2].message, "compacting")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.silent.rawValue])
        deliver("copilot", "sessionStart", #"{"sessionId":"cp4","cwd":"/w","source":"startup"}"#)
        XCTAssertEqual(records().last?.message, "", "an interactive start has no name")
    }

    // MARK: - OpenCode (plugin events, 1.x and 2.x)

    /// 1.x: the plugin sends a tool part's start and its end, and a user
    /// message's first text: what runs now, a step (failed, how long), the
    /// prompt. A title change is a `title` line.
    func testOpenCodeLegacyStepsPromptAndTitle() throws {
        deliver("opencode", "message.part.updated", #"{"sessionID":"ses_2","directory":"/w","phase":"prompt","prompt":"Fix the login test"}"#)
        deliver("opencode", "message.part.updated", #"{"sessionID":"ses_2","directory":"/w","phase":"running","tool_name":"bash","target":"npm test"}"#)
        deliver("opencode", "message.part.updated", #"{"sessionID":"ses_2","directory":"/w","phase":"done","tool_name":"bash","target":"npm test","is_error":true,"duration_ms":4200}"#)
        deliver("opencode", "session.updated", #"{"sessionID":"ses_2","directory":"/w","session_name":"Login test fix"}"#)
        deliver("opencode", "message.part.updated", #"{"sessionID":"ses_2","directory":"/w"}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.working, .status, .tool, .title])
        XCTAssertEqual(lines[0].message, "Fix the login test")
        XCTAssertEqual(lines[1].tool, "bash")
        XCTAssertEqual(lines[1].message, "npm test")
        XCTAssertEqual(lines[2].tool, "bash")
        XCTAssertTrue(lines[2].failed)
        XCTAssertEqual(lines[2].tookMs, 4200)
        XCTAssertEqual(lines[3].message, "Login test fix")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.silent.rawValue], "a part with no phase is no step")
    }

    /// 1.x `session.error`: Esc (`MessageAbortedError`) is the person
    /// stopping the run; an overflow OpenCode compacts away is work going
    /// on; any other error ends the turn; one that names no session is
    /// heard and belongs to no row.
    func testOpenCodeErrorsByName() throws {
        deliver("opencode", "session.error", #"{"sessionID":"ses_3","directory":"/w","error":"The operation was aborted","error_name":"MessageAbortedError"}"#)
        deliver("opencode", "session.error", #"{"sessionID":"ses_3","directory":"/w","error":"prompt is too long","error_name":"ContextOverflowError"}"#)
        deliver("opencode", "session.error", #"{"sessionID":"ses_3","directory":"/w","error":"Model unavailable","error_name":"APIError"}"#)
        deliver("opencode", "session.error", #"{"sessionID":"","directory":"/w","error":"Failed to load plugin","error_name":"UnknownError"}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.stopped, .status, .failed])
        XCTAssertEqual(lines[0].message, "", "a stop has no words")
        XCTAssertEqual(lines[1].message, "compacting")
        XCTAssertEqual(lines[2].message, "Model unavailable")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.noSession.rawValue])
    }

    /// Two asks open at once: the first answer says one is still open and
    /// is heard as nothing; the last one clears the block.
    func testOpenCodeAnAnswerWithAsksStillOpenIsNotTheAnswer() throws {
        deliver("opencode", "permission.asked", #"{"sessionID":"ses_4","directory":"/w","permission":"bash","patterns":["rm a"],"tool_name":"bash"}"#)
        deliver("opencode", "permission.asked", #"{"sessionID":"ses_4","directory":"/w","permission":"edit","patterns":["b.ts"],"tool_name":"write"}"#)
        deliver("opencode", "permission.replied", #"{"sessionID":"ses_4","directory":"/w","pending":1}"#)
        deliver("opencode", "permission.replied", #"{"sessionID":"ses_4","directory":"/w","pending":0}"#)
        XCTAssertEqual(kinds(), ["permission", "permission", "done"])
        XCTAssertEqual(records().first?.tool, "bash", "the ask names the asking tool")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.silent.rawValue])
    }

    /// 2.x: a run's start and its prompt, a tool's call and its end, a
    /// form (the question tool), and the run's end — success, failure, or
    /// the person's interrupt.
    func testOpenCodeCurrentRunToolsFormsAndEnds() throws {
        deliver("opencode", "session.created", #"{"sessionID":"ses_5","directory":"/w","session_name":"Port the cache"}"#)
        deliver("opencode", "session.execution.started", #"{"sessionID":"ses_5","directory":"/w"}"#)
        deliver("opencode", "session.inbox.enqueued", #"{"sessionID":"ses_5","directory":"/w","prompt":"Move the cache to Redis"}"#)
        deliver("opencode", "session.tool.called", #"{"sessionID":"ses_5","directory":"/w","tool_name":"read","target":"src/cache.ts"}"#)
        deliver("opencode", "session.tool.success", #"{"sessionID":"ses_5","directory":"/w","tool_name":"read","target":"src/cache.ts","is_error":false,"duration_ms":30}"#)
        deliver("opencode", "session.tool.failed", #"{"sessionID":"ses_5","directory":"/w","tool_name":"bash","target":"redis-cli ping","is_error":true,"duration_ms":900}"#)
        deliver("opencode", "form.created", #"{"sessionID":"ses_5","directory":"/w","questions":[{"question":"Which Redis host?","header":"Host"}]}"#)
        deliver("opencode", "form.replied", #"{"sessionID":"ses_5","directory":"/w","pending":0}"#)
        deliver("opencode", "session.execution.failed", #"{"sessionID":"ses_5","directory":"/w","error":"Rate limited","error_name":"api"}"#)
        deliver("opencode", "session.execution.interrupted", #"{"sessionID":"ses_5","directory":"/w","reason":"user"}"#)
        deliver("opencode", "session.execution.interrupted", #"{"sessionID":"ses_5","directory":"/w","reason":"superseded"}"#)
        deliver("opencode", "session.execution.succeeded", #"{"sessionID":"ses_5","directory":"/w"}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.start, .working, .working, .status, .tool, .tool, .question, .done, .failed, .stopped, .turn])
        XCTAssertEqual(lines[0].message, "Port the cache")
        XCTAssertEqual(lines[2].message, "Move the cache to Redis")
        XCTAssertEqual(lines[4].tool, "read")
        XCTAssertEqual(lines[4].message, "src/cache.ts")
        XCTAssertTrue(lines[5].failed)
        XCTAssertEqual(lines[6].message, "Which Redis host?")
        XCTAssertEqual(lines[8].message, "Rate limited")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.silent.rawValue], "a superseded run says nothing")
    }


    func testOpenCodePermissionAskedThenReplied() throws {
        deliver("opencode", "permission.asked", #"{"sessionID":"ses_1","directory":"/w","permission":"bash","patterns":["npm test"]}"#)
        let block = try XCTUnwrap(records().first)
        XCTAssertEqual(block.kind, .permission)
        XCTAssertEqual(block.message, "bash: npm test")
        XCTAssertEqual(block.session, "ses_1")
        XCTAssertEqual(block.cwd, "/w")
        deliver("opencode", "permission.replied", #"{"sessionID":"ses_1","directory":"/w"}"#)
        deliver("opencode", "question.asked", #"{"sessionID":"ses_1","directory":"/w","questions":[{"question":"Which database?","header":"DB"}]}"#)
        deliver("opencode", "session.status", #"{"sessionID":"ses_1","directory":"/w","status":"busy"}"#)
        deliver("opencode", "session.idle", #"{"sessionID":"ses_1","directory":"/w"}"#)
        XCTAssertEqual(kinds(), ["permission", "done", "question", "turn"])
        XCTAssertEqual(records().filter(\.kind.isActivity).map(\.kind), [.status], "busy is work going on — its own kind")
        XCTAssertEqual(records()[2].message, "Which database?")
        var book = SessionBook()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // The grace is about the turn: replay the block and the turn alone.
        for record in blocksAndTurns() { book.apply(record, nowMs: nowMs) }
        XCTAssertEqual(HookFeed.word(book.sessions[SessionKey(.opencode, "ses_1")]?.state), "blocked:question", "an idle moments after a question does not wipe it (stop grace)")
    }

    // MARK: - Cursor (hooks.json, observe-only events)

    /// Cursor's turn names its folder by its workspace, and never its
    /// transcript.
    func testCursorStopIsYourTurn() throws {
        deliver("cursor", "stop", #"{"conversation_id":"cu1","generation_id":"g1","model":"gpt-5","hook_event_name":"stop","cursor_version":"1.7","workspace_roots":["/Users/me/app"],"transcript_path":"/Users/me/.cursor/projects/app/cu1.jsonl","status":"completed","loop_count":0}"#)
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(kinds(), ["turn"])
        XCTAssertEqual(record.session, "cu1")
        XCTAssertEqual(record.cwd, "/Users/me/app")
        XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains("cu1.jsonl"))
    }

    /// Cursor's `after*` events are its steps: the shell command (and how
    /// long it ran), the edited file relative to its workspace, the MCP
    /// tool by its name (the payload names no server). A reply names no tool: its text is the
    /// turn's last words so far. `stop` says how the turn ended.
    func testCursorAfterEventsAreStepsAndItsReplyIsTheLastWords() throws {
        deliver("cursor", "afterShellExecution", #"{"conversation_id":"cu3","workspace_roots":["/Users/me/app"],"command":"npm test","output":"ok","duration":1200}"#)
        deliver("cursor", "afterFileEdit", #"{"conversation_id":"cu3","workspace_roots":["/Users/me/app"],"file_path":"/Users/me/app/src/login.ts","edits":[{"old_string":"a","new_string":"b"}]}"#)
        deliver("cursor", "afterMCPExecution", #"{"conversation_id":"cu3","workspace_roots":["/Users/me/app"],"tool_name":"create_issue","server_name":"linear","tool_input":"{}","result_json":"{}"}"#)
        deliver("cursor", "afterAgentResponse", #"{"conversation_id":"cu3","workspace_roots":["/Users/me/app"],"text":"All tests pass.\nDone."}"#)
        deliver("cursor", "stop", #"{"conversation_id":"cu3","workspace_roots":["/Users/me/app"],"status":"error","loop_count":0}"#)
        deliver("cursor", "stop", #"{"conversation_id":"cu3","workspace_roots":["/Users/me/app"],"status":"aborted","loop_count":0}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.tool, .tool, .tool, .tool, .failed, .stopped])
        XCTAssertEqual(lines[0].tool, "Shell")
        XCTAssertEqual(lines[0].message, "npm test")
        XCTAssertEqual(lines[0].tookMs, 1200)
        XCTAssertEqual(lines[1].tool, "Edit")
        XCTAssertEqual(lines[1].message, "src/login.ts", "short: relative to the workspace")
        XCTAssertEqual(lines[2].tool, "create_issue", "the payload names its tool, not a server")
        XCTAssertEqual(lines[2].category, .mcp)
        XCTAssertEqual(lines[3].tool, "", "a reply names no tool")
        XCTAssertEqual(lines[3].message, "All tests pass.\nDone.")
        XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains("old_string"), "an edit's text is never read")
        XCTAssertEqual(Cursor.shortPath(["file_path": "/elsewhere/x.swift"]), "x.swift")
        XCTAssertEqual(Cursor.duration(["duration": -5]), 0)
    }

    /// Cursor's session is its conversation: `sessionStart` carries both a
    /// `session_id` and the `conversation_id`, the tool events only the
    /// conversation — every line lands on one session.
    func testCursorPrefersTheConversationOverTheSession() throws {
        deliver("cursor", "sessionStart", #"{"session_id":"sess-9","conversation_id":"conv-9","workspace_roots":["/w"]}"#)
        deliver("cursor", "afterShellExecution", #"{"conversation_id":"conv-9","workspace_roots":["/w"],"command":"ls"}"#)
        deliver("cursor", "stop", #"{"conversation_id":"conv-9","workspace_roots":["/w"],"status":"completed"}"#)
        XCTAssertEqual(records().map(\.session), ["conv-9", "conv-9", "conv-9"])
        let claude = PulseHookReceiver.record(agent: .claude, event: "SessionStart", payload: ["session_id": "s", "conversation_id": "c"], nowMs: 1)
        XCTAssertEqual(claude.session, "s", "only Cursor orders its keys so")
        var book = SessionBook()
        for line in records() { book.apply(line, nowMs: line.ms) }
        XCTAssertEqual(Array(book.sessions.keys), [SessionKey(.cursor, "conv-9")])
    }

    // MARK: - Antigravity (one shared hooks.json, synchronous hooks)

    /// Antigravity's session is the top-level conversation; a subagent's
    /// events carry its own `conversationId` under it and are marked as
    /// its. A conversation with no workspace has an empty `cwd`: its folder
    /// is the first workspace path. A tool's step names the tool and its one
    /// argument; a model call names no tool; a cancelled run is stopped and
    /// an error a failed turn. The tool's output is never read.
    func testAntigravityReadsItsConversationsAndSteps() throws {
        let root = #""conversationId":"ag-root","rootConversationId":"ag-root","cwd":"","workspacePaths":["/Users/me/app"]"#
        let child = #""conversationId":"ag-child","rootConversationId":"ag-root","cwd":"/Users/me/app","workspacePaths":["/Users/me/app"]"#
        deliver("antigravity", "SessionStart", "{\(root),\"hookEventName\":\"SessionStart\"}")
        deliver("antigravity", "PreInvocation", "{\(root),\"hookEventName\":\"PreInvocation\",\"lastUserInput\":\"Fix it\"}")
        deliver("antigravity", "PostToolUse", "{\(root),\"toolCall\":{\"id\":\"t1\",\"name\":\"read_file\",\"args\":{\"Path\":\"/Users/me/app/src/a.ts\"}},\"result\":\"SECRET-OUTPUT\",\"error\":\"\"}")
        deliver("antigravity", "PostToolUse", "{\(child),\"toolCall\":{\"id\":\"t2\",\"name\":\"run_command\",\"args\":{\"CommandLine\":\"npm test\"}},\"result\":\"\",\"error\":\"exit status 1\\nmore\"}")
        deliver("antigravity", "PostToolUse", "{\(root),\"toolCall\":{\"id\":\"t3\",\"name\":\"mcp_linear_create_issue\",\"args\":{}},\"error\":\"\"}")
        deliver("antigravity", "Stop", "{\(child),\"terminationReason\":\"NO_TOOL_CALL\",\"fullyIdle\":true}")
        deliver("antigravity", "Stop", "{\(root),\"terminationReason\":\"USER_CANCELED\",\"fullyIdle\":true}")
        deliver("antigravity", "Stop", "{\(root),\"terminationReason\":\"ERROR\",\"error\":\"model invocation failed\",\"fullyIdle\":true}")
        deliver("antigravity", "PreToolUse", "{\(root),\"toolCall\":{\"id\":\"t4\",\"name\":\"run_command\",\"args\":{\"CommandLine\":\"rm -rf build\"}}}")
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.start, .tool, .tool, .tool, .tool, .turn, .stopped, .failed])
        XCTAssertEqual(Set(lines.map(\.session)), ["ag-root"], "the top-level conversation is the session")
        XCTAssertEqual(lines.map(\.sub), ["", "", "", "ag-child", "", "ag-child", "", ""])
        XCTAssertEqual(lines[0].cwd, "/Users/me/app", "no cwd: the first workspace path")
        XCTAssertEqual(lines[1].tool, "", "a model call names no tool")
        XCTAssertEqual(lines[1].message, "", "lastUserInput is never read")
        XCTAssertEqual(lines[2].tool, "read_file")
        XCTAssertEqual(lines[2].message, "src/a.ts", "short: relative to the workspace")
        XCTAssertEqual(lines[2].category, .read)
        XCTAssertEqual(lines[3].tool, "run_command")
        XCTAssertEqual(lines[3].message, "npm test")
        XCTAssertEqual(lines[3].category, .shell)
        XCTAssertTrue(lines[3].failed)
        XCTAssertEqual(lines[3].meta.err, "exit status 1")
        XCTAssertEqual(lines[4].category, .mcp, "an eager MCP tool")
        XCTAssertEqual(lines[7].message, "model invocation failed")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.notInstalled.rawValue], "PreToolUse is a gate, never installed")
        XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains("SECRET-OUTPUT"), "a tool's output is never read")
    }

    // MARK: - Qwen Code and Droid (Claude's shape)

    /// Qwen Code reads like Claude: the dialog's PermissionRequest names the
    /// tool call, its Notification says the same wait in words, a step
    /// names its tool and command, a failed one its error's first line, an
    /// MCP tool its server and tool. A `-p` run can ask nobody. A tool's
    /// output and a compaction's summary are never read.
    func testQwenReadsLikeClaude() throws {
        let base = #""session_id":"q1","cwd":"/Users/me/app","timestamp":"2026-12-15T03:10:00Z""#
        deliver("qwen", "PermissionRequest", "{\(base),\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"run_shell_command\",\"tool_input\":{\"command\":\"rm -rf dist\"}}")
        deliver("qwen", "Notification", "{\(base),\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\",\"message\":\"Qwen Code needs your permission\"}")
        deliver("qwen", "PostToolUse", "{\(base),\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"run_shell_command\",\"tool_input\":{\"command\":\"rm -rf dist\"},\"tool_response\":{\"llmContent\":\"SECRET-OUTPUT\"},\"duration_ms\":812}")
        deliver("qwen", "PostToolUseFailure", "{\(base),\"hook_event_name\":\"PostToolUseFailure\",\"tool_name\":\"run_shell_command\",\"tool_input\":{\"command\":\"npm test\"},\"error\":\"exit 1\\nmore\"}")
        deliver("qwen", "PostToolUse", "{\(base),\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"mcp__linear__create_issue\",\"tool_input\":{}}")
        deliver("qwen", "PostCompact", "{\(base),\"hook_event_name\":\"PostCompact\",\"trigger\":\"auto\",\"compact_summary\":\"SECRET-SUMMARY\"}")
        deliver("qwen", "PermissionRequest", "{\(base),\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"run_shell_command\",\"tool_input\":{\"command\":\"ls\"}}", argv: ["qwen", "-p", "list files"])
        deliver("qwen", "PreToolUse", "{\(base),\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"run_shell_command\"}")
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.permission, .permission, .tool, .tool, .tool, .status])
        XCTAssertEqual(lines[0].message, "run_shell_command: rm -rf dist")
        XCTAssertEqual(lines[2].tool, "run_shell_command")
        XCTAssertEqual(lines[2].category, .shell)
        XCTAssertEqual(lines[2].tookMs, 812)
        XCTAssertTrue(lines[3].failed)
        XCTAssertEqual(lines[3].meta.err, "exit 1")
        XCTAssertEqual(lines[4].tool, "linear · create_issue")
        XCTAssertEqual(lines[4].category, .mcp)
        XCTAssertEqual(lines[5].message, "compacted")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.noPrompt.rawValue, PulseHookReceiver.Ignored.notInstalled.rawValue])
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertFalse(text.contains("SECRET-OUTPUT"), "a tool's output is never read")
        XCTAssertFalse(text.contains("SECRET-SUMMARY"), "a compaction's summary is never read")
    }

    /// Droid waits through Notification only: a tool-call approval is a
    /// permission, an elicitation dialog a question, a minute at rest idle.
    /// An MCP tool is `<server>___<tool>` in its payload. A Task subagent's
    /// line that names its caller is the caller's, by the subagent.
    /// PreToolUse is a gate, never installed.
    func testDroidReadsItsNotificationsAndSteps() throws {
        let base = #""session_id":"d1","cwd":"/Users/me/app","permission_mode":"auto-low""#
        deliver("droid", "Notification", "{\(base),\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\",\"message\":\"Droid needs your permission to run Execute\"}")
        deliver("droid", "PostToolUse", "{\(base),\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"Execute\",\"tool_input\":{\"command\":\"npm test\"},\"tool_response\":{\"stdout\":\"SECRET-OUTPUT\"}}")
        deliver("droid", "PostToolUse", "{\(base),\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"linear___create_issue\",\"tool_input\":{\"title\":\"x\"}}")
        deliver("droid", "Notification", "{\(base),\"hook_event_name\":\"Notification\",\"notification_type\":\"elicitation_dialog\",\"message\":\"Pick a port\"}")
        deliver("droid", "Notification", "{\(base),\"hook_event_name\":\"Notification\",\"notification_type\":\"idle_prompt\",\"message\":\"Factory CLI is waiting for your input\"}")
        deliver("droid", "SubagentStop", #"{"session_id":"d1-sub","cwd":"/Users/me/app","hook_event_name":"SubagentStop","calling_session_id":"d1"}"#)
        deliver("droid", "PreToolUse", "{\(base),\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Execute\"}")
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.permission, .tool, .tool, .question, .idle, .turn])
        XCTAssertEqual(lines[0].message, "Droid needs your permission to run Execute")
        XCTAssertEqual(lines[1].tool, "Execute")
        XCTAssertEqual(lines[1].category, .shell)
        XCTAssertEqual(lines[2].tool, "linear · create_issue")
        XCTAssertEqual(lines[2].category, .mcp)
        XCTAssertEqual(lines[3].message, "Pick a port")
        XCTAssertEqual(lines[5].session, "d1", "a Task subagent's line is its caller's conversation")
        XCTAssertEqual(lines[5].sub, "d1-sub", "spoken by the subagent's own session")
        XCTAssertEqual(ignored(), [PulseHookReceiver.Ignored.notInstalled.rawValue], "PreToolUse is a gate, never installed")
        XCTAssertFalse(try String(contentsOf: log, encoding: .utf8).contains("SECRET-OUTPUT"))
    }

    // MARK: - Pi (extension events)

    /// A Pi prompt with no title never says its event's
    /// reason (`ui_prompt`); the extension sends a reason only on shutdown.
    func testAPiPromptNeverSaysItsReason() throws {
        deliver("pi", "ui_prompt_start", #"{"session_id":"p9","cwd":"/w","kind":"input","reason":"ui_prompt"}"#)
        let line = try XCTUnwrap(records().first)
        XCTAssertEqual(line.kind, .question)
        XCTAssertEqual(line.message, "", "not the literal ui_prompt")
        XCTAssertEqual(PulseHookReceiver.genericMessage(from: ["reason": "ui_prompt"], blocked: true), "")
        XCTAssertEqual(PulseHookReceiver.genericMessage(from: ["reason": "rate_limit"]), "rate_limit", "a turn may still say why it ended")
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["ui_prompt_start", "session_shutdown"])
        XCTAssertTrue(module.contains(#"if (name === "session_shutdown" && event && typeof event.reason === "string") payload.reason = event.reason"#))
    }

    func testPiUIPromptsAreBlocksUntilTheyEnd() {
        deliver("pi", "agent_start", #"{"session_id":"p1","transcript_path":"/Users/me/.pi/agent/sessions/w/p1.jsonl","cwd":"/w"}"#)
        deliver("pi", "ui_prompt_start", #"{"session_id":"p1","cwd":"/w","kind":"confirm","title":"Allow rm -rf build?"}"#)
        deliver("pi", "ui_prompt_end", #"{"session_id":"p1","cwd":"/w","kind":"confirm","title":"Allow rm -rf build?"}"#)
        deliver("pi", "ui_prompt_start", #"{"session_id":"p1","cwd":"/w","kind":"select","title":"Pick a model"}"#)
        deliver("pi", "agent_settled", #"{"session_id":"p1","cwd":"/w"}"#)
        XCTAssertEqual(kinds(), ["working", "permission", "done", "question", "turn"])
        XCTAssertEqual(records()[1].message, "Allow rm -rf build?")
    }

    /// The Pi extension forwards the tool's name and one short argument —
    /// kept from `tool_execution_start` by the call's id, since
    /// `tool_execution_end` carries no arguments in the current API — chosen
    /// by tool: the command of a shell, the path of a file tool, the pattern
    /// of a search. A call another tool made is folded into its caller.
    func testPiToolEventsNameTheirStep() throws {
        deliver("pi", "tool_execution_end", #"{"session_id":"p3","cwd":"/w","tool_name":"bash","tool_input":{"command":"ls -la"}}"#)
        let line = try XCTUnwrap(records().first)
        XCTAssertEqual(line.kind, .tool)
        XCTAssertEqual(line.tool, "bash")
        XCTAssertEqual(line.message, "ls -la")
        XCTAssertFalse(line.failed)
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["tool_execution_start", "tool_execution_end"])
        XCTAssertTrue(module.contains("ARGS.set(event.toolCallId, input)"))
        XCTAssertTrue(module.contains("const input = ARGS.get(event.toolCallId)"))
        XCTAssertTrue(module.contains("return { [key]: args[key].slice(0, 2000) }"))
        XCTAssertTrue(module.contains(#"["bash", ["command"]]"#))
        XCTAssertTrue(module.contains(#"["read", ["path", "file_path"]]"#))
        XCTAssertTrue(module.contains(#"["grep", ["pattern"]]"#))
        XCTAssertTrue(module.contains("new Map(["), "a Map: a tool named `constructor` finds no keys")
        XCTAssertTrue(module.contains(#"(name === "tool_execution_start" || name === "tool_execution_end") && event && event.parentToolCallId) return"#))
        XCTAssertFalse(module.contains("event.args || event.input"), "the end event has no args any more")
    }

    /// A tool that starts is a `status` line naming it and its target — what
    /// runs now, never a step; its end says whether it failed and how long
    /// it ran.
    func testPiToolStartIsAStatusAndItsEndSaysFailureAndDuration() throws {
        deliver("pi", "tool_execution_start", #"{"session_id":"p5","cwd":"/w","tool_name":"bash","tool_input":{"command":"swift build"}}"#)
        deliver("pi", "tool_execution_end", #"{"session_id":"p5","cwd":"/w","tool_name":"bash","tool_input":{"command":"swift build"},"is_error":true,"duration_ms":1500000}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.status, .tool])
        XCTAssertEqual(lines[0].tool, "bash")
        XCTAssertEqual(lines[0].message, "swift build")
        XCTAssertFalse(lines[0].failed)
        XCTAssertEqual(lines[0].tookMs, 0)
        XCTAssertTrue(lines[1].failed)
        XCTAssertEqual(lines[1].tookMs, 1_500_000)
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["tool_execution_end"])
        XCTAssertTrue(module.contains("payload.is_error = event.isError === true"))
        XCTAssertTrue(module.contains(#"if (typeof event.durationMs === "number" && event.durationMs >= 0) payload.duration_ms = Math.round(event.durationMs)"#))
    }

    /// Pi's `custom` view blocks nothing (Pi's own interactive reporter
    /// never marks it blocked): its start and end are heard and said not to
    /// be a block. A confirm is an approval; a select, an input and an
    /// editor are questions.
    func testAPiCustomViewIsNotABlock() throws {
        deliver("pi", "ui_prompt_start", #"{"session_id":"p6","cwd":"/w","kind":"custom"}"#)
        deliver("pi", "ui_prompt_end", #"{"session_id":"p6","cwd":"/w","kind":"custom"}"#)
        XCTAssertTrue(records().isEmpty, "\(records().map(\.kind))")
        XCTAssertEqual(ignored(), Array(repeating: PulseHookReceiver.Ignored.notABlock.rawValue, count: 2))
        let promptKinds: [(String, AttentionKind)] = [("confirm", .permission), ("select", .question), ("input", .question), ("editor", .question)]
        for (kind, expected) in promptKinds {
            let record = PulseHookReceiver.record(agent: .pi, event: "ui_prompt_start", payload: ["session_id": "p6", "kind": kind, "title": "T"], nowMs: 1)
            XCTAssertEqual(record.kind, expected, kind)
        }
        XCTAssertNotEqual(Connection.reasonText(PulseHookReceiver.Ignored.notABlock.rawValue, lang: .en), L10n.t(.ignoredOther, .en))
    }

    /// The person stopped the run (Escape): a `stopped` line, never "your
    /// turn" with the partial words.
    func testAnAbortedPiRunIsStopped() throws {
        deliver("pi", "agent_settled", #"{"session_id":"p7","cwd":"/w","aborted":true,"last_assistant_message":"I was about to"}"#)
        let line = try XCTUnwrap(records().first)
        XCTAssertEqual(line.kind, .stopped)
        XCTAssertEqual(line.message, "")
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["agent_settled"])
        XCTAssertTrue(module.contains("if (event && event.aborted === true) payload.aborted = true"))
        XCTAssertTrue(module.contains("else Object.assign(payload, lastRun)"))
    }

    /// Pi's own session name is the title: on `session_start` (a resume of
    /// a named session) and on `session_info_changed`. A skill invocation is
    /// sent as `/skill:name args`, never the skill file's path.
    func testPiSessionNameIsATitleLine() throws {
        deliver("pi", "session_start", #"{"session_id":"p8","cwd":"/w","session_name":"Release prep"}"#)
        deliver("pi", "session_info_changed", #"{"session_id":"p8","cwd":"/w","session_name":"Release 31"}"#)
        deliver("pi", "session_info_changed", #"{"session_id":"p8","cwd":"/w","session_name":""}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.start, .title, .title])
        XCTAssertEqual(lines.map(\.message), ["Release prep", "Release 31", ""])
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["session_start", "session_info_changed", "message_start"])
        XCTAssertTrue(module.contains("const name = ctx.sessionManager.getSessionName()"))
        XCTAssertTrue(module.contains(#"if (name === "session_start") payload.session_name = sessionName(ctx)"#))
        XCTAssertTrue(module.contains(#"const SKILL = /^<skill name="([^"]+)" location="[^"]*">\n[\s\S]*?\n<\/skill>(?:\n\n([\s\S]+))?$/"#))
        XCTAssertTrue(module.contains(#"return args ? "/skill:" + m[1] + " " + args : "/skill:" + m[1]"#))
        XCTAssertTrue(module.contains("const prompt = promptText(text(event.message.content).trim())"))
    }

    /// The extension sends one event at a time, in the order Pi emitted
    /// them: the next child is spawned when the one before it exited (or
    /// after a 1.5 s guard), the queue is bounded, and a shutdown drops what
    /// is still queued and goes at once — children spawned together take
    /// the log's lock in any order, and a step numbered after the end would
    /// revive the session.
    /// A subagent (`--mode json`) or a print run sends nothing; no
    /// transcript path is sent; its own pid rides along.
    func testThePiExtensionSendsInOrderAndOnlyWhenInteractive() {
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["agent_settled", "session_shutdown"])
        XCTAssertTrue(module.contains("const GUARD_MS = 1500"))
        XCTAssertTrue(module.contains("const QUEUE_MAX = 64"))
        XCTAssertTrue(module.contains(#"child.on("exit", finish)"#))
        XCTAssertTrue(module.contains(#"child.on("error", finish)"#))
        XCTAssertTrue(module.contains("timer = setTimeout(finish, GUARD_MS)"))
        XCTAssertTrue(module.contains("let drop = QUEUE.findIndex((item) => !KEEP.has(item[0]))"))
        XCTAssertTrue(module.contains(#"if (name === "session_shutdown") shutdown(name, payload)"#))
        XCTAssertTrue(module.contains("QUEUE.length = 0"), "nothing queued is sent after the shutdown")
        XCTAssertFalse(module.contains("flush()"), "the queue is never flushed beside the shutdown")
        XCTAssertTrue(module.contains(#"return !!ctx && (ctx.mode === "json" || ctx.mode === "print" || ctx.mode === "rpc")"#))
        XCTAssertTrue(module.contains("if (quiet(ctx)) return"))
        XCTAssertTrue(module.contains("pid: process.pid"))
        XCTAssertTrue(module.contains("child.unref()"))
        XCTAssertFalse(module.contains("transcript_path"), "no transcript path is forwarded")
        XCTAssertFalse(module.contains("getSessionFile"))
        XCTAssertFalse(module.contains("await "), "a handler never awaits")
        XCTAssertTrue(module.contains(#"const PULSE_HOOK = "/x/pulse-hook""#))
        XCTAssertTrue(module.contains(#"const EVENTS = ["agent_settled", "session_shutdown"]"#))
    }

    /// The extension's pid is taken only when it is the hook's own parent
    /// (the extension spawns pulse-hook directly): a payload cannot name
    /// another process, and only an adapter whose module spawns the hook
    /// may claim one.
    func testAPiPidIsTakenOnlyWhenItIsTheHooksParent() throws {
        XCTAssertEqual(PulseHookReceiver.claimedPID(agent: .pi, payload: ["pid": 777], parent: 777), 777)
        XCTAssertEqual(PulseHookReceiver.claimedPID(agent: .pi, payload: ["pid": "777"], parent: 777), 777)
        XCTAssertEqual(PulseHookReceiver.claimedPID(agent: .pi, payload: ["pid": 777], parent: 778), 0)
        XCTAssertEqual(PulseHookReceiver.claimedPID(agent: .pi, payload: ["pid": 1], parent: 1), 0)
        XCTAssertEqual(PulseHookReceiver.claimedPID(agent: .claude, payload: ["pid": 777], parent: 777), 0)
        XCTAssertEqual(PulseHookReceiver.claimedPID(agent: .pi, payload: [:], parent: 777), 0)
        let payload = #"{"session_id":"p9","cwd":"/w","pid":777}"#
        PulseHookReceiver.run(arguments: ["PulseBar", "--hook", "pi", "agent_start", payload], logURL: log, locate: located, parent: 777)
        PulseHookReceiver.run(arguments: ["PulseBar", "--hook", "pi", "agent_start", payload], logURL: log, locate: located, parent: 778)
        XCTAssertEqual(records().map(\.pid), [777, 4242], "its own parent, else the walk's answer")
    }

    /// The person's own message is the prompt (the title); the run's last
    /// assistant words ride on `agent_settled`, and a run that stopped on an
    /// error ends a failed turn with Pi's `errorMessage`.
    func testPiPromptLastWordsAndErrorComeFromTheCurrentEvents() throws {
        deliver("pi", "agent_start", #"{"session_id":"p4","cwd":"/w"}"#)
        deliver("pi", "message_start", #"{"session_id":"p4","cwd":"/w","prompt":"Review this repository"}"#)
        deliver("pi", "agent_settled", #"{"session_id":"p4","cwd":"/w","last_assistant_message":"The build is green."}"#)
        deliver("pi", "agent_settled", #"{"session_id":"p4","cwd":"/w","error":"429 rate limited"}"#)
        let lines = records()
        XCTAssertEqual(lines.map(\.kind), [.working, .working, .turn, .failed])
        XCTAssertEqual(lines[1].message, "Review this repository")
        XCTAssertEqual(lines[2].message, "The build is green.")
        XCTAssertEqual(lines[3].message, "429 rate limited")
        let module = Pi.module(launcher: "/x/pulse-hook", events: ["message_start", "agent_settled"])
        XCTAssertTrue(module.contains(#"if (name === "message_start" && !(event && event.message && event.message.role === "user")) return"#))
        XCTAssertTrue(module.contains(#"pi.on("agent_end", (event, ctx) => {"#))
        XCTAssertTrue(module.contains(#"if (m.stopReason === "error""#))
        XCTAssertTrue(module.contains("else Object.assign(payload, lastRun)"))
        XCTAssertTrue(module.contains(#"(name === "session_start" || name === "session_shutdown") && event && event.reason === "reload""#))
        XCTAssertFalse(module.contains("usage"), "tokens and cost are never read")
    }

    // MARK: - Payloads that do not parse, and credentials at the cut

    /// A payload cut off (at `stdinLimit`, or by a writer that died) is not
    /// JSON: it writes only an `ignored` line that says so — never a ghost
    /// wait whose ask is raw JSON. Plain text is no payload either.
    func testAPayloadThatDoesNotParseWritesNothing() throws {
        let whole = #"{"session_id":"t1","cwd":"/w","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"npm test"}}"#
        let cut = String(whole.prefix(60))
        deliver("claude", "PermissionRequest", cut)
        deliver("claude", "", cut)
        deliver("copilot", "notification", cut)
        PulseHookReceiver.run(
            arguments: ["PulseBar", "--hook", "opencode", "permission.asked", #"{"sessionID":"o1","directory":"/w","permis"#],
            stdin: "", logURL: log, locate: located
        )
        XCTAssertTrue(records().isEmpty, "\(records().map(\.message))")
        XCTAssertEqual(ignored(), Array(repeating: PulseHookReceiver.Ignored.unparsable.rawValue, count: 4))
        XCTAssertFalse(heard().contains { $0.message.contains("tool_name") }, "never the payload's words")
        XCTAssertNil(PulseHookReceiver.parsePayload(stdin: cut, trailingArg: nil))
        // Plain text on stdin writes nothing, whatever the event says.
        deliver("claude", "Stop", "all done")
        deliver("cursor", "stop", "all done")
        deliver("copilot", "notification", "Approve the deploy?")
        XCTAssertTrue(records().isEmpty)
        XCTAssertNil(PulseHookReceiver.parsePayload(stdin: "Approve the deploy?", trailingArg: nil))
        XCTAssertEqual(PulseHookReceiver.parsePayload(stdin: "", trailingArg: nil)?.isEmpty, true, "no payload is an empty one")
    }

    /// Credentials are redacted from the whole value before it is cut to a
    /// row's length: a token straddling the cut never leaves its head
    /// behind (too short for the redaction to know it after the cut).
    func testACredentialAcrossTheCutIsRedacted() throws {
        // 127 characters, then `Bearer ` ends at 134: the cut at 139 would
        // keep the token's first five characters.
        let lead = "echo " + String(repeating: "a", count: 121) + " "
        XCTAssertEqual(lead.count, 127)
        let command = lead + "Bearer tok3nVALUEabcdef1234"
        let object: [String: Any] = [
            "session_id": "r1", "cwd": "/w", "tool_name": "Bash", "tool_input": ["command": command],
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        let payload = String(decoding: data, as: UTF8.self)
        deliver("claude", "PostToolUse", payload)
        deliver("claude", "PermissionRequest", payload)
        let written = records()
        XCTAssertEqual(written.map(\.kind), [.tool, .permission])
        for record in written {
            XCTAssertFalse(record.message.contains("tok3n"), record.message)
        }
        XCTAssertFalse(PulseHookReceiver.condenseOneLine(command).contains("tok3n"))
        XCTAssertTrue(PulseHookReceiver.condenseOneLine(command).contains("Bearer ••••"))
    }

    // MARK: - Rejections

    /// Only the agent's own adapter reads an event: the protocol's kind words
    /// (`permission`, `turn`, `done`, …) are not events of any agent. Each is
    /// heard as an `ignored` line; an agent that is not one of the roster has
    /// no line at all.
    func testUnknownEventsAndAgentsAreOnlyHeard() throws {
        XCTAssertEqual(deliver("goose", "permission", #"{"message":"x","session_id":"x"}"#), 0, "not a supported agent")
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        XCTAssertEqual(deliver("claude", "made_up_vendor_event", #"{"message":"x","session_id":"x"}"#), 0)
        for word in AttentionKind.allCases.map(\.rawValue) {
            XCTAssertEqual(deliver("claude", word, #"{"message":"x","session_id":"x"}"#), 0)
            XCTAssertEqual(deliver("copilot", word, #"{"message":"x","session_id":"x"}"#), 0)
        }
        XCTAssertEqual(deliver("claude", "", #"{"message":"says nothing about what it is","session_id":"x"}"#), 0)
        XCTAssertTrue(records().isEmpty, "\(records().map(\.kind))")
        XCTAssertEqual(ignored().count, 2 + 2 * AttentionKind.allCases.count)
        XCTAssertFalse(heard().contains { $0.message == "x" }, "never the payload's words")
    }

    /// A blocked event from an agent whose hooks cannot report a wait is
    /// heard and refused, in words: no fake Waiting.
    func testABlockFromAnAgentThatCannotWaitIsRefusedInWords() throws {
        XCTAssertEqual(AgentID.codex.waitingSource, .none)
        let turn = PulseHookReceiver.record(agent: .codex, event: "Stop", payload: ["session_id": "x1"], nowMs: 1)
        XCTAssertEqual(turn.kind, .turn, "an installed event reads as its action")
        let refused = PulseHookReceiver.ignored(.cannotWait, agent: .codex, event: "PermissionRequest", context: HookContext(payload: ["session_id": "x1"]), nowMs: 1)
        XCTAssertEqual(refused.kind, .ignored)
        XCTAssertEqual(refused.message, PulseHookReceiver.Ignored.cannotWait.rawValue)
        XCTAssertEqual(refused.session, "x1")
        XCTAssertEqual(refused.event, "PermissionRequest")
    }

    /// A payload handed as the last argument means stdin is not read at
    /// all, so a pipe nobody closes cannot hold the hook.
    func testAPayloadInArgvSkipsStdin() {
        XCTAssertTrue(PulseHookReceiver.payloadInArguments(
            ["pulse-hook", "--hook", "pi", "agent_settled", #"{"session_id":"p1"}"#]
        ))
        XCTAssertFalse(PulseHookReceiver.payloadInArguments(["pulse-hook", "--hook", "claude"]))
        XCTAssertFalse(PulseHookReceiver.payloadInArguments(["pulse-hook", "--hook", "copilot", "notification"]))
    }

    /// The OpenCode plugin and the Pi extension pass their payload as
    /// the last argument — the event is whole the moment the hook is
    /// spawned, so the one sent as the agent exits is not lost with a pipe.
    func testAModulePayloadInArgvIsRead() {
        let args = [
            "PulseBar", "--hook", "opencode", "permission.asked",
            #"{"sessionID":"o1","directory":"/w","permission":"bash","patterns":["npm test"]}"#,
        ]
        XCTAssertTrue(PulseHookReceiver.payloadInArguments(args))
        PulseHookReceiver.run(arguments: args, stdin: "", logURL: log, locate: located)
        let record = records().first
        XCTAssertEqual(record?.kind, .permission)
        XCTAssertEqual(record?.session, "o1")
        XCTAssertEqual(record?.cwd, "/w")
        XCTAssertEqual(record?.message, "bash: npm test")
        let modules = [
            OpenCode.plugin(launcher: "/x/pulse-hook", events: ["session.idle"]),
            Pi.module(launcher: "/x/pulse-hook", events: ["agent_settled"]),
        ]
        for module in modules {
            XCTAssertTrue(module.contains("event, JSON.stringify(payload)]"), module)
            XCTAssertTrue(module.contains(#"stdio: "ignore""#))
            XCTAssertFalse(module.contains("child.stdin"), "no pipe to flush")
        }
    }

    /// One invalid byte (a hook cut off mid-character) must not read as an
    /// empty file — every wait would vanish.
    func testOneBadByteDoesNotHideEveryWait() throws {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var bytes = Data(AttentionProtocol.Header(next: 2, gen: "g1").line.utf8)
        bytes.append(Data((AttentionRecord(agent: .claude, kind: .permission, ms: now - 1_000, message: "Bash: make", session: "s1", cwd: "/p", seq: 1).line + "\n").utf8))
        bytes.append(contentsOf: [0x63, 0x6C, 0xE2, 0x82, 0x0A]) // "cl" + a truncated "€"
        try bytes.write(to: log)
        let chunk = try XCTUnwrap(EventLog.read(at: log, after: nil))
        XCTAssertFalse(chunk.records.isEmpty)
        var book = SessionBook()
        for record in chunk.records { book.apply(record, nowMs: now) }
        XCTAssertEqual(Array(book.sessions.keys), [SessionKey(.claude, "s1")])
    }

    func testRunnerPathRefusesTestHarnessBinaries() throws {
        HooksInstaller.homeOverride = tempHome
        defer { HooksInstaller.homeOverride = nil }
        HooksInstaller.refreshRunnerPath()
        if let written = try? String(contentsOf: HooksInstaller.runnerPathURL, encoding: .utf8) {
            XCTAssertFalse(
                written.lowercased().contains("xctest"),
                "hook-runner.path must never point at a test harness binary"
            )
        }
    }

    // MARK: - A permission ask must say what is being asked

    func testFilePathAndURLAreNamedWhenThereIsNoCommand() {
        XCTAssertEqual(
            PulseHookReceiver.toolDescriptor(from: [
                "tool_name": "Edit", "tool_input": ["file_path": "/repo/src/main.swift"],
            ]),
            "Edit: /repo/src/main.swift"
        )
        XCTAssertEqual(
            PulseHookReceiver.toolDescriptor(from: [
                "tool_name": "WebFetch", "tool_input": ["url": "https://example.com/x"],
            ]),
            "WebFetch: https://example.com/x"
        )
        XCTAssertEqual(
            PulseHookReceiver.toolDescriptor(from: ["tool_name": "MultiEdit", "tool_input": ["edits": []]]),
            "MultiEdit"
        )
        XCTAssertEqual(PulseHookReceiver.toolDescriptor(from: ["tool_input": ["command": "ls"]]), "")
    }

    func testDescriptorFoldsAndBoundsWhatItShows() {
        XCTAssertEqual(
            PulseHookReceiver.condenseOneLine("git commit \\\n  -m  'two   lines'"),
            "git commit \\ -m 'two lines'"
        )
        let long = PulseHookReceiver.condenseOneLine(String(repeating: "x", count: 400))
        XCTAssertEqual(long.count, 140)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testACredentialInsideACommandIsStillRedacted() throws {
        deliver("claude", "PermissionRequest", #"""
        {"hook_event_name":"PermissionRequest","tool_name":"Bash",
         "tool_input":{"command":"curl -H 'Authorization: Bearer abcdefgh12345678' https://x"},
         "session_id":"c10"}
        """#)
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("Bash: curl"), text)
        XCTAssertFalse(text.contains("abcdefgh12345678"), "naming the ask must not leak the secret in it")
    }

    func testAPermissionRequestIsWrittenAndNeverHeld() throws {
        let started = Date()
        let code = deliver("claude", "PermissionRequest", #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"},"session_id":"s1","cwd":"/w"}"#)
        XCTAssertEqual(code, 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the receiver exits at once")
        let text = try String(contentsOf: log, encoding: .utf8)
        let line = try XCTUnwrap(text.split(separator: "\n").first { !$0.hasPrefix("#") })
        XCTAssertEqual(line.split(separator: "\t", omittingEmptySubsequences: false).count, AttentionProtocol.columnCount)
    }
}

/// Landing handles and the agent pid, read by the hook itself.
final class HookLandingTests: XCTestCase {
    func testHandlesAreMostSpecificFirst() {
        let env = [
            "TMUX": "/private/tmp/tmux-501/default,123,0",
            "TMUX_PANE": "%3",
            "ITERM_SESSION_ID": "w0t1p0:ABCD-1234",
            "TERM_PROGRAM": "iTerm.app",
        ]
        XCTAssertEqual(
            HookLanding.handles(environment: env, tty: "/dev/ttys004"),
            "tmux:%3;tmuxsock:/private/tmp/tmux-501/default;iterm:w0t1p0:ABCD-1234;tty:/dev/ttys004;term:iTerm.app"
        )
        XCTAssertEqual(HookLanding.handles(environment: ["TERM_PROGRAM": "Apple_Terminal"], tty: "/dev/ttys001"),
                       "tty:/dev/ttys001;term:Apple_Terminal")
        XCTAssertEqual(
            HookLanding.handles(environment: ["TERM_PROGRAM": "vscode", "__CFBundleIdentifier": "com.todesktop.230313mzl4w4u92"], tty: nil),
            "term:vscode;app:com.todesktop.230313mzl4w4u92",
            "the launching app tells Cursor from VS Code"
        )
        XCTAssertEqual(HookLanding.handles(environment: ["TMUX": "/tmp/tmux-501/default,1,0"], tty: nil), "", "no pane, no socket")
        XCTAssertEqual(HookLanding.handles(environment: [:], tty: nil), "")
        XCTAssertEqual(HookLanding.handles(environment: [:], tty: "??"), "", "only a device path is a tty")
    }

    /// WezTerm's pane and GUI socket, kitty's window and its remote-control
    /// socket (a unix one only: `tcp:` is a network address).
    func testWezTermAndKittySayTheirOwnPaneAndSocket() {
        XCTAssertEqual(
            HookLanding.handles(environment: [
                "WEZTERM_PANE": "3",
                "WEZTERM_UNIX_SOCKET": "/Users/me/.local/share/wezterm/gui-sock-4412",
                "TERM_PROGRAM": "WezTerm",
            ], tty: "/dev/ttys004"),
            "wezterm:3;weztermsock:/Users/me/.local/share/wezterm/gui-sock-4412;tty:/dev/ttys004;term:WezTerm"
        )
        XCTAssertEqual(
            HookLanding.handles(environment: [
                "KITTY_WINDOW_ID": "5",
                "KITTY_LISTEN_ON": "unix:/tmp/kitty-501",
                "__CFBundleIdentifier": "net.kovidgoyal.kitty",
            ], tty: "/dev/ttys003"),
            "kitty:5;kittysock:unix:/tmp/kitty-501;tty:/dev/ttys003;app:net.kovidgoyal.kitty"
        )
        XCTAssertEqual(
            HookLanding.handles(environment: ["KITTY_WINDOW_ID": "5", "KITTY_LISTEN_ON": "tcp:localhost:12488"], tty: nil),
            "kitty:5"
        )
        XCTAssertEqual(
            HookLanding.handles(environment: ["WEZTERM_PANE": "3", "WEZTERM_UNIX_SOCKET": "relative"], tty: nil),
            "wezterm:3"
        )
        XCTAssertEqual(
            HookLanding.handles(environment: [
                "ZELLIJ": "0", "ZELLIJ_PANE_ID": "2", "ZELLIJ_SESSION_NAME": "pretentious-cat", "TERM_PROGRAM": "iTerm.app",
            ], tty: "/dev/ttys009"),
            "zellij:2;zellijsession:pretentious-cat;tty:/dev/ttys009;term:iTerm.app"
        )
        XCTAssertEqual(HookLanding.handles(environment: ["ZELLIJ_PANE_ID": "2"], tty: nil), "", "a pane without its session cannot be reached")
        let wezterm = LandingHandle(HookLanding.handles(environment: ["WEZTERM_PANE": "3", "WEZTERM_UNIX_SOCKET": "/s"], tty: nil))
        XCTAssertEqual(wezterm.weztermPane, "3")
        XCTAssertEqual(wezterm.weztermSocket, "/s")
    }

    /// No terminal anywhere on the chain: the environment's terminal is
    /// whoever started the service or daemon, so none of it is written —
    /// only that the session is detached, a host's own bundle id and the
    /// app the chain runs in.
    func testADetachedSessionKeepsNoTerminalHandle() {
        let inherited = [
            "TMUX": "/private/tmp/tmux-501/default,1,0",
            "TMUX_PANE": "%3",
            "ITERM_SESSION_ID": "w0t1p0:ABCD",
            "WEZTERM_PANE": "4",
            "KITTY_WINDOW_ID": "2",
            "TERM_PROGRAM": "iTerm.app",
            "__CFBundleIdentifier": "com.googlecode.iterm2",
        ]
        XCTAssertEqual(HookLanding.handles(environment: inherited, tty: nil, detached: true), "detached:1")
        XCTAssertEqual(HookLanding.handles(environment: inherited, tty: nil, host: "other", detached: true), "detached:1;host:other")
        XCTAssertEqual(
            HookLanding.handles(environment: ["__CFBundleIdentifier": "com.openai.codex"], tty: nil, host: "codexApp", detached: true),
            "detached:1;app:com.openai.codex;host:codexApp"
        )
        let handle = LandingHandle(HookLanding.handles(environment: inherited, tty: nil, host: "vsCode", detached: true))
        XCTAssertTrue(handle.detached)
        XCTAssertEqual(handle.hostKind, .vsCode)
        XCTAssertEqual(handle.tmuxPane, "")
        XCTAssertEqual(handle.app, "")
        // In a terminal only a known host is said; `other` would say nothing.
        XCTAssertEqual(HookLanding.handles(environment: [:], tty: "/dev/ttys001", host: "vsCode"), "tty:/dev/ttys001;host:vsCode")
        XCTAssertEqual(HookLanding.handles(environment: [:], tty: "/dev/ttys001", host: "other"), "tty:/dev/ttys001")
    }

    /// The column's bound keeps whole fields: a socket path is never cut.
    func testTheLandingBudgetKeepsWholeFields() {
        let long = String(repeating: "x", count: 300)
        XCTAssertEqual(HookLanding.bounded(["a:1", "sock:/" + long, "b:2"]), "a:1;b:2")
        let handles = HookLanding.handles(
            environment: ["TMUX_PANE": "%3", "TMUX": "/" + long + ",1,0", "TERM_PROGRAM": "tmux"],
            tty: "/dev/ttys004"
        )
        XCTAssertEqual(handles, "tmux:%3;tty:/dev/ttys004;term:tmux")
        XCTAssertLessThanOrEqual(HookLanding.bounded(Array(repeating: "k:" + String(repeating: "v", count: 30), count: 20)).count, HookLanding.budget)
    }

    /// The app the hook's chain runs in, nearest first; `other` for an app
    /// no host names; nothing for a daemon launchd adopted.
    func testTheHostIsTheNearestAppOnTheChain() {
        func host(_ paths: [Int32: String], _ parents: [Int32: Int32]) -> String {
            HookLanding.host(start: 300, parentOf: { parents[$0] }, pathOf: { paths[$0] ?? "" })
        }
        let chain: [Int32: Int32] = [300: 200, 200: 100, 100: 1]
        XCTAssertEqual(host([
            300: "/bin/sh",
            200: "/Applications/Codex.app/Contents/Resources/codex",
            100: "/Applications/Codex.app/Contents/MacOS/Codex",
        ], chain), "codexApp")
        XCTAssertEqual(host([
            300: "/bin/sh",
            200: "/Users/me/.vscode/extensions/openai.chatgpt-26.1/bin/macos-aarch64/codex",
            100: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)",
        ], chain), "vsCode")
        XCTAssertEqual(host([300: "/bin/sh", 200: "/Users/me/.local/bin/claude"], [300: 200, 200: 1]), "", "a daemon: no app")
        XCTAssertEqual(host([
            300: "/bin/sh",
            200: "/Users/me/.local/bin/claude",
            100: "/Applications/Conductor.app/Contents/MacOS/Conductor",
        ], chain), "other")
    }

    /// A service — one process serving many sessions and outliving each —
    /// is no session's process: the hook records no pid, so a live
    /// service never keeps a session listed. The service's words are the
    /// catalog's (`AgentProcesses.serviceArguments(of:)`); a subcommand
    /// matches only as the subcommand, a flag anywhere.
    func testAServiceIsNoSessionsProcess() {
        let parents: [Int32: Int32] = [300: 200, 200: 100, 100: 1]
        let server: [Int32: String] = [
            300: "/bin/sh -c pulse-hook codex Stop",
            200: "/Applications/Codex.app/Contents/Resources/codex app-server --analytics-default-enabled",
            100: "/Applications/Codex.app/Contents/MacOS/Codex",
        ]
        XCTAssertEqual(
            HookLanding.agentPID(agent: .codex, start: 300, parentOf: { parents[$0] }, argumentsOf: { server[$0] }, serviceArguments: ["app-server"]),
            0
        )
        XCTAssertEqual(
            HookLanding.agentPID(agent: .codex, start: 300, parentOf: { parents[$0] }, argumentsOf: { server[$0] }),
            200,
            "no service words: the pid as before"
        )
        let session: [Int32: String] = [300: "/bin/sh -c hook", 200: "/opt/homebrew/bin/codex exec restart the app-server", 100: "/bin/zsh"]
        XCTAssertEqual(
            HookLanding.agentPID(agent: .codex, start: 300, parentOf: { parents[$0] }, argumentsOf: { session[$0] }, serviceArguments: ["app-server"]),
            200
        )
        XCTAssertTrue(AgentProcesses.isService(args: "/opt/homebrew/bin/node /opt/homebrew/bin/opencode serve --port 4096", arguments: ["serve"]))
        XCTAssertFalse(AgentProcesses.isService(args: "/opt/homebrew/bin/opencode run serve", arguments: ["serve"]))
        XCTAssertTrue(AgentProcesses.isService(args: "/Users/me/.local/bin/claude --resume x --daemon", arguments: ["--daemon"]))
        XCTAssertFalse(AgentProcesses.isService(args: "/opt/homebrew/bin/codex", arguments: ["app-server"]))
        XCTAssertFalse(AgentProcesses.isService(args: "/opt/homebrew/bin/codex app-server", arguments: []))
    }

    func testAHandleNeverBreaksTheColumn() {
        let handles = HookLanding.handles(environment: ["TERM_PROGRAM": "evil\tprog;x\n"], tty: nil)
        XCTAssertFalse(handles.contains("\t"))
        XCTAssertFalse(handles.contains("\n"))
        XCTAssertEqual(handles, "term:evil prog,x")
    }

    func testTheAgentPidIsTheFirstAncestorThatIsTheAgent() {
        let parents: [Int32: Int32] = [300: 200, 200: 100, 100: 1]
        let argv: [Int32: String] = [
            300: "/bin/sh -c pulse-hook claude Stop",
            200: "/Users/me/.local/bin/claude --resume",
            100: "/bin/zsh -l",
        ]
        XCTAssertEqual(
            HookLanding.agentPID(agent: .claude, start: 300, parentOf: { parents[$0] }, argumentsOf: { argv[$0] }),
            200
        )
        let node: [Int32: String] = [300: "sh -c hook", 200: "node /opt/homebrew/bin/copilot", 100: "zsh"]
        XCTAssertEqual(
            HookLanding.agentPID(agent: .copilot, start: 300, parentOf: { parents[$0] }, argumentsOf: { node[$0] }),
            200
        )
        XCTAssertEqual(
            HookLanding.agentPID(agent: .codex, start: 300, parentOf: { parents[$0] }, argumentsOf: { argv[$0] }),
            0,
            "no ancestor is the agent: unknown, never the dying `sh -c` that ran the hook"
        )
    }

    func testProcArgsParseArgvAndSkipTheExecPath() {
        var bytes: [UInt8] = [2, 0, 0, 0]
        bytes += Array("/usr/local/bin/node".utf8) + [0, 0, 0]
        bytes += Array("node".utf8) + [0]
        bytes += Array("/opt/homebrew/bin/copilot".utf8) + [0]
        bytes += Array("SECRET=env".utf8) + [0]
        XCTAssertEqual(AgentProcesses.parseProcArgv(bytes), ["node", "/opt/homebrew/bin/copilot"], "argc bounds the read: no environment")
        XCTAssertNil(AgentProcesses.parseProcArgv([0, 0]))
    }
}

/// Every agent's documented, non-blocking hook, installed from the
/// catalog and removed byte for byte.
final class HooksInstallerTests: XCTestCase {
    private var tempHome: URL!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-hooks-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        HooksInstaller.homeOverride = tempHome
    }

    override func tearDownWithError() throws {
        HooksInstaller.homeOverride = nil
        try? FileManager.default.removeItem(at: tempHome)
    }

    private func write(_ relative: String, _ text: String) throws {
        let url = tempHome.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ relative: String) -> String? {
        try? String(contentsOf: tempHome.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Every file and directory under the home, outside Pulse's own
    /// Application Support folder, with its bytes.
    private func snapshot() -> [String: Data] {
        var out: [String: Data] = [:]
        let root = tempHome.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(atPath: root) else { return out }
        for case let relative as String in walker where !relative.hasPrefix("Library") {
            var isDirectory: ObjCBool = false
            let path = root + "/" + relative
            _ = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                out[relative + "/"] = Data()
            } else {
                out[relative] = FileManager.default.contents(atPath: path) ?? Data()
            }
        }
        return out
    }

    /// A Mac with every vendor present, some with configs of their own.
    private func seedVendors() throws {
        for spec in Agents.all {
            try FileManager.default.createDirectory(
                at: tempHome.appendingPathComponent(spec.hooks.home), withIntermediateDirectories: true
            )
        }
        try write(".claude/settings.json", """
        {
            "model": "opus",
          "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "~/bin/guard.sh"}]}]}
        }
        """)
        try write(".codex/config.toml", "model = \"gpt-5\"\n\n[profiles.fast]\nmodel = \"o4-mini\"\n")
        try write(".codex/hooks.json", "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"notify.sh\"}]}]}}")
        try write(".cursor/hooks.json", "{\n  \"version\": 1,\n  \"hooks\": {\"afterFileEdit\": [{\"command\": \"./format.sh\"}]}\n}\n")
    }

    func testEveryAgentInstallsAndUninstallsByteForByte() throws {
        try seedVendors()
        let before = snapshot()
        let report = try HooksInstaller.install()
        XCTAssertEqual(report.count, AgentID.allCases.count)
        XCTAssertTrue(report.allSatisfy { $0.failure == nil }, "\(report.map(\.line))")
        for agent in AgentID.allCases {
            let text = try XCTUnwrap(read(agent.spec.hooks.path), agent.rawValue)
            let events = try XCTUnwrap(HooksInstaller.installedEvents(agent, text: text), agent.rawValue)
            XCTAssertEqual(events, Set(agent.spec.hooks.events.map(\.name)), agent.rawValue)
            XCTAssertEqual(HooksSupport.inspect(agent), .complete, agent.rawValue)
        }
        XCTAssertNotEqual(snapshot(), before)
        XCTAssertEqual(read(".codex/config.toml"), "model = \"gpt-5\"\n\n[profiles.fast]\nmodel = \"o4-mini\"\n", "Pulse never touches config.toml")

        HooksInstaller.uninstall()
        XCTAssertEqual(snapshot(), before, "every file and directory is back exactly as it was")
        let wired = AgentID.allCases.filter { HooksSupport.inspect($0).carriesHook }
        XCTAssertEqual(wired, [])
    }

    func testAReinstallIsStillReversibleByteForByte() throws {
        try seedVendors()
        let before = snapshot()
        try HooksInstaller.install()
        try HooksInstaller.install()
        HooksInstaller.uninstall()
        XCTAssertEqual(snapshot(), before)
    }

    func testNoGatingEventIsEverInstalled() throws {
        try seedVendors()
        try HooksInstaller.install()
        for agent in AgentID.allCases {
            let text = try XCTUnwrap(read(agent.spec.hooks.path))
            let events = HooksInstaller.installedEvents(agent, text: text) ?? []
            XCTAssertTrue(events.isDisjoint(with: HookContract.gatingEvents), agent.rawValue)
        }
        // The user's own gating hook is theirs and stays; Pulse adds none.
        let claude = try XCTUnwrap(read(".claude/settings.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(claude.utf8)) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let pre = try XCTUnwrap(hooks["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.count, 1)
        XCTAssertFalse(HooksInstaller.containsPulseMarker(String(describing: pre)))
        XCTAssertFalse(read(".codex/hooks.json")?.contains("PermissionRequest") ?? true)
        XCTAssertFalse(read(".cursor/hooks.json")?.contains("beforeSubmitPrompt") ?? true)
    }

    /// Claude and Codex run Pulse's entries in the background, where no
    /// output can decide anything.
    func testClaudeAndCodexEntriesAreAsync() throws {
        try seedVendors()
        try HooksInstaller.install()
        let files: [(String, Set<String>)] = [(".claude/settings.json", []), (".codex/hooks.json", ["SessionEnd"])]
        for (path, exempt) in files {
            let text = try XCTUnwrap(read(path))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
            for (event, value) in hooks {
                for group in value as? [[String: Any]] ?? [] {
                    for body in group["hooks"] as? [[String: Any]] ?? [] {
                        let command = body["command"] as? String ?? ""
                        guard HooksInstaller.containsPulseMarker(command) else { continue }
                        XCTAssertTrue(command.hasSuffix(" \(event)"), "\(path) \(event): the command names its event")
                        if !exempt.contains(event) {
                            XCTAssertEqual(body["async"] as? Bool, true, "\(path) \(event)")
                        }
                        if path.hasPrefix(".codex"), event == "Interrupt" {
                            XCTAssertEqual(body["timeout"] as? Int, 3, "Codex caps Interrupt at 3 s: written at the cap")
                        }
                    }
                }
            }
        }
    }

    func testAnAbsentVendorGetsNothing() throws {
        try FileManager.default.createDirectory(at: tempHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let report = try HooksInstaller.install()
        XCTAssertEqual(report.count, 1)
        XCTAssertNil(read(".codex/hooks.json"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempHome.appendingPathComponent(".copilot").path))
        let wired = AgentID.allCases.filter { HooksSupport.inspect($0).carriesHook }
        XCTAssertEqual(wired, [.claude])
    }

    /// A file the user changed after the install keeps their change: only
    /// Pulse's entries go.
    func testAnEditAfterInstallSurvivesTheUninstall() throws {
        try seedVendors()
        try HooksInstaller.install()
        let url = tempHome.appendingPathComponent(".claude/settings.json")
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        root["theme"] = "dark"
        try JSONSerialization.data(withJSONObject: root).write(to: url)
        HooksInstaller.uninstall(agents: [.claude])
        let after = try XCTUnwrap(read(".claude/settings.json"))
        XCTAssertFalse(HooksInstaller.containsPulseMarker(after))
        XCTAssertTrue(after.contains("\"theme\""))
        XCTAssertTrue(after.contains("guard.sh"), "the user's own hook stays")
    }

    func testAModuleFilePulseDidNotWriteIsNeverReplaced() throws {
        try write(".config/opencode/plugins/pulse.js", "export const Mine = async () => ({})\n")
        let results = try HooksInstaller.install(agents: [.opencode])
        XCTAssertEqual(results.map(\.failure), [.notOurs])
        XCTAssertEqual(read(".config/opencode/plugins/pulse.js"), "export const Mine = async () => ({})\n")
    }

    func testTheModulesObserveAndNeverDecide() throws {
        try seedVendors()
        try HooksInstaller.install()
        let plugin = try XCTUnwrap(read(".config/opencode/plugins/pulse.js"))
        XCTAssertTrue(plugin.contains("event: async ({ event })"))
        XCTAssertTrue(plugin.contains("detached: true"))
        XCTAssertTrue(plugin.contains("child.unref()"))
        XCTAssertFalse(plugin.contains("tool.execute.before"), "never a gating hook")
        XCTAssertFalse(plugin.contains("await spawn"))
        for event in AgentID.opencode.spec.hooks.events {
            XCTAssertTrue(plugin.contains("\"\(event.name)\""), event.name)
        }
        let extensionText = try XCTUnwrap(read(".pi/agent/extensions/pulse.js"))
        XCTAssertTrue(extensionText.contains("export default function (pi)"))
        XCTAssertFalse(extensionText.contains("\"tool_call\""), "never the event that can block a tool")
        XCTAssertTrue(extensionText.contains("\"ui_prompt_start\""))
        let copilot = try XCTUnwrap(read(".copilot/hooks/pulse.json"))
        XCTAssertTrue(copilot.contains("\"version\" : 1"))
        XCTAssertFalse(copilot.contains("preToolUse"))
        XCTAssertFalse(copilot.contains("permissionRequest"))
    }

    /// Copilot's hook file runs the launcher directly — `exec` and `args`,
    /// no shell — and filters what reaches it: the notification types Pulse
    /// reads, the automatic compaction only. Pulse's own entries are still
    /// found, and their launcher read, so the install reads whole.
    func testCopilotRunsTheLauncherWithoutAShell() throws {
        try seedVendors()
        try HooksInstaller.install(agents: [.copilot])
        let text = try XCTUnwrap(read(".copilot/hooks/pulse.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(Set(hooks.keys), Set(AgentID.copilot.spec.hooks.events.map(\.name)))
        let stop = try XCTUnwrap(hooks["agentStop"]?.first)
        XCTAssertEqual(stop["exec"] as? String, HooksInstaller.launcherURL.path)
        XCTAssertEqual(stop["args"] as? [String], ["copilot", "agentStop"])
        XCTAssertEqual(stop["type"] as? String, "command")
        XCTAssertNil(stop["bash"], "no shell")
        XCTAssertNil(stop["command"])
        XCTAssertNil(stop["matcher"])
        XCTAssertEqual(hooks["notification"]?.first?["matcher"] as? String, "permission_prompt|elicitation_dialog|agent_idle")
        XCTAssertEqual(hooks["preCompact"]?.first?["matcher"] as? String, "auto")
        XCTAssertEqual(HooksSupport.inspect(.copilot), .complete)
        XCTAssertEqual(HooksInstaller.launcherPaths(in: text), [HooksInstaller.launcherURL.path])
        HooksInstaller.uninstall(agents: [.copilot])
        XCTAssertNil(read(".copilot/hooks/pulse.json"), "Pulse's own file goes on removal")
    }

    /// One plugin for both OpenCode lines: a default export with an `id`,
    /// 1.x's `server` and 2.x's `setup`, and no named export. A subagent's
    /// child session (its `parentID`, from any session event) is not the
    /// person's: its lifecycle is dropped, its asks land on the root. Each
    /// root keeps its open asks by id and every answer says how many are
    /// left; the root's run ending (1.x idle or abort, 2.x the execution's
    /// end) closes every ask it still holds.
    func testTheOpenCodePluginServesBothLinesAndFoldsSubagents() {
        let plugin = OpenCode.plugin(
            launcher: "/x/pulse-hook", events: AgentID.opencode.spec.hooks.events.map(\.name)
        )
        XCTAssertTrue(plugin.contains("export default {"))
        XCTAssertTrue(plugin.contains(#"id: "pulse","#))
        XCTAssertTrue(plugin.contains("server: async ({ directory }) => ({"))
        XCTAssertTrue(plugin.contains("setup: (ctx) => {"))
        XCTAssertTrue(plugin.contains("ctx.event.subscribe({ signal: controller.signal })"))
        XCTAssertTrue(plugin.contains("controller.abort()"), "the subscription ends when the plugin unloads")
        XCTAssertFalse(plugin.contains("export const"), "a named export would be loaded a second time by 1.x")
        XCTAssertFalse(plugin.contains("export function"))
        XCTAssertTrue(plugin.contains("if (info.parentID) learn(id, info.parentID)"), "1.x learns the parent from created, updated and deleted")
        XCTAssertTrue(plugin.contains("if (d.parentID) learn(own, d.parentID)"))
        XCTAssertTrue(plugin.contains("const payload = { sessionID: own ? rootOf(own) : \"\""), "an ask lands on its root session")
        XCTAssertTrue(plugin.contains("pending: closed(rootOf(own), p.requestID)"))
        XCTAssertTrue(plugin.contains("pending: closed(rootOf(own), d.requestID)"))
        XCTAssertTrue(plugin.contains("if (name === \"MessageAbortedError\" && own) {\n      mark(ABORTED, own, 256)\n      OPEN.delete(own)"))
        XCTAssertTrue(plugin.contains("STATUS.delete(own)\n    // The run is over: no ask of it is still open.\n    OPEN.delete(own)"), "1.x: the root's idle")
        XCTAssertTrue(plugin.contains(#"if (type === "session.execution.succeeded" || type === "session.execution.failed" || type === "session.execution.interrupted") {"#), "2.x: the run's end")
        XCTAssertTrue(plugin.contains("if (ABORTED.has(own)) {"), "the idle after an abort is not a turn")
        XCTAssertTrue(plugin.contains("if (map.size > max) map.delete(map.keys().next().value)"), "every map is bounded")
        XCTAssertTrue(plugin.contains("if (base && where && where !== base) continue"), "2.x: another folder's events are not this one's")
        for never in ["tool.execute", "chat.message", "chat.params", "permission.ask\"", ".hook(", ".transform("] {
            XCTAssertFalse(plugin.contains(never), never)
        }
        for word in ["cost", "tokens", "usage", "model"] {
            XCTAssertFalse(plugin.contains("." + word), "nothing reads \(word)")
        }
        XCTAssertEqual(HooksInstaller.moduleEvents(plugin), Set(AgentID.opencode.spec.hooks.events.map(\.name)))
    }

    /// Codex is hooks.json only: an install and an uninstall never touch
    /// `config.toml`, and a `notify` line there is not a Pulse hook.
    func testCodexIsHooksJSONOnly() throws {
        let config = "model = \"gpt-5\"\nnotify = [\"/x/pulse-hook\", \"codex\"]\n"
        try write(".codex/config.toml", config)
        let report = try HooksInstaller.install(agents: [.codex])
        XCTAssertEqual(report.map(\.failure), [nil])
        XCTAssertEqual(read(".codex/config.toml"), config)
        XCTAssertTrue(HooksInstaller.containsPulseMarker(read(".codex/hooks.json") ?? ""))
        HooksInstaller.uninstall(agents: [.codex])
        XCTAssertEqual(read(".codex/config.toml"), config, "uninstall leaves config.toml alone too")
        XCTAssertFalse(HooksSupport.inspect(.codex).carriesHook, "a notify line in config.toml is not a Pulse hook")
    }

    func testInstallWritesThroughASymlinkedSettingsFile() throws {
        try write("dotfiles/claude-settings.json", "{\"model\": \"opus\"}\n")
        try FileManager.default.createDirectory(at: tempHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: tempHome.appendingPathComponent(".claude/settings.json").path,
            withDestinationPath: tempHome.appendingPathComponent("dotfiles/claude-settings.json").path
        )
        try HooksInstaller.install(agents: [.claude])
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: tempHome.appendingPathComponent(".claude/settings.json").path)
        XCTAssertTrue(link.hasSuffix("dotfiles/claude-settings.json"), "the link is still a link")
        XCTAssertTrue(HooksInstaller.containsPulseMarker(read("dotfiles/claude-settings.json") ?? ""))
        HooksInstaller.uninstall(agents: [.claude])
        XCTAssertEqual(read("dotfiles/claude-settings.json"), "{\"model\": \"opus\"}\n")
    }

    func testInstallRefusesInvalidJSON() throws {
        try write(".claude/settings.json", "{ not json")
        let results = try HooksInstaller.install(agents: [.claude])
        XCTAssertEqual(results.map(\.failure), [.invalidJSON])
        XCTAssertEqual(read(".claude/settings.json"), "{ not json", "the user's file is left alone")
    }

    /// One agent's broken config stops that agent only — the others
    /// are installed (and removed) all the same, and the result says which
    /// failed and why, without a path.
    func testOneBrokenConfigDoesNotStopTheOtherAgents() throws {
        try seedVendors()
        try write(".codex/hooks.json", "{ \"theme\": ")
        let results = try HooksInstaller.install()
        XCTAssertEqual(results.count, AgentID.allCases.count)
        XCTAssertEqual(results.filter { $0.failure != nil }.map(\.agent), [.codex])
        XCTAssertEqual(results.first { $0.agent == .codex }?.failure, .invalidJSON)
        for agent in AgentID.priority where agent != .codex {
            XCTAssertTrue(HooksSupport.inspect(agent).carriesHook, "\(agent.rawValue) is installed although Codex failed early in line")
        }
        XCTAssertEqual(read(".codex/hooks.json"), "{ \"theme\": ")

        let status = HooksSupport.status(after: results)
        XCTAssertEqual(status.failures, [.codex: .invalidJSON])
        let label = status.label(installed: AgentID.allCases.count - 1, lang: .zh)
        XCTAssertTrue(label.contains("Codex"), label)
        XCTAssertTrue(label.contains(L10n.t(.hooksFailureInvalidJSON, .zh)), label)
        XCTAssertFalse(label.contains(tempHome.path) || label.contains(".json"), "no path in the UI: \(label)")
        XCTAssertFalse(label.contains("refusing"), "no English installer error in the zh UI: \(label)")

        try write(".cursor/hooks.json", "[\"pulse-hook\"]")
        let removed = HooksInstaller.uninstall()
        XCTAssertEqual(removed.filter { $0.failure != nil }.map(\.agent), [.cursor], "\(removed.map(\.line))")
        XCTAssertFalse(HooksSupport.inspect(.claude).carriesHook, "Claude is removed although Cursor failed")
    }

    /// An install rewrites only `hooks` — every other key, its order
    /// and its formatting stay exactly as the user wrote them.
    func testInstallLeavesEverythingOutsideHooksUntouched() throws {
        let original = """
        {
          "zeta": 1,
          "model":    "opus",
          "alpha": {"b": 2, "a": [1, 2.50, 3]},
          "hooks": {
            "PreToolUse": [
              {"matcher": "Bash", "hooks": [{"type": "command", "command": "~/bin/guard.sh"}]}
            ]
          },
          "env": {"Z": "1", "A": "2"}
        }

        """
        try write(".claude/settings.json", original)
        try HooksInstaller.install(agents: [.claude])
        let installed = try XCTUnwrap(read(".claude/settings.json"))
        let hooksStart = try XCTUnwrap(installed.range(of: "\"hooks\": ")).upperBound
        let head = String(installed[..<hooksStart])
        XCTAssertTrue(original.hasPrefix(head), "every byte before hooks is the user's")
        XCTAssertTrue(installed.hasSuffix(",\n  \"env\": {\"Z\": \"1\", \"A\": \"2\"}\n}\n"), installed)
        XCTAssertTrue(installed.contains(#"{"matcher": "Bash", "hooks": [{"type": "command", "command": "~/bin/guard.sh"}]}"#), "the user's own entry, verbatim")
        let userHook = try XCTUnwrap(installed.range(of: "guard.sh"))
        let pulseHook = try XCTUnwrap(installed.range(of: "claude SessionStart"))
        XCTAssertLessThan(userHook.lowerBound, pulseHook.lowerBound, "the user's events keep their place; Pulse's come after")
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(installed.utf8)) as? [String: Any])
        XCTAssertEqual(HooksInstaller.installedEvents(.claude, text: installed), Set(AgentID.claude.spec.hooks.events.map(\.name)))

        // Stripping after the user edited elsewhere keeps their edit and
        // their formatting; only Pulse's entries leave.
        let edited = installed.replacingOccurrences(of: "\"model\":    \"opus\"", with: "\"model\":    \"sonnet\"")
        try write(".claude/settings.json", edited)
        HooksInstaller.uninstall(agents: [.claude])
        let after = try XCTUnwrap(read(".claude/settings.json"))
        XCTAssertFalse(HooksInstaller.containsPulseMarker(after))
        XCTAssertTrue(after.hasPrefix("{\n  \"zeta\": 1,\n  \"model\":    \"sonnet\",\n  \"alpha\": {\"b\": 2, \"a\": [1, 2.50, 3]},\n  \"hooks\": "), after)
        XCTAssertTrue(after.contains("~/bin/guard.sh"))
        XCTAssertTrue(after.hasSuffix(",\n  \"env\": {\"Z\": \"1\", \"A\": \"2\"}\n}\n"), after)
    }

    /// Antigravity's `hooks.json` is shared by every hook, keyed by hook
    /// name: Pulse adds its one member, `pulse`, after the person's own and
    /// removes only it — every other byte as written. A tool event nests its
    /// handler under a matcher, the others list it flat; the timeout is in
    /// seconds. A file Pulse created goes on removal, with the folder it
    /// made; a `pulse` member Pulse did not write is the person's.
    func testAntigravityOwnsOneNamedMemberOfItsSharedFile() throws {
        let path = ".gemini/config/hooks.json"
        let original = """
        {
          "my-linter-hook": {
            "PostToolUse": [
              {"matcher": "run_command", "hooks": [{"type": "command", "command": "./scripts/lint.sh", "timeout": 10}]}
            ]
          },
          "safety-gate": {"enabled": false, "PreToolUse": [{"matcher": "run_command", "hooks": [{"command": "./scripts/safety-check.sh"}]}]}
        }

        """
        try write(path, original)
        XCTAssertEqual(try HooksInstaller.install(agents: [.antigravity]).map(\.failure), [nil])
        let installed = try XCTUnwrap(read(path))
        let member = try XCTUnwrap(installed.range(of: ",\n  \"pulse\": "))
        XCTAssertEqual(String(installed[..<member.lowerBound]) + "\n}\n", original, "every byte before Pulse's member is the person's")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(installed.utf8)) as? [String: Any])
        XCTAssertEqual(Set(root.keys), ["my-linter-hook", "safety-gate", "pulse"])
        let pulse = try XCTUnwrap(root["pulse"] as? [String: Any])
        XCTAssertEqual(Set(pulse.keys), Set(AgentID.antigravity.spec.hooks.events.map(\.name)))
        let tool = try XCTUnwrap((pulse["PostToolUse"] as? [[String: Any]])?.first)
        XCTAssertEqual(tool["matcher"] as? String, "*")
        let handler = try XCTUnwrap((tool["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(handler["timeout"] as? Int, HooksInstaller.hookTimeoutSeconds)
        XCTAssertEqual(handler["command"] as? String, HooksInstaller.hookCommand(agent: .antigravity, event: "PostToolUse"))
        let flat = try XCTUnwrap((pulse["Stop"] as? [[String: Any]])?.first)
        XCTAssertNil(flat["matcher"], "a lifecycle event lists its handler flat")
        XCTAssertEqual(flat["type"] as? String, "command")
        XCTAssertEqual(flat["command"] as? String, HooksInstaller.hookCommand(agent: .antigravity, event: "Stop"))
        XCTAssertEqual(HooksInstaller.installedEvents(.antigravity, text: installed), Set(pulse.keys))
        XCTAssertEqual(HooksSupport.inspect(.antigravity), .complete)
        try HooksInstaller.install(agents: [.antigravity])
        XCTAssertEqual(read(path), installed, "a second install changes nothing")

        // The person edits their own hook since: removal keeps the edit and
        // takes Pulse's member only.
        let edited = installed.replacingOccurrences(of: "\"timeout\": 10", with: "\"timeout\": 20")
        try write(path, edited)
        HooksInstaller.uninstall(agents: [.antigravity])
        XCTAssertEqual(read(path), original.replacingOccurrences(of: "\"timeout\": 10", with: "\"timeout\": 20"))

        // No file: Pulse's own document, gone again on removal with the
        // folder it made.
        let folder = tempHome.appendingPathComponent(".gemini/config")
        try FileManager.default.removeItem(at: folder)
        try HooksInstaller.install(agents: [.antigravity])
        let fresh = try XCTUnwrap(read(path))
        XCTAssertTrue(fresh.hasPrefix("{\n  \"pulse\": {\n"), fresh)
        HooksInstaller.uninstall(agents: [.antigravity])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the file and the folder Pulse made are gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempHome.appendingPathComponent(".gemini").path))

        // A `pulse` member Pulse did not write is refused and never removed.
        let theirs = "{\"pulse\": {\"Stop\": [{\"command\": \"./mine.sh\"}]}}\n"
        try write(path, theirs)
        XCTAssertEqual(try HooksInstaller.install(agents: [.antigravity]).map(\.failure), [.notOurs])
        HooksInstaller.uninstall(agents: [.antigravity])
        XCTAssertEqual(read(path), theirs)
    }

    /// Qwen Code's entries run in the background, like Claude's; Droid has
    /// no background hooks, so its entries carry no `async` and its own
    /// `hooksDisabled` inside `hooks` is kept — and read, never written.
    func testQwenAndDroidUseTheNestedShape() throws {
        try FileManager.default.createDirectory(at: tempHome.appendingPathComponent(".qwen"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempHome.appendingPathComponent(".factory"), withIntermediateDirectories: true)
        let qwenOriginal = "{\n  \"model\": {\"name\": \"qwen3-coder-plus\"}\n}\n"
        try write(".qwen/settings.json", qwenOriginal)
        let droidOriginal = "{\n  \"model\": \"glm-4.6\",\n  \"hooks\": {\"hooksDisabled\": false}\n}\n"
        try write(".factory/settings.json", droidOriginal)
        XCTAssertEqual(try HooksInstaller.install(agents: [.qwen, .droid]).map(\.failure), [nil, nil])

        let qwen = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(read(".qwen/settings.json")).utf8)) as? [String: Any])
        let qwenHooks = try XCTUnwrap(qwen["hooks"] as? [String: Any])
        XCTAssertEqual(Set(qwenHooks.keys), Set(AgentID.qwen.spec.hooks.events.map(\.name)))
        let permission = try XCTUnwrap(((qwenHooks["PermissionRequest"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(permission["async"] as? Bool, true, "Qwen never reads a decision from Pulse")
        XCTAssertEqual((qwenHooks["Notification"] as? [[String: Any]])?.first?["matcher"] as? String, "permission_prompt|idle_prompt")

        let droidText = try XCTUnwrap(read(".factory/settings.json"))
        let droid = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(droidText.utf8)) as? [String: Any])
        let droidHooks = try XCTUnwrap(droid["hooks"] as? [String: Any])
        XCTAssertEqual(droidHooks["hooksDisabled"] as? Bool, false, "the person's switch stays")
        XCTAssertEqual(Set(droidHooks.keys), Set(AgentID.droid.spec.hooks.events.map(\.name)).union(["hooksDisabled"]))
        for event in AgentID.droid.spec.hooks.events {
            let entry = try XCTUnwrap(((droidHooks[event.name] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first)
            XCTAssertNil(entry["async"], "\(event.name): Droid has no background hooks")
            XCTAssertEqual(entry["timeout"] as? Int, HooksInstaller.hookTimeoutSeconds)
        }
        XCTAssertEqual(HooksSupport.inspect(.qwen), .complete)
        XCTAssertEqual(HooksSupport.inspect(.droid), .complete)

        HooksInstaller.uninstall(agents: [.qwen, .droid])
        XCTAssertEqual(read(".qwen/settings.json"), qwenOriginal)
        XCTAssertEqual(read(".factory/settings.json"), droidOriginal)

        let switches = AgentID.droid.spec.hooks.offSwitches
        let nested = Connection.offBy(switches, read: { $0 == ".factory/settings.json" ? #"{"hooks": {"hooksDisabled": true}}"# : nil }, list: { _ in [] })
        XCTAssertEqual(nested, .turnedOff, "inside settings.json's hooks")
        let top = Connection.offBy(switches, read: { $0 == ".factory/hooks.json" ? #"{"hooksDisabled": true}"# : nil }, list: { _ in [] })
        XCTAssertEqual(top, .turnedOff, "at the top of hooks.json")
        XCTAssertNil(Connection.offBy(switches, read: { _ in #"{"hooks": {"hooksDisabled": false}}"# }, list: { _ in [] }))
    }

    /// A `hooks` member left empty by an uninstall goes, with its comma;
    /// a file without one gets it after its last member.
    func testTheHooksMemberIsAddedAndRemovedCleanly() throws {
        let added = try JSONSplice.replacingHooks(
            in: "{\n  \"a\": 1\n}\n", pulse: [("Stop", ["{\"x\": 1}"])],
            isPulse: { _ in false }, ensureVersion: false, dropEmptyHooks: false
        )
        XCTAssertEqual(added, "{\n  \"a\": 1,\n  \"hooks\": {\n    \"Stop\": [\n      {\"x\": 1}\n    ]\n  }\n}\n")
        let removed = try JSONSplice.replacingHooks(
            in: added, pulse: [], isPulse: { $0.contains("\"x\"") }, ensureVersion: false, dropEmptyHooks: true
        )
        XCTAssertEqual(removed, "{\n  \"a\": 1\n}\n")
        let inline = try JSONSplice.replacingHooks(
            in: #"{"theme":"Dracula"}"#, pulse: [("Stop", [#"{"x": 1}"#])],
            isPulse: { _ in false }, ensureVersion: true, dropEmptyHooks: false
        )
        XCTAssertEqual(inline, #"{"theme":"Dracula", "version": 1, "hooks": {"Stop": [{"x": 1}]}}"#)
        XCTAssertThrowsError(try JSONSplice.replacingHooks(in: "[1]", pulse: [], isPulse: { _ in false }, ensureVersion: false, dropEmptyHooks: false))
    }

    /// A matcher group the person shares with Pulse keeps their handler
    /// when Pulse's goes; a group of Pulse's alone goes whole.
    func testASharedMatcherGroupKeepsTheUsersHandler() throws {
        let isPulse: (String) -> Bool = { HooksInstaller.containsPulseMarker($0) }
        let shared = #"{"matcher": "Bash", "hooks": [{"type": "command", "command": "/x/pulse-hook claude Stop"}, {"type": "command", "command": "my-lint"}]}"#
        XCTAssertEqual(
            JSONSplice.stripped(shared, isPulse: isPulse),
            #"{"matcher": "Bash", "hooks": [{"type": "command", "command": "my-lint"}]}"#
        )
        let ours = #"{"matcher": "", "hooks": [{"type": "command", "command": "/x/pulse-hook claude Stop"}]}"#
        XCTAssertNil(JSONSplice.stripped(ours, isPulse: isPulse))
        let theirs = #"{"matcher": "", "hooks": [{"type": "command", "command": "my-lint"}]}"#
        XCTAssertEqual(JSONSplice.stripped(theirs, isPulse: isPulse), theirs)
        XCTAssertNil(JSONSplice.stripped(#"{"command": "/x/pulse-hook cursor stop"}"#, isPulse: isPulse))
        let removed = try JSONSplice.replacingHooks(
            in: "{\"hooks\": {\"Stop\": [\(shared)]}}", pulse: [], isPulse: isPulse, ensureVersion: false, dropEmptyHooks: true
        )
        XCTAssertTrue(removed.contains("my-lint"))
        XCTAssertFalse(removed.contains("pulse-hook"))
    }

    /// The launcher as a whole token, never a substring.
    func testMarkersNeverClaimAUsersOwnHook() {
        XCTAssertTrue(HooksInstaller.containsPulseMarker("/x/pulse-hook claude Stop"))
        XCTAssertTrue(HooksInstaller.containsPulseMarker(#""/Users/me/Library/Application Support/Pulse/pulse-hook" claude Stop"#))
        XCTAssertTrue(HooksInstaller.containsPulseMarker(#"{"command": "\"/a b/pulse-hook\" claude Stop"}"#))
        XCTAssertTrue(HooksInstaller.containsPulseMarker(#"{"command":"\/x\/pulse-hook claude"}"#), "JSONSerialization escapes slashes")
        XCTAssertFalse(HooksInstaller.containsPulseMarker("/Applications/Pulse.app/Contents/MacOS/PulseBar --hook claude"),
                       "only the launcher marks an entry as Pulse's")
        XCTAssertFalse(HooksInstaller.containsPulseMarker("mytool --hook-dir /tmp"))
        XCTAssertFalse(HooksInstaller.containsPulseMarker("~/bin/impulse-hook.sh"), "impulse-hook is not pulse-hook")
        XCTAssertFalse(HooksInstaller.containsPulseMarker("/x/pulse-hook.sh"))
        XCTAssertFalse(HooksInstaller.containsPulseMarker("/x/my-pulse-hook claude"))
        XCTAssertFalse(HooksInstaller.containsPulseMarker("PulseBarHelper --hooks"))
    }

    /// A user's `impulse-hook.sh` survives an install and an
    /// uninstall.
    func testAUsersImpulseHookIsNeverRemoved() throws {
        let original = """
        {
          "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "~/bin/impulse-hook.sh"}]}]}
        }

        """
        try write(".claude/settings.json", original)
        try HooksInstaller.install(agents: [.claude])
        XCTAssertTrue(read(".claude/settings.json")?.contains("impulse-hook.sh") == true)
        try write(".claude/settings.json", (read(".claude/settings.json") ?? "").replacingOccurrences(of: "\"hooks\": {", with: "\"theme\": \"dark\",\n  \"hooks\": {"))
        HooksInstaller.uninstall(agents: [.claude])
        let after = try XCTUnwrap(read(".claude/settings.json"))
        XCTAssertTrue(after.contains("~/bin/impulse-hook.sh"), after)
        XCTAssertFalse(HooksInstaller.containsPulseMarker(after))
    }

    /// The edges of a user's JSON — a non-array event, a
    /// user's empty event, CRLF, a byte-order mark, comments.
    func testJSONSpliceEdges() throws {
        let pulse = [("Stop", [#"{"x": 1}"#])]
        let isPulse: (String) -> Bool = { $0.contains(#""x""#) }
        // A non-array event Pulse must add to: refused, never a duplicate key.
        XCTAssertThrowsError(try JSONSplice.replacingHooks(
            in: #"{"hooks": {"Stop": {"hooks": []}}}"#, pulse: pulse, isPulse: isPulse, ensureVersion: false, dropEmptyHooks: false
        )) { error in XCTAssertTrue(error is JSONSplice.UnexpectedShape) }
        XCTAssertThrowsError(try JSONSplice.replacingHooks(
            in: #"{"hooks": []}"#, pulse: pulse, isPulse: isPulse, ensureVersion: false, dropEmptyHooks: false
        ), "a hooks that is not an object is not replaced")
        // A non-array event Pulse does not touch stays as it is.
        let other = try JSONSplice.replacingHooks(
            in: #"{"hooks": {"Custom": "x"}}"#, pulse: pulse, isPulse: isPulse, ensureVersion: false, dropEmptyHooks: false
        )
        XCTAssertEqual(other, #"{"hooks": {"Custom": "x", "Stop": [{"x": 1}]}}"#)
        // The user's own empty event stays through an install and an uninstall.
        let empty = #"{"hooks": {"Stop": [], "Start": []}}"#
        let installed = try JSONSplice.replacingHooks(in: empty, pulse: pulse, isPulse: isPulse, ensureVersion: false, dropEmptyHooks: false)
        XCTAssertEqual(installed, #"{"hooks": {"Stop": [{"x": 1}], "Start": []}}"#)
        let stripped = try JSONSplice.replacingHooks(in: installed, pulse: [], isPulse: isPulse, ensureVersion: false, dropEmptyHooks: true)
        XCTAssertEqual(stripped, #"{"hooks": {"Start": []}}"#)
        XCTAssertEqual(try JSONSplice.replacingHooks(in: empty, pulse: [], isPulse: isPulse, ensureVersion: false, dropEmptyHooks: true), empty)
        // CRLF stays CRLF.
        let crlf = "{\r\n  \"a\": 1\r\n}\r\n"
        let crlfOut = try JSONSplice.replacingHooks(in: crlf, pulse: pulse, isPulse: isPulse, ensureVersion: false, dropEmptyHooks: false)
        XCTAssertEqual(crlfOut, "{\r\n  \"a\": 1,\r\n  \"hooks\": {\r\n    \"Stop\": [\r\n      {\"x\": 1}\r\n    ]\r\n  }\r\n}\r\n")
        XCTAssertFalse(crlfOut.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "no bare LF")
        // A byte-order mark is kept, and the JSON after it read.
        let bom = "\u{FEFF}{\"a\": 1}"
        let bomOut = try JSONSplice.replacingHooks(in: bom, pulse: pulse, isPulse: isPulse, ensureVersion: false, dropEmptyHooks: false)
        XCTAssertEqual(bomOut, "\u{FEFF}{\"a\": 1, \"hooks\": {\"Stop\": [{\"x\": 1}]}}")
        // Comments: found outside strings only.
        XCTAssertTrue(JSONSplice.hasComments("{\n  // mine\n  \"a\": 1\n}"))
        XCTAssertTrue(JSONSplice.hasComments("{ /* mine */ \"a\": 1 }"))
        XCTAssertFalse(JSONSplice.hasComments(#"{"url": "https://example.com/a", "q": "a \" // b"}"#))
    }

    /// A settings file with comments is refused with its own
    /// reason, in the person's language, and left alone.
    func testAJSONCSettingsFileIsRefusedAsHavingComments() throws {
        let jsonc = "{\n  // my theme\n  \"theme\": \"dark\"\n}\n"
        try write(".claude/settings.json", jsonc)
        let results = try HooksInstaller.install(agents: [.claude])
        XCTAssertEqual(results.map(\.failure), [.hasComments])
        XCTAssertEqual(read(".claude/settings.json"), jsonc)
        XCTAssertEqual(HooksInstaller.Failure.hasComments.text(.en), L10n.t(.hooksFailureHasComments, .en))
        XCTAssertNotEqual(L10n.t(.hooksFailureHasComments, .zh), L10n.t(.hooksFailureHasComments, .en))
        try write(".codex/hooks.json", #"{"hooks": {"Stop": {"command": "x"}}}"#)
        let shape = try HooksInstaller.install(agents: [.codex])
        XCTAssertEqual(shape.map(\.failure), [.unexpectedShape])
        // A byte-order mark is no reason to refuse.
        try write(".cursor/hooks.json", "\u{FEFF}{\"version\": 1}\n")
        let cursor = try HooksInstaller.install(agents: [.cursor])
        XCTAssertEqual(cursor.map(\.failure), [nil])
        XCTAssertTrue(HooksSupport.inspect(.cursor).carriesHook)
    }

    /// The Settings lines say each agent's connection — installed, needing
    /// an update or not, what was heard last and when, and which agents
    /// never report a wait; the agents that are not on this Mac share one
    /// line.
    func testSettingsSaysEachAgentsConnection() {
        let now: Int64 = 1_800_000_000_000
        let present: Set<AgentID> = [.claude, .codex, .cursor, .copilot]
        let connections = [
            Connection(agent: .claude, install: .complete, lastHeard: Connection.Heard(event: "Stop", ms: now - 12 * 60_000)),
            Connection(agent: .codex, install: .partial(found: 4, of: 6)),
            Connection(agent: .cursor, install: .complete),
            Connection(agent: .antigravity, install: .notInstalled),
            Connection(agent: .copilot, install: .notInstalled),
            Connection(agent: .opencode, install: .notInstalled),
            Connection(agent: .pi, install: .notInstalled),
        ]
        let lines = SettingsModel.hookAgents(connections: connections, present: present, nowMs: now, lang: .en)
        XCTAssertEqual(lines.map(\.agent), [.claude, .codex, .cursor, .copilot])
        let claude = lines[0]
        XCTAssertTrue(claude.installed)
        XCTAssertEqual(
            claude.detail,
            String(format: L10n.t(.settingsHookHeard, .en), "Stop", L10n.ago(now - 12 * 60_000, nowMs: now, .en))
        )
        XCTAssertNil(claude.noWaits)
        let codex = lines.first { $0.agent == .codex }
        XCTAssertEqual(codex?.state, String(format: L10n.t(.settingsHookPartial, .en), 4, 6))
        XCTAssertEqual(codex?.detail, L10n.t(.settingsHookNoEvent, .en))
        XCTAssertEqual(codex?.noWaits, L10n.t(.detailNoWaits, .en))
        XCTAssertEqual(lines.first { $0.agent == .cursor }?.noWaits, L10n.t(.detailNoWaits, .en))
        let copilot = lines.first { $0.agent == .copilot }
        XCTAssertEqual(copilot?.state, L10n.t(.hooksMissing, .en))
        XCTAssertEqual(copilot?.detail, "", "nothing heard is said only where a hook is")
        XCTAssertNil(copilot?.noWaits)
        XCTAssertEqual(copilot?.installed, false, "an agent here without its hook says so; Install all fixes it")
        let model = SettingsModel(
            lang: .en, launchAtLogin: false, notifications: .allowed, hooksStatus: "", hooksInstalled: true,
            hookAgents: lines, version: ""
        )
        XCTAssertTrue(model.hooksNeedUpdate, "a partial install is said once, under Install all")
        let absent = SettingsModel.absentAgents(connections: connections, present: present)
        XCTAssertEqual(absent, [.antigravity, .opencode, .pi, .qwen, .droid], "in roster order")
        let line = SettingsModel.absentLine(absent, lang: .en)
        XCTAssertNotNil(line)
        for agent in absent { XCTAssertTrue(line?.contains(agent.displayName) == true, agent.rawValue) }
        XCTAssertNil(SettingsModel.absentLine([], lang: .en), "nothing to say when every agent is here")
    }

    /// A failed install names the agent and why.
    func testAFailedInstallIsItsOwnLine() {
        let connections = AgentID.allCases.map { agent in
            Connection.make(
                agent: agent, probed: .notInstalled,
                failure: agent == .opencode ? .invalidJSON : nil, heard: nil, ignored: nil
            )
        }
        let lines = SettingsModel.hookAgents(connections: connections, present: [], nowMs: 0, lang: .en)
        XCTAssertEqual(lines.map(\.agent), [.opencode])
        XCTAssertEqual(lines[0].tone, .warning)
        XCTAssertTrue(lines[0].state.contains(L10n.t(.hooksFailureInvalidJSON, .en)), lines[0].state)
    }

    /// An install read from disk: whole after Install all; partial when an
    /// event is taken out by hand; stale when the launcher is gone; and
    /// Install all makes it whole again.
    func testTheConnectionIsReadFromTheConfig() throws {
        try seedVendors()
        try HooksInstaller.install()
        for agent in AgentID.allCases {
            XCTAssertEqual(HooksSupport.inspect(agent), .complete, agent.rawValue)
        }
        let url = tempHome.appendingPathComponent(".claude/settings.json")
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        hooks.removeValue(forKey: "Stop")
        root["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: root).write(to: url)
        let events = Set(AgentID.claude.spec.hooks.events.map(\.name))
        XCTAssertEqual(HooksSupport.inspect(.claude), .partial(found: events.count - 1, of: events.count))
        XCTAssertTrue(HooksSupport.inspect(.claude).carriesHook, "partial still carries the hook")

        try FileManager.default.removeItem(at: HooksInstaller.launcherURL)
        XCTAssertEqual(HooksSupport.inspect(.codex), .staleLauncher, "the launcher its hooks run is gone")

        try HooksInstaller.install()
        XCTAssertEqual(HooksSupport.inspect(.claude), .complete)
        XCTAssertEqual(HooksSupport.inspect(.codex), .complete)
        HooksInstaller.uninstall()
        XCTAssertEqual(HooksSupport.inspect(.claude), .notInstalled)
    }

    /// What the person added after the install is theirs: installing again
    /// and then removing never puts the first install's original back over
    /// it.
    func testAnEditBetweenTwoInstallsSurvivesTheUninstall() throws {
        try write(".claude/settings.json", "{\n    \"model\": \"opus\"\n}\n")
        try HooksInstaller.install(agents: [.claude])
        let installed = try XCTUnwrap(read(".claude/settings.json"))
        try write(".claude/settings.json", installed.replacingOccurrences(of: "\"opus\"", with: "\"sonnet\""))
        try HooksInstaller.install(agents: [.claude])
        XCTAssertEqual(HooksSupport.inspect(.claude), .complete)
        HooksInstaller.uninstall(agents: [.claude])
        let left = try XCTUnwrap(read(".claude/settings.json"))
        XCTAssertTrue(left.contains("sonnet"), left)
        XCTAssertFalse(HooksInstaller.containsPulseMarker(left), left)
    }

    /// A removal that could not write keeps its record: the next try still
    /// knows the original.
    func testARefusedRemovalKeepsItsRecord() throws {
        let original = "{\n    \"model\": \"opus\"\n}\n"
        try write(".claude/settings.json", original)
        try HooksInstaller.install(agents: [.claude])
        let installed = try XCTUnwrap(read(".claude/settings.json"))
        try write(".claude/settings.json", installed + "}")
        HooksInstaller.uninstall(agents: [.claude])
        XCTAssertEqual(read(".claude/settings.json"), installed + "}", "broken JSON is left alone")
        try write(".claude/settings.json", installed)
        HooksInstaller.uninstall(agents: [.claude])
        XCTAssertEqual(read(".claude/settings.json"), original)
    }

    /// Pulse 41 to 43 held Claude's `PermissionRequest` open for an answer.
    /// That entry reads as needing an update, and an install puts it in the
    /// background.
    func testAHookThatStillHoldsAPermissionNeedsAnUpdate() throws {
        try write(".claude/settings.json", "{}\n")
        try HooksInstaller.install(agents: [.claude])
        let text = try XCTUnwrap(read(".claude/settings.json"))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        var groups = try XCTUnwrap(hooks["PermissionRequest"] as? [[String: Any]])
        var body = try XCTUnwrap((groups[0]["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(body["async"] as? Bool, true)
        body["async"] = nil
        body["timeout"] = 120
        groups[0]["hooks"] = [body]
        hooks["PermissionRequest"] = groups
        root["hooks"] = hooks
        try write(".claude/settings.json", String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self))
        XCTAssertTrue(HooksSupport.inspect(.claude).needsUpdate)
        try HooksInstaller.install(agents: [.claude])
        XCTAssertEqual(HooksSupport.inspect(.claude), .complete)
        XCTAssertFalse(try XCTUnwrap(read(".claude/settings.json")).contains("120"))
    }

    /// The launcher prints for a person asking `--status` and for no hook:
    /// nothing Pulse says can decide anything.
    func testTheLauncherPrintsForNoHook() throws {
        try write(".claude/settings.json", "{}\n")
        try HooksInstaller.install(agents: [.claude])
        let script = try String(contentsOf: HooksInstaller.launcherURL, encoding: .utf8)
        XCTAssertTrue(script.contains("--decide) exit 0"), "an older module's question gets silence")
        for name in AgentID.allCases.flatMap({ $0.spec.hooks.events.map(\.name) }) {
            XCTAssertFalse(script.contains(name), "\(name) is special to the launcher")
        }
    }

    func testOwnedModuleDriftIsDetectedAndAutoSyncedOnlyWhenUntouched() throws {
        try seedVendors()
        try HooksInstaller.install(agents: [.pi])
        XCTAssertEqual(HooksSupport.inspect(.pi), .complete)

        // Simulate an older version of pi.js that Pulse itself wrote (ledger.written matches disk).
        let piURL = HooksInstaller.configURL(for: .pi)
        let fresh = try String(contentsOf: piURL, encoding: .utf8)
        let older = fresh + "// older version marker\n"
        try older.write(to: piURL, atomically: true, encoding: .utf8)
        var ledger = HooksInstaller.loadLedger()
        var entry = try XCTUnwrap(ledger[piURL.resolvingSymlinksInPath().path])
        entry.written = older
        ledger[piURL.resolvingSymlinksInPath().path] = entry
        try HooksInstaller.saveLedger(ledger)

        XCTAssertEqual(HooksSupport.inspect(.pi), .outdatedModule)
        XCTAssertTrue(HooksSupport.inspect(.pi).needsUpdate)

        // Auto-sync silently upgrades untouched owned modules back to .complete.
        let synced = HooksInstaller.syncOwnedModulesIfUntouched()
        XCTAssertEqual(synced, [.pi])
        XCTAssertEqual(HooksSupport.inspect(.pi), .complete)

        // If the user hand-edits pi.js (no longer equals ledger.written), auto-sync leaves it alone
        // and inspect honestly reports .outdatedModule.
        let custom = fresh + "// user custom edit\n"
        try custom.write(to: piURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(HooksInstaller.syncOwnedModulesIfUntouched(), [])
        XCTAssertEqual(HooksSupport.inspect(.pi), .outdatedModule)
        XCTAssertEqual(try String(contentsOf: piURL, encoding: .utf8), custom)
    }
}

final class AttentionWatcherReArmTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-watcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    /// A deleted file cannot be reopened, so the watch would have stayed dead
    /// for the life of the process: re-arming recreates it, with a header.
    func testAFileThatWasDeletedIsRecreatedWhenTheWatchReArms() throws {
        let file = home.appendingPathComponent(EventLog.fileName)
        let watcher = AttentionWatcher()
        defer { watcher.stop() }
        watcher.start(url: file) {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: file)

        watcher.arm()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(AttentionProtocol.headerPrefix), text)
    }
}

/// Turn — vendor event sequences, from the attention file to the lamp.
///
/// Swift Testing. Every sequence is one row of `TurnTruthTests.cases`
/// and one named test in the report, so a failing vendor order reads as
/// "claude · finished turn → your turn, not red" rather than as one assertion
/// buried in a hundred-line method. Each row is a sequence of lines exactly as
/// the hooks write them, read into the real session book and projected by the
/// real projection and builder; the expectations are what the user would see.
/// The protocol's kinds, and the receiver writing them.
@Suite("Protocol kinds")
struct ProtocolKindTests {
    @Test func theReceiverWritesTheProtocolKinds() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-turn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        // An explicit file, not a global override: suites run in parallel.
        let attention = home.appendingPathComponent(EventLog.fileName)
        defer { try? FileManager.default.removeItem(at: home) }
        let stop = PulseHookReceiver.interpret(agent: .claude, event: "Stop", payload: [:])
        let failure = PulseHookReceiver.interpret(agent: .claude, event: "StopFailure", payload: [:])
        let precompact = PulseHookReceiver.interpret(agent: .claude, event: "PreCompact", payload: [:])
        #expect(stop?.action == .turn)
        #expect(failure?.action == .failedTurn)
        #expect(precompact == nil, "never installed: not read")

        // The installed Claude hooks pass the vendor's event name.
        let here: (AgentID, [String: String]) -> (pid: Int32, landing: String) = { _, _ in (0, "") }
        let t0: Int64 = 1_780_000_000_000
        PulseHookReceiver.run(arguments: ["PulseBar", "--hook", "claude", "Stop"],
                              stdin: #"{"session_id":"s1","cwd":"/p","last_assistant_message":"All tests pass."}"#,
                              logURL: attention, nowMs: t0,
                              locate: here)
        PulseHookReceiver.run(arguments: ["PulseBar", "--hook", "claude", "UserPromptSubmit"],
                              stdin: #"{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/p","prompt":"next"}"#,
                              logURL: attention, nowMs: t0 + 1_000,
                              locate: here)
        let lines = try String(contentsOf: attention, encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        #expect(lines.map { String($0[3]) } == ["turn", "working"])
        #expect(lines.map { String($0[4]) } == ["Stop", "UserPromptSubmit"], "the vendor's event")
        #expect(lines.map { String($0[0]) } == ["1", "2"], "numbered")
        #expect(lines.allSatisfy { $0.count == AttentionProtocol.columnCount })
        #expect(String(lines[0][16]) == "All tests pass.")
    }

    @Test func everyKindHasOneMeaning() {
        for kind in AttentionKind.allCases {
            #expect(AttentionProtocol.kind(kind.rawValue) == kind)
        }
        let blocking = AttentionKind.allCases.filter { $0.isBlocking }
        #expect(blocking == [.permission, .question, .waiting])
        #expect(!AttentionKind.turn.isBlocking)
        #expect(AttentionKind.turn.isOpen)
        let activity = AttentionKind.allCases.filter { $0.isActivity }
        #expect(activity == [.tool, .status])
        let resolutions = AttentionKind.allCases.filter { $0.isResolution }
        #expect(resolutions == [.done, .dismiss])
    }
}

/// The event log: one append-only file of numbered lines, read from an
/// offset.
/// v9's two new columns: a step's category, as its own adapter names the
/// tool, and the small facts a line carries (`meta`), each bounded and
/// escaped so no value can shift a column or another key.
@Suite("Protocol v9 facts")
struct LineFactsTests {
    let t0: Int64 = 1_800_000_000_000

    private func line(_ agent: AgentID, _ event: String, _ payload: [String: Any]) -> AttentionRecord {
        var full = payload
        if full["session_id"] == nil, full["sessionId"] == nil, full["sessionID"] == nil { full["session_id"] = "s1" }
        return PulseHookReceiver.record(agent: agent, event: event, payload: full, nowMs: t0)
    }

    @Test func metaRoundTripsEscapedAndBounded() {
        let meta = LineMeta(
            plan: LineMeta.Plan(done: 2, total: 5), planNow: "Fix a;b|c%d", err: "Exit code 1",
            src: "resume", why: "prompt_input_exit", agentType: "Explore", files: ["src/a;b.ts", "src/c|d.ts"], name: "Login rewrite"
        )
        let field = meta.field
        #expect(field == "plan=2/5;planNow=Fix a%3Bb%7Cc%25d;err=Exit code 1;src=resume;why=prompt_input_exit;type=Explore;files=src/a%3Bb.ts|src/c%7Cd.ts;name=Login rewrite")
        #expect(LineMeta(field: field) == meta)
        let flat = AttentionProtocol.flatten(field)
        #expect(flat == field, "one line, no tab")
        #expect(LineMeta(field: "").isEmpty)
        #expect(LineMeta(field: "plan=7/3;plan=x;color=red;err").plan == nil, "a plan is done <= total; an unknown key is skipped")
        #expect(LineMeta(field: "src=two words").src == "", "a source is a word")
        let long = LineMeta(err: String(repeating: "x", count: 400), files: (0..<40).map { "file\($0).swift" })
        let reread = LineMeta(field: long.field)
        #expect(reread.err.count == LineMeta.errLimit)
        #expect(reread.files.count <= LineMeta.maxFiles)
        #expect(LineMeta.progress([]).plan == nil, "an empty plan has no progress")
        let progress = LineMeta.progress([(status: "completed", text: "a"), (status: "in_progress", text: "b\nmore"), (status: "pending", text: "c")])
        #expect(progress.plan == LineMeta.Plan(done: 1, total: 3))
        #expect(progress.now == "b")
    }

    @Test func aV9RecordCarriesItsCategoryAndFacts() {
        let record = AttentionRecord(
            agent: .codex, kind: .tool, ms: t0, message: "src/a.rs (+1)", session: "x1", tool: "apply_patch", seq: 9,
            category: .edit, meta: LineMeta(files: ["src/a.rs", "src/b.rs"])
        )
        let columns = record.line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        #expect(columns.count == AttentionProtocol.columnCount)
        #expect(columns[14] == "edit")
        #expect(columns[15] == "files=src/a.rs|src/b.rs")
        #expect(columns[16] == "src/a.rs (+1)", "the message is last")
        #expect(AttentionRecord(line: record.line) == record)
        #expect(AttentionProtocol.columnNames.count == AttentionProtocol.columnCount)
        #expect(AttentionProtocol.headerPrefix == "# pulse-events v11 ")
    }

    /// A category is written only on a line that names a tool, as its
    /// adapter names the tool: never on a block, a status that names none,
    /// a reply, or a lifecycle line.
    @Test func onlyALineThatNamesAToolHasACategory() {
        #expect(line(.claude, "PostToolUse", ["tool_name": "Edit", "tool_input": ["file_path": "/w/a.swift"]]).category == .edit)
        #expect(line(.claude, "PostToolUse", ["tool_name": "mcp__github__create_issue"]).category == .mcp)
        #expect(line(.claude, "PostToolUse", ["tool_name": "SomethingNew"]).category == .other)
        #expect(line(.claude, "PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "ls"]]).category == nil)
        #expect(line(.claude, "UserPromptSubmit", ["prompt": "hi"]).category == nil)
        #expect(line(.copilot, "errorOccurred", ["sessionId": "c1", "recoverable": true]).category == nil)
        #expect(line(.cursor, "afterAgentResponse", ["conversation_id": "c1", "text": "Done"]).category == nil)
        #expect(line(.cursor, "afterShellExecution", ["conversation_id": "c1", "command": "ls"]).category == .shell)
        #expect(line(.pi, "tool_execution_start", ["tool_name": "grep", "tool_input": ["pattern": "TODO"]]).category == .search)
        #expect(line(.opencode, "session.tool.success", ["sessionID": "o1", "tool_name": "task", "target": "explore"]).category == .agent)
        #expect(line(.codex, "PostToolUse", ["tool_name": "spawn_agent"]).category == .agent)
        #expect(line(.copilot, "postToolUse", ["sessionId": "c1", "toolName": "update_todo"]).category == .plan)
    }

    /// Claude: how long a tool ran, a failed tool's first error line, a
    /// TodoWrite's progress, a start's source, an end's reason, a
    /// subagent's type and the session's custom title.
    @Test func claudeSaysItsStepFacts() {
        let failed = line(.claude, "PostToolUseFailure", [
            "tool_name": "Bash", "tool_input": ["command": "npm test"], "error": "Exit code 1\nFAIL login.test.ts", "duration_ms": 4187.4,
        ])
        #expect(failed.failed)
        #expect(failed.tookMs == 4187)
        #expect(failed.meta.err == "Exit code 1")
        let todo = line(.claude, "PostToolUse", ["tool_name": "TodoWrite", "tool_input": ["todos": [
            ["content": "Read", "status": "completed", "activeForm": "Reading"],
            ["content": "Fix", "status": "in_progress", "activeForm": "Fixing"],
        ]]])
        #expect(todo.meta.plan == LineMeta.Plan(done: 1, total: 2))
        #expect(todo.meta.planNow == "Fix")
        #expect(todo.category == .plan)
        let start = line(.claude, "SessionStart", ["source": "compact", "session_title": "Auth refactor"])
        #expect(start.kind == .start)
        #expect(start.meta.src == "compact")
        #expect(start.message == "Auth refactor")
        #expect(line(.claude, "SessionEnd", ["reason": "logout"]).meta.why == "logout")
        let sub = line(.claude, "SubagentStart", ["agent_id": "a1", "agent_type": "Explore"])
        #expect(sub.sub == "a1")
        #expect(sub.meta.agentType == "Explore")
        let prompt = line(.claude, "UserPromptSubmit", ["prompt": "Next step", "session_title": "Auth refactor"])
        #expect(prompt.kind == .working)
        #expect(prompt.message == "Next step")
        #expect(prompt.meta.name == "Auth refactor")
        let skill = line(.claude, "PostToolUse", ["tool_name": "Skill", "tool_input": ["skill": "review"]])
        #expect(skill.category == .skill)
        #expect(skill.message == "review")
    }

    /// Cursor and VS Code run Claude's settings hooks with their own
    /// payloads: an ignored line that says so, never a Claude row.
    @Test func anotherHostRunningClaudesHookIsNotClaude() {
        let reason = PulseHookReceiver.Ignored.otherHost.rawValue
        let cursor = line(.claude, "PostToolUse", ["conversation_id": "c1", "generation_id": "g1", "tool_name": "Shell"])
        #expect(cursor.kind == .ignored)
        #expect(cursor.message == reason)
        let versioned = line(.claude, "Stop", ["cursor_version": "2.1.0"])
        #expect(versioned.message == reason)
        let vscode = line(.claude, "Stop", ["timestamp": "2026-10-20T09:15:02.123Z", "hook_event_name": "Stop"])
        #expect(vscode.message == reason)
        let casing = line(.claude, "UserPromptSubmit", ["hook_event_name": "beforeSubmitPrompt", "prompt": "hi"])
        #expect(casing.message == reason)
        let claude = line(.claude, "Stop", ["hook_event_name": "Stop", "last_assistant_message": "Done."])
        #expect(claude.kind == .turn, "Claude's own payload is Claude")
        var book = SessionBook()
        book.apply(cursor, nowMs: t0)
        book.apply(vscode, nowMs: t0)
        #expect(book.sessions.isEmpty, "no row")
        #expect(Connection.reasonText(reason, lang: .en) != L10n.t(.ignoredOther, .en))
    }

    /// Codex: an `apply_patch` names its files from the patch's own
    /// headers; `update_plan` its progress; a subagent's start its type.
    @Test func codexSaysItsPatchAndPlan() {
        let patch = "*** Begin Patch\n*** Update File: a.rs\n*** Move to: b.rs\n@@\n-x\n+y\n*** Add File: c.rs\n+z\n*** End Patch"
        #expect(Codex.patchFiles(patch) == ["a.rs", "b.rs", "c.rs"])
        #expect(Codex.patchFiles("not a patch").isEmpty)
        let edit = line(.codex, "PostToolUse", ["tool_name": "apply_patch", "tool_input": ["command": patch]])
        #expect(edit.category == .edit)
        #expect(edit.message == "a.rs (+2)")
        #expect(edit.meta.files == ["a.rs", "b.rs", "c.rs"])
        let plan = line(.codex, "PostToolUse", ["tool_name": "update_plan", "tool_input": ["plan": [
            ["step": "One", "status": "completed"], ["step": "Two", "status": "in_progress"], ["step": "Three", "status": "pending"],
        ]]])
        #expect(plan.meta.plan == LineMeta.Plan(done: 1, total: 3))
        #expect(plan.meta.planNow == "Two")
        #expect(plan.message == "")
        let start = line(.codex, "SubagentStart", ["agent_id": "thread-2", "agent_type": "worker"])
        #expect(start.kind == .start)
        #expect(start.sub == "thread-2")
        #expect(start.meta.agentType == "worker")
        #expect(line(.codex, "PostCompact", ["trigger": "auto"]).kind == .status)
        #expect(line(.codex, "PostCompact", ["trigger": "manual"]).kind == .ignored)
    }

    /// Cursor's failed tool is a failed step with its failure type; an
    /// interrupted one is a stop; a session's end says why.
    @Test func cursorSaysItsFailuresAndItsEnd() {
        let failed = line(.cursor, "postToolUseFailure", [
            "conversation_id": "c1", "tool_name": "shell", "tool_input": ["command": "npm run e2e"],
            "failure_type": "timeout", "duration": 30000, "is_interrupt": false,
        ])
        #expect(failed.kind == .tool)
        #expect(failed.failed)
        #expect(failed.tookMs == 30000)
        #expect(failed.meta.err == "timeout")
        #expect(failed.message == "npm run e2e")
        #expect(line(.cursor, "postToolUseFailure", ["conversation_id": "c1", "is_interrupt": true]).kind == .stopped)
        let end = line(.cursor, "sessionEnd", ["conversation_id": "c1", "reason": "error", "error_message": "Provider down\nretry"])
        #expect(end.kind == .end)
        #expect(end.meta.why == "error")
        #expect(end.meta.err == "Provider down")
        let mcp = line(.cursor, "afterMCPExecution", ["conversation_id": "c1", "tool_name": "search_issues", "server": "github"])
        #expect(mcp.tool == "search_issues", "the payload names no server")
        #expect(mcp.category == .mcp)
    }

    /// Copilot's recoverable error says its name; a failed tool its first
    /// error line; and its own `disableAllHooks` is read, never written.
    @Test func copilotSaysItsErrors() {
        let error = line(.copilot, "errorOccurred", ["sessionId": "c1", "recoverable": true, "error": ["message": "Rate limited", "name": "RateLimitError"]])
        #expect(error.kind == .status)
        #expect(error.meta.err == "RateLimitError")
        let failed = line(.copilot, "postToolUseFailure", ["sessionId": "c1", "toolName": "bash", "error": "exit 2\nmore"])
        #expect(failed.meta.err == "exit 2")
        let switches = AgentID.copilot.spec.hooks.offSwitches
        let off = Connection.offBy(switches, read: { $0 == ".copilot/settings.json" ? #"{"disableAllHooks": true}"# : nil }, list: { _ in [] })
        #expect(off == .turnedOff)
        let on = Connection.offBy(switches, read: { _ in #"{"disableAllHooks": false}"# }, list: { _ in [] })
        #expect(on == nil)
    }

    /// OpenCode: a to-do list's progress, a batch of changed files, an
    /// archived session's end, a child's step marked as its own.
    @Test func openCodeSaysItsPlanDiffAndChildren() {
        let todo = line(.opencode, "todo.updated", ["sessionID": "o1", "todos": [
            ["status": "completed", "content": "A"], ["status": "in_progress", "content": "B"], ["status": "cancelled", "content": "C"],
        ]])
        #expect(todo.kind == .status)
        #expect(todo.meta.plan == LineMeta.Plan(done: 1, total: 3))
        #expect(todo.meta.planNow == "B")
        let diff = line(.opencode, "session.diff", ["sessionID": "o1", "files": ["a.ts", "b.ts"], "count": 5])
        #expect(diff.kind == .status)
        #expect(diff.meta.files == ["a.ts", "b.ts"])
        #expect(diff.message == "5 files changed")
        #expect(line(.opencode, "session.diff", ["sessionID": "o1", "files": [String](), "count": 0]).kind == .ignored)
        let archived = line(.opencode, "session.updated", ["sessionID": "o1", "archived": true])
        #expect(archived.kind == .end)
        #expect(archived.meta.why == "archived")
        #expect(line(.opencode, "session.updated", ["sessionID": "o1", "session_name": "Port"]).kind == .title)
        let childStep = line(.opencode, "session.tool.success", ["sessionID": "o1", "tool_name": "read", "target": "a.ts", "subagent_id": "ses_k"])
        #expect(childStep.sub == "ses_k")
        #expect(childStep.category == .read)
    }

    /// Pi: a start's source and a shutdown's reason, forwarded by its
    /// extension, each a word.
    @Test func piSaysWhyItStartedAndEnded() {
        #expect(line(.pi, "session_start", ["source": "resume"]).meta.src == "resume")
        #expect(line(.pi, "session_shutdown", ["reason": "quit"]).meta.why == "quit")
        #expect(line(.pi, "session_shutdown", ["reason": "a sentence, not a word"]).meta.why == "")
    }
}

@Suite("Event log")
struct EventLogTests {
    let t0: Int64 = 1_800_000_000_000
    static let hour: Int64 = 60 * 60 * 1000

    final class Home {
        let url: URL
        init() {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("pulse-events-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: url) }
        var log: URL { url.appendingPathComponent(EventLog.fileName) }
        var size: Int {
            ((try? FileManager.default.attributesOfItem(atPath: log.path))?[.size] as? NSNumber)?.intValue ?? 0
        }
    }

    private func record(
        _ kind: AttentionKind, _ ms: Int64, session: String = "s1", message: String = "",
        tool: String = "", cwd: String = "/w", agent: AgentID = .claude, seq: Int64 = 0
    ) -> AttentionRecord {
        AttentionRecord(agent: agent, kind: kind, ms: ms, message: message, session: session, cwd: cwd, tool: tool, seq: seq)
    }

    /// Records numbered from 1, as a log holds them.
    private func numbered(_ records: [AttentionRecord]) -> [AttentionRecord] {
        records.enumerated().map { index, record in
            var copy = record
            copy.seq = Int64(index + 1)
            return copy
        }
    }

    // MARK: - The receiver's side

    @Test func everyHookEventIsOneNumberedLineInOrderAndPrivate() throws {
        let home = Home()
        let here: (AgentID, [String: String]) -> (pid: Int32, landing: String) = { _, _ in (4242, "") }
        let events: [(String, String)] = [
            ("UserPromptSubmit", #"{"session_id":"sess-a","cwd":"/repo","prompt":"Fix the login bug"}"#),
            ("PostToolUse", #"{"session_id":"sess-a","cwd":"/repo","tool_name":"Edit","tool_input":{"file_path":"/repo/src/Main.swift"}}"#),
            ("PostToolUse", #"{"session_id":"sess-a","cwd":"/repo","tool_name":"Bash","tool_input":{"command":"swift test"}}"#),
            ("PostToolUse", #"{"tool_name":"Bash"}"#),
            ("PostToolUse", #"{"session_id":"sess-a","tool_name":"Bash","tool_input":{"command":"deploy with Bearer abc123secretvalue"}}"#),
        ]
        for (offset, event) in events.enumerated() {
            PulseHookReceiver.run(arguments: ["PulseBar", "--hook", "claude", event.0], stdin: event.1,
                                  logURL: home.log, nowMs: t0 + Int64(offset), locate: here)
        }
        let chunk = try #require(EventLog.read(at: home.log, after: nil))
        #expect(chunk.headerLine.hasPrefix(AttentionProtocol.headerPrefix))
        let seqs = chunk.records.map(\.seq)
        #expect(seqs == [1, 2, 3, 4, 5], "every heard event is a line, numbered in order")
        let heard = chunk.records.map(\.kind)
        #expect(heard == [.working, .tool, .tool, .ignored, .tool], "a session-less tool is heard, not a step")
        #expect(chunk.records[3].message == PulseHookReceiver.Ignored.noSession.rawValue)
        let records = chunk.records.filter { $0.kind != .ignored }
        let tools = records.map(\.tool)
        let stamps = records.map(\.ms)
        #expect(tools == ["", "Edit", "Bash", "Bash"])
        #expect(stamps == [t0, t0 + 1, t0 + 2, t0 + 4])
        let target = records[1].message
        #expect(target == "/repo/src/Main.swift")
        let secret = records[3].message
        #expect(!secret.contains("abc123secretvalue"), "\(secret)")
        let attrs = try FileManager.default.attributesOfItem(atPath: home.log.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    // MARK: - Reading from an offset

    @Test func aReaderGetsOnlyWhatIsNewAndNeverAHalfLine() throws {
        let home = Home()
        EventLog.append(record(.working, t0), at: home.log, nowMs: t0)
        let first = try #require(EventLog.read(at: home.log, after: nil))
        #expect(first.records.count == 1)
        let cursor = first.advancing(nil)
        // Nothing new.
        let none = try #require(EventLog.read(at: home.log, after: cursor))
        #expect(none.records.isEmpty)
        // A writer mid-line: the partial line waits for the next read.
        var bytes = try Data(contentsOf: home.log)
        bytes.append(Data("2\t\(t0 + 1)\tclaude\tturn".utf8))
        try bytes.write(to: home.log)
        let partial = try #require(EventLog.read(at: home.log, after: cursor))
        #expect(partial.records.isEmpty)
        #expect(partial.end == first.end)
        // The next append starts on its own line, numbered past the last
        // whole one.
        EventLog.append(record(.tool, t0 + 2, tool: "Read"), at: home.log, nowMs: t0 + 2)
        let next = try #require(EventLog.read(at: home.log, after: cursor))
        let kinds = next.records.map(\.kind)
        #expect(kinds == [.tool], "the torn line is dropped, the new one is whole")
        let seq = next.records.first?.seq
        #expect(seq == 2)
    }

    /// A missing file is an empty log, so the launch replay is over and the
    /// first wait written after it is news. A file that exists but cannot be
    /// read is a failed read (nil — the caller keeps its state).
    @Test func aMissingFileIsAnEmptyLogAndAnUnreadableOneAFailedRead() throws {
        let home = Home()
        let fresh = EventLog.read(at: home.log, after: nil)
        #expect(fresh == EventLog.Chunk.empty)
        EventLog.append(record(.working, t0), at: home.log, nowMs: t0)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: home.log.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: home.log.path) }
        let unreadable = EventLog.read(at: home.log, after: nil)
        #expect(unreadable == nil)
    }

    /// Lines end at `\n` bytes only: a U+2028, a NEL or a lone `\r` inside a
    /// field (a writer that did not clean it) never splits a record. And the
    /// receiver cleans every kind of line break out of a field.
    @Test func aLineBreakInsideAFieldNeverSplitsARecord() throws {
        let odd = "1\t\(t0)\tclaude\tpermission\tPermissionRequest\ts1\t\t/w\t\t\t\tBash\t\t\t\t\tBash: a\u{2028}b\u{85}c\rd\n"
        let data = Data((AttentionProtocol.Header(next: 2, gen: "g1").line + odd).utf8)
        let parsed = EventLog.parse(data, from: 0)
        #expect(parsed.records.count == 1)
        let record = try #require(parsed.records.first)
        #expect(record.session == "s1")
        #expect(record.tool == "Bash")
        let cleaned = PulseHookReceiver.cleanField("a\u{2028}b\u{0B}c\u{85}d\u{2029}e\u{0C}f\r\ng\th", limit: 100)
        #expect(cleaned == "a b c d e f  g h")
        #expect(AttentionProtocol.flatten("x\u{2028}") == "x")
    }

    // MARK: - The numbering

    /// A reader applies the lines numbered past the last it applied — of
    /// the log it read; every line of another log. No log there moves
    /// nothing.
    @Test func aReaderAppliesOnlyWhatIsNumberedPastItsCursor() {
        let header = AttentionProtocol.Header(next: 4, gen: "gA")
        let records = numbered([record(.working, t0), record(.tool, t0 + 1, tool: "Read"), record(.tool, t0 + 2, tool: "Edit")])
        let chunk = EventLog.Chunk(header: header, records: records, end: 300)
        let at2 = EventLog.Cursor(header: "# old", offset: 10, gen: "gA", seq: 2)
        let past2 = chunk.unapplied(after: at2).map { $0.seq }
        #expect(past2 == [3], "a rewrite of the same log: only what is new")
        let fromNothing = chunk.unapplied(after: nil).map { $0.seq }
        #expect(fromNothing == [1, 2, 3])
        let other = EventLog.Cursor(header: "# old", offset: 10, gen: "gB", seq: 9)
        let startedOver = chunk.unapplied(after: other).map { $0.seq }
        #expect(startedOver == [1, 2, 3], "a log started over is new from its first line")
        let moved = chunk.advancing(at2)
        #expect(moved == EventLog.Cursor(header: chunk.headerLine, offset: 300, gen: "gA", seq: 3))
        let stale = EventLog.Chunk(header: header, records: Array(records.prefix(1)), end: 100)
        #expect(stale.advancing(moved)?.seq == 3, "an older chunk never moves the numbering back")
        #expect(EventLog.Chunk.empty.unapplied(after: at2).isEmpty)
        #expect(EventLog.Chunk.empty.advancing(at2) == at2, "no log there moves nothing")
    }

    /// The appender numbers every line under the lock: one past the last,
    /// the header's `next` for the first.
    @Test func appendsAreNumberedUnderTheLock() throws {
        let home = Home()
        for index in 0..<3 {
            #expect(EventLog.append(record(.tool, t0 + Int64(index), tool: "Read", seq: 99), at: home.log, nowMs: t0))
        }
        let chunk = try #require(EventLog.read(at: home.log, after: nil))
        let seqs = chunk.records.map(\.seq)
        #expect(seqs == [1, 2, 3], "a record's own seq is never written")
        EventLog.ensureExists(at: home.log, nowMs: t0)
        let header = try #require(chunk.header)
        let again = try #require(EventLog.read(at: home.log, after: nil))
        #expect(again.header == header, "ensureExists leaves a v11 log alone")
    }

    @Test func aCursorFromAnotherHeaderReadsTheWholeFileAgain() throws {
        let home = Home()
        EventLog.append(record(.working, t0), at: home.log, nowMs: t0)
        let first = try #require(EventLog.read(at: home.log, after: nil))
        let header = try #require(first.header)
        let stale = EventLog.Cursor(header: "# pulse-events v11 next=1 gen=gOLD", offset: first.end, gen: "gOLD", seq: 1)
        let again = try #require(EventLog.read(at: home.log, after: stale))
        #expect(again.records == first.records, "read whole")
        #expect(again.unapplied(after: stale).count == 1, "another log: every line is new")
        let past = EventLog.Cursor(header: first.headerLine, offset: first.end + 10_000, gen: header.gen, seq: 1)
        let shorter = try #require(EventLog.read(at: home.log, after: past))
        #expect(shorter.records == first.records, "a file shorter than the cursor was rewritten: read whole")
        #expect(shorter.unapplied(after: past).isEmpty, "and nothing it already applied is applied again")
    }

    /// A log that is not v11 — an older header, or none — is never read and
    /// never migrated: a read finds it empty, and the next writer (the
    /// launch's `ensureExists`, or an append) starts a fresh v11 log.
    @Test func aLogThatIsNotV10IsTreatedAsAbsentAndStartedOver() throws {
        let home = Home()
        let old = "# pulse-events v8 next=2 gen=g1 (seq)\n1\t\(t0)\tclaude\tpermission\tPermissionRequest\ts1\t\t/w\t\t\t\tBash\t\t\tBash: make\n"
        try Data(old.utf8).write(to: home.log)
        let unread = try #require(EventLog.read(at: home.log, after: nil))
        #expect(unread == EventLog.Chunk.empty)
        EventLog.ensureExists(at: home.log, nowMs: t0)
        let fresh = String(decoding: try Data(contentsOf: home.log), as: UTF8.self)
        #expect(fresh.hasPrefix(AttentionProtocol.headerPrefix), "\(fresh)")
        #expect(!fresh.contains("Bash: make"), "the old lines are gone, unread")

        let headerless = Home()
        try Data("claude\tturn\t\(t0)\t\ts1\t/w\t\t\t\t\n".utf8).write(to: headerless.log)
        #expect(EventLog.append(record(.working, t0 + 1), at: headerless.log, nowMs: t0 + 1))
        let chunk = try #require(EventLog.read(at: headerless.log, after: nil))
        #expect(chunk.headerLine.hasPrefix(AttentionProtocol.headerPrefix))
        let kinds = chunk.records.map(\.kind)
        #expect(kinds == [.working], "only the line appended after the start over")
        let seq = chunk.records.first?.seq
        #expect(seq == 1, "a new log numbers from 1")
    }

    /// A log started over while the app reads it is a new `gen`: its lines
    /// are applied from the first, though their numbers start again.
    @Test func aLogStartedOverIsAppliedWhole() throws {
        let home = Home()
        for index in 0..<3 { EventLog.append(record(.tool, t0 + Int64(index), tool: "Read"), at: home.log, nowMs: t0) }
        let first = try #require(EventLog.read(at: home.log, after: nil))
        let cursor = first.advancing(nil)
        try FileManager.default.removeItem(at: home.log)
        EventLog.append(record(.permission, t0 + 10, message: "Bash: make", tool: "Bash"), at: home.log, nowMs: t0 + 10)
        let next = try #require(EventLog.read(at: home.log, after: cursor))
        #expect(next.header?.gen != cursor?.gen)
        let fresh = next.unapplied(after: cursor).map(\.kind)
        #expect(fresh == [.permission])
    }

    /// One invalid byte (a hook cut off mid-character) never erases what
    /// is there: appends never rewrite, and reads are lossy.
    @Test func anInvalidByteDoesNotEraseOpenWaits() throws {
        let home = Home()
        var bytes = Data(AttentionProtocol.Header(next: 2, gen: "g1").line.utf8)
        bytes.append(Data((record(.permission, t0, message: "Bash: npm test", seq: 1).line + "\n").utf8))
        bytes.append(Data([0x63, 0x6f, 0xff, 0x0a]))
        try bytes.write(to: home.log)
        EventLog.append(record(.done, t0, session: "s2", agent: .codex), at: home.log, nowMs: t0)
        let chunk = try #require(EventLog.read(at: home.log, after: nil))
        let kinds = chunk.records.map(\.kind)
        #expect(kinds == [.permission, .done])
        let seqs = chunk.records.map(\.seq)
        #expect(seqs == [1, 2])
    }

    // MARK: - Rotation

    /// An append past the bound rotates: the bytes go unread to
    /// `events.1.tsv`, the live file starts again under the same `gen`, the
    /// numbers go on, and a whole read takes both files — every line, in
    /// order, none twice. A reader at its old cursor applies only what is new.
    @Test func anAppendPastTheBoundRotatesKeepingEveryNumber() throws {
        let home = Home()
        EventLog.append(record(.permission, t0, session: "keep-me", message: "Bash: make", tool: "Bash"), at: home.log, nowMs: t0)
        let before = try #require(EventLog.read(at: home.log, after: nil))
        let cursor = try #require(before.advancing(nil))
        var ms = t0 + 1
        let pad = String(repeating: "x", count: 180)
        while home.size < EventLog.maxBytes - 400 {
            EventLog.append(record(.tool, ms, session: "busy", message: pad, tool: "Read"), at: home.log, nowMs: ms)
            ms += 1
        }
        let count = try #require(EventLog.read(at: home.log, after: nil)).records.count
        EventLog.append(record(.tool, ms, session: "busy", message: pad, tool: "Read"), at: home.log, nowMs: ms)
        EventLog.append(record(.tool, ms + 1, session: "busy", message: pad, tool: "Read"), at: home.log, nowMs: ms + 1)
        #expect(home.size < 4 * 1024, "the live file started again")
        let rotated = EventLog.rotatedURL(for: home.log)
        #expect(rotated.lastPathComponent == "events.1.tsv")
        #expect(FileManager.default.fileExists(atPath: rotated.path))

        let after = try #require(EventLog.read(at: home.log, after: cursor))
        #expect(after.headerLine != before.headerLine, "a rotation: the old cursor reads whole")
        #expect(after.header?.gen == cursor.gen, "the same log")
        let seqs = after.records.map(\.seq)
        #expect(seqs == Array(1...Int64(count + 2)), "every line, in order, once")
        #expect(EventLog.keepsEveryLine(after.records))
        let unapplied = after.unapplied(after: cursor)
        #expect(unapplied.first?.seq == 2, "nothing applied is applied again")
        EventLog.append(record(.tool, ms + 2, session: "busy", message: pad, tool: "Read"), at: home.log, nowMs: ms + 2)
        let last = try #require(EventLog.read(at: home.log, after: nil)).records.last
        #expect(last?.seq == Int64(count + 3), "numbers continue after a rotation")
    }

    /// A rotated file of another log is never read as this one's.
    @Test func aRotatedFileOfAnotherLogIsNotRead() throws {
        let home = Home()
        let stale = AttentionProtocol.Header(next: 2, gen: "gOTHER").line
            + record(.permission, t0, session: "old", message: "Bash: rm", tool: "Bash", seq: 1).line + "\n"
        try Data(stale.utf8).write(to: EventLog.rotatedURL(for: home.log))
        EventLog.append(record(.working, t0 + 1), at: home.log, nowMs: t0 + 1)
        let chunk = try #require(EventLog.read(at: home.log, after: nil))
        let sessions = chunk.records.map(\.session)
        #expect(sessions == ["s1"])
    }

    /// A turn's last words keep their lines, and stay one line in the log:
    /// a break is `\\n` there, a backslash two.
    @Test func lastWordsKeepTheirLinesInOneLineOfTheLog() throws {
        let home = Home()
        let words = "Done: C:\\new\\tmp\n\n- a\n- b\nShall I push?"
        #expect(EventLog.append(record(.turn, t0, message: words), at: home.log, nowMs: t0))
        let text = try String(contentsOf: home.log, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2, "the header and the line")
        let read = try #require(EventLog.read(at: home.log, after: nil)).records
        #expect(read.map(\.message) == [words])
        #expect(TurnWords.unescape("a\\") == "a\\", "a cut escape is kept as it is")
        #expect(TurnWords.unescape("\\t") == "\\t")
    }

    /// The longest words a turn may keep, all of it escaped, still fit whole.
    @Test func theLongestWordsFitALine() throws {
        let home = Home()
        let words = TurnWords.clean(String(repeating: "\\ 行\n", count: 3_000))
        #expect(words.utf8.count <= TurnWords.maxBytes)
        #expect(EventLog.append(record(.turn, t0, message: words), at: home.log, nowMs: t0))
        #expect(try #require(EventLog.read(at: home.log, after: nil)).records.first?.message == words)
    }

    /// A line is at most `maxLineBytes`, however its message is built (a
    /// grapheme of a thousand combining marks counts as one character), so
    /// the appender always finds the last number in its tail.
    @Test func aLongLineIsCutAndTheNumberingHolds() throws {
        let home = Home()
        let zalgo = "a" + String(repeating: "\u{0301}", count: 20_000)
        #expect(EventLog.append(record(.working, t0, message: zalgo), at: home.log, nowMs: t0))
        #expect(EventLog.append(record(.tool, t0 + 1, tool: "Read"), at: home.log, nowMs: t0 + 1))
        let chunk = try #require(EventLog.read(at: home.log, after: nil))
        let seqs = chunk.records.map(\.seq)
        #expect(seqs == [1, 2])
        for record in chunk.records { #expect(record.line.utf8.count <= EventLog.maxLineBytes) }
    }

    // MARK: - Snapshot

    /// A snapshot is a cache of the replay, never a source: replaying a log
    /// whole, and restoring a snapshot taken partway then applying the rest,
    /// give the same book — for many generated logs (blocks, answers,
    /// subagents, turns, dismissals, titles, plans, ends).
    @Test(arguments: 0..<24)
    func aSnapshotThenTheRestIsTheWholeReplay(seed: Int) throws {
        var rng = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
        func next(_ bound: Int) -> Int {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((rng >> 33) % UInt64(bound))
        }
        let kinds: [AttentionKind] = [.start, .working, .tool, .tool, .tool, .status, .permission, .question,
                                      .turn, .failed, .idle, .done, .dismiss, .stopped, .title, .end, .ignored]
        let sessions = ["a", "b", "c"]
        let subs = ["", "", "", "sub1"]
        var lines: [AttentionRecord] = []
        var ms = t0
        for _ in 0..<(60 + next(60)) {
            ms += Int64(500 + next(40_000))
            let kind = kinds[next(kinds.count)]
            var meta = LineMeta()
            if next(6) == 0 { meta.plan = LineMeta.Plan(done: next(3), total: 3) }
            lines.append(AttentionRecord(
                agent: next(4) == 0 ? .pi : .claude, kind: kind, ms: ms,
                message: kind == .working ? "Do thing \(next(9))" : "Bash: make \(next(3))",
                session: sessions[next(sessions.count)], cwd: "/w", pid: 0,
                tool: kind == .tool || kind == .permission ? ["Bash", "Read", "Edit"][next(3)] : "",
                event: kind.rawValue, sub: subs[next(subs.count)], failed: next(8) == 0,
                meta: meta
            ))
        }
        lines = numbered(lines)
        let nowMs = ms + 1_000
        var whole = SessionBook()
        for line in lines { whole.apply(line, nowMs: nowMs) }

        let split = next(lines.count)
        var partial = SessionBook()
        for line in lines.prefix(split) { partial.apply(line, nowMs: nowMs) }
        let snapshot = BookSnapshot(gen: "g1", seq: Int64(split), book: partial, heard: [:], ignored: [:], whole: true)
        let data = try #require(snapshot.encoded())
        let home = Home()
        let url = home.url.appendingPathComponent(BookSnapshot.fileName)
        #expect(BookSnapshot.write(data, to: url))
        let restored = try #require(BookSnapshot.load(at: url))
        #expect(restored == snapshot, "a snapshot reads back as it was written")
        var resumed = restored.book
        let chunk = EventLog.Chunk(header: AttentionProtocol.Header(next: 1, gen: "g1"), records: lines, end: 0)
        for line in chunk.unapplied(after: restored.cursor) { resumed.apply(line, nowMs: nowMs) }
        #expect(resumed == whole)
    }

    /// A snapshot of another version, or one that does not decode, is
    /// ignored: the launch replays the log alone.
    @Test func aSnapshotThatDoesNotFitIsIgnored() throws {
        let home = Home()
        let url = home.url.appendingPathComponent(BookSnapshot.fileName)
        try Data("{\"version\": 999}".utf8).write(to: url)
        #expect(BookSnapshot.load(at: url) == nil)
        var snapshot = BookSnapshot(gen: "g1", seq: 3, book: SessionBook(), heard: [:], ignored: [:], whole: false)
        snapshot.version = BookSnapshot.currentVersion + 1
        try #require(snapshot.encoded()).write(to: url)
        #expect(BookSnapshot.load(at: url) == nil)
        #expect(BookSnapshot.load(at: home.url.appendingPathComponent("missing.json")) == nil)
    }
}

/// The stop grace is a function of the two lines, not of when the file is read.
@Suite("Stop grace")
struct StopGraceTests {
    let now: Int64 = 1_800_000_000_000
    static let minute: Int64 = 60_000

    @Test func theStopGraceDoesNotDependOnWhenTheFileIsRead() {
        let raise = now - 10 * Self.minute
        let text = AttentionBookTests.tsv([
            ["claude", "permission", "\(raise)", "Bash: npm test", "s1", "/p"],
            ["claude", "turn", "\(raise + 1_000)", "", "s1", ""],
        ])
        func read(at nowMs: Int64) -> String {
            var book = SessionBook()
            for line in text.split(whereSeparator: \.isNewline) {
                if let record = AttentionRecord(line: line) { book.apply(record, nowMs: nowMs) }
            }
            return HookFeed.word(book.sessions[SessionKey(.claude, "s1")]?.state)
        }
        #expect(read(at: raise + 2_000) == "blocked:permission")
        #expect(read(at: now) == read(at: raise + 2_000), "re-reading ten minutes later flipped the verdict")
    }
}

/// Codex is wired by its hooks.json alone.
@Suite("Codex hooks detection")
struct CodexHooksDetectionTests {
    // MARK: - Codex hooks.json counts as installed

    @Test func codexHooksJSONAloneCountsAsInstalled() {
        let hooks = #"{"hooks":{"Stop":[{"hooks":[{"command":"/x/pulse-hook codex Stop"}]}]}}"#
        #expect(HooksInstaller.installedEvents(.codex, text: hooks) == ["Stop"])
        #expect(HooksInstaller.installedEvents(.codex, text: "{}") == [])
    }
}

/// `pulse-hook --ping` (Settings' "Test connection"): the receiver answers
/// in its folder and writes no event line — it is not an agent speaking.
@Suite("Hook ping")
struct HookPingTests {
    @Test func aPingIsAnsweredBesideTheLogAndWritesNoLine() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-ping-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent(EventLog.fileName)
        let status = PulseHookReceiver.run(arguments: ["PulseBar", "--hook", HookPing.argument], logURL: log, nowMs: 1_800_000_000_123)
        #expect(status == 0)
        #expect(HookPing.answeredMs(in: dir) == 1_800_000_000_123)
        #expect(!FileManager.default.fileExists(atPath: log.path), "no event line")
    }
}
