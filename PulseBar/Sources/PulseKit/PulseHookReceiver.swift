import Foundation

/// Native receiver for every supported agent's hook, plugin or extension
/// (`pulse-hook` / `PulseBar --hook`).
///
/// `pulse-hook <agent> <event>` with the vendor's JSON payload on stdin (or,
/// for the two modules, as the last argument). Each agent's adapter
/// (`Agents/`) maps its own event names and payload onto a `HookAction`;
/// nothing else is read — not the protocol's kind words, not plain text.
/// Every event it hears is one v10 line in the event log (`EventLog` — the
/// only file it writes), and it exits 0 at once. An event it does not turn
/// into state — one Pulse does not install, a payload that is not a JSON
/// object, a blocked event from an agent whose hooks cannot report one
/// (`waiting: .none`, no fake Waiting) — is an `ignored` line that says why.
/// Nothing is ever held: the vendor's own prompt is always in charge.
package enum PulseHookReceiver {
    /// Why a heard event became an `ignored` line — its `message`.
    package enum Ignored: String, Sendable {
        /// The installed command named no event.
        case noEvent = "no event named"
        /// An event Pulse does not install for this agent.
        case notInstalled = "not an installed event"
        /// The payload is not a JSON object: cut off at `stdinLimit`, a
        /// writer that died mid-write, plain text.
        case unparsable = "payload is not a JSON object"
        /// A blocked event from an agent whose hooks cannot report a wait.
        case cannotWait = "blocked event from an agent that does not report waits"
        /// Activity or a prompt that names no session: no row to belong to.
        case noSession = "no session"
        /// A known event that says nothing Pulse shows.
        case silent = "says nothing Pulse shows"
        /// A prompt the vendor shows that does not block the agent (Pi's
        /// `custom` view): not a wait.
        case notABlock = "a prompt that does not block"
        /// A request nobody can be shown — the run has no prompt (Claude's
        /// `-p` without a permission host, its `dontAsk` mode): the vendor
        /// denies it itself. Not a wait.
        case noPrompt = "no prompt can be shown"
        /// A notice that may be about another session than the one whose
        /// hook heard it (Claude's `agent_needs_input`, raised in the agent
        /// view's terminal for a background session): not this one's wait.
        case otherSession = "may be about another session"
        /// Another tool ran this agent's hook as its own, with its own
        /// payload (Cursor and VS Code run Claude's settings hooks): not
        /// this agent speaking — no row of this agent's.
        case otherHost = "another host ran Claude's hook"
    }

    /// Always returns 0 — vendor hooks must never be broken by Pulse.
    ///
    /// `logURL` nil writes the real event log; a test passes a temporary one
    /// (never a global override — suites run in parallel). `locate` finds
    /// the agent's pid and the landing handles; tests pass a fixed answer,
    /// and `front` whether the prompt's window is frontmost — an AppKit
    /// question, so the app passes it (`PromptVisibility.promptIsFrontmost`);
    /// unknown otherwise. `parent` is the hook's own parent pid
    /// (`getppid()`): a pid the adapter's module claims is taken only when
    /// it is this one (`claimedPID`).
    @discardableResult
    package static func run(
        arguments: [String],
        stdin: String = "",
        environment: [String: String] = ProcessInfo.processInfo.environment,
        logURL: URL? = nil,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        locate: (AgentID, [String: String]) -> (pid: Int32, landing: String) = HookLanding.current,
        front: () -> Bool? = { nil },
        parent: Int32 = getppid(),
        argumentsOf: (AgentID, Int32) -> [String]? = HookLanding.agentArguments,
        branchOf: (String) -> String = GitBranch.resolve,
        decisionSocket: String? = nil,
        emitStdout: (String) -> Void = { text in
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
        }
    ) -> Int32 {
        let args = Array(arguments.drop(while: { $0 != "--hook" }).dropFirst())
        // Settings' "Test connection": the launcher found this Pulse and it
        // can write in its folder. No event line — it is not an agent
        // speaking.
        if args.first == HookPing.argument {
            return HookPing.answer(nowMs: nowMs, at: logURL.map { $0.deletingLastPathComponent() }) ? 0 : 1
        }
        let agentRaw = (args.first ?? "claude").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Not one of the roster — or another tool running this agent's hooks
        // as its own: there is no agent to write a line for.
        guard let agent = attributedAgent(agentRaw, environment: environment) else {
            DebugLog.write("attention reject agent=\(agentRaw)")
            return 0
        }
        let event = args.count > 1 && !args[1].hasPrefix("{") ? args[1] : ""
        var written: AttentionRecord
        var claimed: Int32 = 0
        var parsedPayload: [String: Any]?
        if var payload = parsePayload(stdin: stdin, trailingArg: args.count > 1 ? args.last : nil) {
            if let msg = payload["msg"] as? [String: Any], payload["type"] == nil {
                payload.merge(msg) { current, _ in current }
            }
            parsedPayload = payload
            written = record(agent: agent, event: event, payload: payload, nowMs: nowMs)
            claimed = claimedPID(agent: agent, payload: payload, parent: parent)
        } else {
            // Its raw text would become a ghost wait whose ask is broken
            // JSON: it is heard, and said to be unreadable — nothing else.
            written = ignored(.unparsable, agent: agent, event: event, context: HookContext(payload: [:]), nowMs: nowMs)
        }
        let located = locate(agent, environment)
        let pid = claimed > 1 ? claimed : located.pid
        // A run nobody sits at (`AgentProcessRule.cannotPrompt`, read from
        // the agent process's own argv: `claude -p`, `codex exec`, a script
        // or another agent's tool call): every line is heard and none is a
        // row — the vendor denies its blocks itself, and a scripted run is
        // not a conversation of the person's.
        if written.kind != .ignored, pid > 1, !agent.spec.process.promptlessFlags.isEmpty,
           let argv = argumentsOf(agent, pid), agent.spec.process.cannotPrompt(argv: argv) {
            written = AttentionRecord(
                agent: agent, kind: .ignored, ms: nowMs, message: Ignored.noPrompt.rawValue,
                session: written.session, cwd: written.cwd, event: written.event
            )
        }
        // Was the prompt's own window in front as this was raised? A turn
        // the user watched finish is not owed to them, and a blocked prompt
        // already on screen needs no banner.
        if written.kind.isOpen { written.front = front() }
        // Read the Git branch on session start, user prompt, turn end, or block
        // (zero subprocesses: `.git/HEAD` only) so parallel worktrees and
        // mid-session checkouts stay fresh.
        if written.meta.branch.isEmpty,
           !written.cwd.isEmpty,
           written.kind == .start || written.kind == .working || written.kind == .turn || written.kind == .failed || written.kind.isBlocking {
            let branch = branchOf(written.cwd)
            if !branch.isEmpty {
                written.meta.branch = LineMeta.clean(ContentSanitizer.redact(branch), limit: LineMeta.branchLimit)
            }
        }
        written.pid = pid > 1 ? pid : 0
        written.landing = cleanField(located.landing, limit: 240)
        EventLog.append(written, at: logURL, nowMs: nowMs)
        if let decisionSocket {
            if written.kind.isBlocking,
               let payload = parsedPayload,
               let contract = agent.spec.decision,
               !contract.outOfBand,
               contract.canDecide(event, payload) {
                let assessed = DecisionSafety.assess(payload: payload, fallbackAsk: written.message)
                let req = DecisionRequest(
                    agent: agent,
                    session: written.session,
                    cwd: written.cwd,
                    pid: written.pid,
                    hookPID: getpid(),
                    tool: written.tool,
                    ask: written.message,
                    fullText: assessed.fullText,
                    dangerous: assessed.dangerous,
                    quickAllow: assessed.quickAllow,
                    canBannerAllow: assessed.canBannerAllow,
                    createdAtMs: nowMs,
                    timeoutSeconds: contract.timeoutSeconds
                )
                let verdict = PulseSocketClient.requestDecision(req, socketPath: decisionSocket)
                if let reply = contract.formatReply(verdict) {
                    emitStdout(reply)
                }
            } else {
                PulseSocketClient.ping(socketPath: decisionSocket)
            }
        }
        return 0
    }

    /// Out-of-band decision channel (`pulse-hook --decide <agent> <event> [payload]`),
    /// used by async plugin hosts (OpenCode) whose event bus already reported the
    /// observation separately. Never writes an extra log line; prints the vendor
    /// JSON verdict to stdout only when the user explicitly clicks Allow/Deny.
    @discardableResult
    package static func runDecide(
        arguments: [String],
        stdin: String = "",
        environment: [String: String] = ProcessInfo.processInfo.environment,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        locate: (AgentID, [String: String]) -> (pid: Int32, landing: String) = HookLanding.current,
        socketPath: String = PulseSocket.path(),
        emitStdout: (String) -> Void = { text in
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
        }
    ) -> Int32 {
        let args = Array(arguments.drop(while: { $0 != "--decide" }).dropFirst())
        let agentRaw = (args.first ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let agent = attributedAgent(agentRaw, environment: environment),
              let contract = agent.spec.decision else {
            return 0
        }
        let event = args.count > 1 && !args[1].hasPrefix("{") ? args[1] : ""
        guard let payload = parsePayload(stdin: stdin, trailingArg: args.count > 1 ? args.last : nil),
              contract.canDecide(event, payload) else {
            return 0
        }
        let rec = record(agent: agent, event: event, payload: payload, nowMs: nowMs)
        let located = locate(agent, environment)
        let assessed = DecisionSafety.assess(payload: payload, fallbackAsk: rec.message)
        let req = DecisionRequest(
            agent: agent,
            session: rec.session,
            cwd: rec.cwd,
            pid: located.pid > 1 ? located.pid : 0,
            hookPID: getpid(),
            tool: rec.tool,
            ask: rec.message,
            fullText: assessed.fullText,
            dangerous: assessed.dangerous,
            quickAllow: assessed.quickAllow,
            canBannerAllow: assessed.canBannerAllow,
            createdAtMs: nowMs,
            timeoutSeconds: contract.timeoutSeconds
        )
        let verdict = PulseSocketClient.requestDecision(req, socketPath: socketPath)
        if let reply = contract.formatReply(verdict) {
            emitStdout(reply)
        }
        return 0
    }

    /// The pid an adapter's own module says the agent runs as (Pi's
    /// extension sends `process.pid`) — taken only for an adapter whose
    /// module spawns the hook directly (`AgentSpec.reportsOwnPID`), and only
    /// when it is the hook's own parent: a payload cannot name another
    /// process. 0 otherwise. Pure.
    package static func claimedPID(agent: AgentID, payload: [String: Any], parent: Int32) -> Int32 {
        guard agent.spec.reportsOwnPID, parent > 1 else { return 0 }
        let claimed: Int32
        if let number = payload["pid"] as? Int, let value = Int32(exactly: number) {
            claimed = value
        } else if let text = payload["pid"] as? String, let value = Int32(text) {
            claimed = value
        } else {
            return 0
        }
        return claimed == parent ? claimed : 0
    }

    /// The v10 line one vendor event becomes, before the hook's own facts
    /// (front, pid, landing) and its `seq` are added — a state, or an
    /// `ignored` line saying why not. Pure.
    package static func record(agent: AgentID, event rawEvent: String, payload: [String: Any], nowMs: Int64) -> AttentionRecord {
        let context = HookContext(payload: payload, sessionKeys: agent.spec.sessionKeys)
        let event = rawEvent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reading = interpret(agent: agent, event: event, payload: payload) else {
            return ignored(event.isEmpty ? .noEvent : .notInstalled, agent: agent, event: event, context: context, nowMs: nowMs)
        }
        // No fake Waiting: an agent whose hooks cannot say it is blocked is
        // never shown blocked.
        if case .blocked = reading.action, agent.waitingSource == .none {
            return ignored(.cannotWait, agent: agent, event: event, context: context, nowMs: nowMs)
        }
        // Adapters whose runtime always issues a session id (e.g. Pi) drop
        // session-less events instead of creating folder-keyed ghost rows.
        if agent.spec.requiresSessionID, context.session.isEmpty {
            switch reading.action {
            case .ignore, .skip: break
            default:
                return ignored(.noSession, agent: agent, event: event, context: context, nowMs: nowMs)
            }
        }
        // The adapter's own name for the tool (Cursor's shell, an MCP
        // server's tool), else the payload's.
        let tool = toolLabel(reading.tool ?? string(payload, keys: ["tool_name", "toolName"]))
        let kind: AttentionKind
        var message = ""
        var toolColumn = ""
        var failed = false
        var tookMs: Int64 = 0
        /// The adapter's raw name for the tool — what its category is read
        /// from (`AgentSpec.category(ofTool:)`).
        let rawTool = reading.tool ?? string(payload, keys: ["tool_name", "toolName"])
        /// The tool's target, as a step says it: the adapter's own reading
        /// when it has one, else `Tool: target` without the tool.
        func target() -> String {
            if let target = reading.target { return target }
            let descriptor = toolDescriptor(from: payload)
            guard !tool.isEmpty, descriptor.hasPrefix(tool + ": ") else { return "" }
            return String(descriptor.dropFirst(tool.count + 2))
        }
        switch reading.action {
        case .ignore:
            return ignored(.silent, agent: agent, event: event, context: context, nowMs: nowMs)
        case .skip(let reason):
            return ignored(reason, agent: agent, event: event, context: context, nowMs: nowMs)
        case .activity:
            // A tool with no session cannot be matched to anything, and
            // would make a row of its own.
            guard !context.session.isEmpty else {
                return ignored(.noSession, agent: agent, event: event, context: context, nowMs: nowMs)
            }
            kind = .tool
            toolColumn = tool
            // A reply that names no tool (Cursor's `afterAgentResponse`):
            // its words are the turn's last words so far.
            message = tool.isEmpty && !reading.words.isEmpty ? condenseOneLine(reading.words, limit: 200) : target()
            failed = reading.failed
            tookMs = max(0, reading.tookMs)
        case .status:
            guard !context.session.isEmpty else {
                return ignored(.noSession, agent: agent, event: event, context: context, nowMs: nowMs)
            }
            kind = .status
            if reading.note.isEmpty {
                // A tool that has started (Pi's `tool_execution_start`):
                // what runs now. Never a step and never an answer.
                toolColumn = tool
                message = target()
            } else {
                // The adapter's own words (a compaction, an auto-mode
                // denial): no tool runs.
                message = reading.note
            }
        case .title:
            guard !context.session.isEmpty else {
                return ignored(.noSession, agent: agent, event: event, context: context, nowMs: nowMs)
            }
            kind = .title
            // The vendor's name for the session; empty: the name was cleared.
            message = condenseOneLine(reading.name ?? string(payload, keys: ["session_name"]), limit: 200)
        case .stopped:
            kind = .stopped
        case .prompt:
            // Session-scoped only: an agent-wide clear from one terminal
            // must not clear another's.
            guard !context.session.isEmpty else {
                return ignored(.noSession, agent: agent, event: event, context: context, nowMs: nowMs)
            }
            kind = .working
            // What the person typed: the session's title and latest prompt.
            message = TitleHeuristics.promptTitle(string(payload, keys: ["prompt"]), limit: 200)
        case .start:
            kind = .start
            // A session the vendor has already named (a resume), or the
            // prompt a one-shot run was started with (Copilot's
            // `initialPrompt`).
            message = condenseOneLine(reading.name ?? string(payload, keys: ["session_name"]), limit: 200)
        case .blocked(let blocked):
            kind = blocked.isBlocking ? blocked : .waiting
            message = reading.ask.isEmpty ? genericMessage(from: payload, blocked: true) : reading.ask
            toolColumn = tool
        case .turn:
            kind = .turn
            message = genericMessage(from: payload)
        case .failedTurn:
            kind = .failed
            message = errorMessage(from: payload)
        case .idle:
            kind = .idle
        case .resolved:
            kind = .done
        case .end:
            kind = .end
        }
        // A line that names a tool says what kind of step it is, as the
        // adapter names its tools; any other line has no category.
        var category: StepCategory?
        if kind == .tool || kind == .status, !toolColumn.isEmpty {
            category = reading.cat ?? agent.spec.category(ofTool: rawTool)
        }
        return AttentionRecord(
            agent: agent,
            kind: kind,
            ms: nowMs,
            message: cleanField(message, limit: 200),
            session: cleanField(context.session, limit: 80),
            cwd: cleanField(context.cwd, limit: 240),
            tool: toolColumn,
            event: cleanField(event, limit: 64),
            sub: cleanField(reading.sub, limit: 80),
            failed: failed,
            tookMs: tookMs,
            category: category,
            meta: cleanMeta(reading.meta)
        )
    }

    /// The facts an adapter read, as a line may carry them: every text
    /// redacted, one line, bounded (`LineMeta.field` bounds and escapes
    /// again as it writes). Pure.
    package static func cleanMeta(_ meta: LineMeta) -> LineMeta {
        var clean = meta
        clean.planNow = LineMeta.firstLine(meta.planNow, limit: LineMeta.planNowLimit)
        clean.err = LineMeta.firstLine(meta.err, limit: LineMeta.errLimit)
        clean.src = LineMeta.token(meta.src)
        clean.why = LineMeta.token(meta.why)
        clean.agentType = cleanField(meta.agentType, limit: LineMeta.tokenLimit)
        clean.files = meta.files.prefix(LineMeta.maxFiles)
            .map { cleanField($0, limit: LineMeta.fileLimit) }
            .filter { !$0.isEmpty }
        clean.name = LineMeta.firstLine(meta.name, limit: LineMeta.nameLimit)
        clean.branch = cleanField(meta.branch, limit: LineMeta.branchLimit)
        return clean
    }

    /// An `ignored` line: who, which event, where — and why, never the
    /// payload's words.
    package static func ignored(
        _ reason: Ignored, agent: AgentID, event: String, context: HookContext, nowMs: Int64
    ) -> AttentionRecord {
        AttentionRecord(
            agent: agent,
            kind: .ignored,
            ms: nowMs,
            message: reason.rawValue,
            session: cleanField(context.session, limit: 80),
            cwd: cleanField(context.cwd, limit: 240),
            event: cleanField(event, limit: 64)
        )
    }

    // MARK: - Reading

    /// One agent's event — the argument the installed command carries —
    /// read by its own adapter (`AgentSpec.reading`); nil for an event Pulse
    /// does not install (or none at all): it writes nothing.
    package static func interpret(agent: AgentID, event: String, payload: [String: Any]) -> HookReading? {
        agent.spec.reading(event.trimmingCharacters(in: .whitespacesAndNewlines), payload: payload)
    }

    // MARK: - stdin

    /// Whether the payload already came in argv (the OpenCode plugin and the
    /// Pi extension pass their JSON as the last argument) — then stdin is not
    /// read at all.
    package static func payloadInArguments(_ arguments: [String]) -> Bool {
        arguments.drop(while: { $0 != "--hook" }).dropFirst().dropFirst().contains {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("{")
        }
    }

    /// The most a hook payload may be; anything past it is not read.
    package static let stdinLimit = 1 << 20

    /// Vendors pipe JSON on stdin, but a caller that leaves stdin open (a
    /// terminal, a wrapper that never closes the pipe) must not keep the hook
    /// — and the agent waiting on it — alive. Read on a background thread,
    /// wait at most `timeout`, keep at most `limit` bytes; whatever arrived
    /// by then is the payload. The reader thread is abandoned on a timeout:
    /// the process exits right after.
    package static func readStdin(timeout: TimeInterval = 1, limit: Int = stdinLimit) -> String {
        let box = Guarded(Data())
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let got = buffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
                if got < 0, errno == EINTR { continue }
                if got <= 0 { break }
                let full = box.withValue { (data: inout Data) -> Bool in
                    data.append(contentsOf: buffer[0..<got])
                    if data.count > limit { data = data.prefix(limit) }
                    return data.count >= limit
                }
                if full { break }
            }
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + timeout)
        // Lossy: one invalid byte never loses the whole payload.
        return String(decoding: box.snapshot, as: UTF8.self)
    }

    // MARK: - Attribution

    /// The agent an invocation speaks for, or nil when it is none of the
    /// supported roster — or another tool running this agent's hooks as its
    /// own (`AgentSpec.foreignCallers`: Grok Build marks its calls to
    /// Claude's hooks), whose events must never land on this agent's row.
    package static func attributedAgent(_ raw: String, environment: [String: String]) -> AgentID? {
        guard let agent = Agents.agent(named: raw) else { return nil }
        if agent.spec.foreignCallers.contains(where: { !(environment[$0] ?? "").isEmpty }) {
            return nil
        }
        return agent
    }

    // MARK: - Parse

    /// The payload on stdin, else the one in the last argument, else none
    /// (`[:]` — an event that carries no payload). Nil when what arrived is
    /// not a JSON object — cut off at `stdinLimit`, broken, or plain text:
    /// it writes nothing.
    package static func parsePayload(stdin: String, trailingArg: String?) -> [String: Any]? {
        let trimmed = stdin.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return object(trimmed) ?? salvaged(trimmed) }
        if let trailingArg, trailingArg.trimmingCharacters(in: .whitespaces).hasPrefix("{") {
            return object(trailingArg)
        }
        return [:]
    }

    /// The fields that place a line, read from the head of a payload cut at
    /// `stdinLimit` (a tool's whole result can be megabytes): its session,
    /// folder, event, tool and subagent — the vendors write them first.
    /// Nothing else is read: no ask, no target, no words. Nil when the text
    /// was not cut, or names no session.
    package static func salvaged(_ text: String) -> [String: Any]? {
        guard text.hasPrefix("{"), text.utf8.count >= stdinLimit - 16 else { return nil }
        let head = String(text.prefix(64 * 1024))
        var out: [String: Any] = [:]
        let keys = HookContext.sessionKeys + ["rootConversationId", "calling_session_id", "cwd",
                    "hook_event_name", "hookEventName", "tool_name", "toolName", "agent_id", "agentId"]
        for key in keys {
            let pattern = "\"" + NSRegularExpression.escapedPattern(for: key) + #""\s*:\s*"((?:[^"\\]|\\.){0,512})""#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
                  let range = Range(match.range(at: 1), in: head)
            else { continue }
            out[key] = String(head[range])
        }
        guard (HookContext.sessionKeys + ["rootConversationId"]).contains(where: { (out[$0] as? String)?.isEmpty == false }) else { return nil }
        return out
    }

    private static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// What a turn or a block says, when its adapter found no specific ask.
    /// A block never takes `reason`: it is an event's why (Pi's
    /// `ui_prompt`, a shutdown's `exit`), not what is asked.
    package static func genericMessage(from payload: [String: Any], blocked: Bool = false) -> String {
        let keys = ["last_assistant_message", "message", "body"]
            + (blocked ? [] : ["reason"]) + ["title"]
        for key in keys {
            if let value = payload[key] as? String {
                let folded = condenseOneLine(value, limit: 200)
                if !folded.isEmpty { return folded }
            }
        }
        return toolDescriptor(from: payload)
    }

    /// What a failed turn said went wrong: Claude StopFailure's rendered
    /// error (`last_assistant_message`, else `error_details`, else its
    /// `error` type), Copilot's `error.message`, the OpenCode plugin's
    /// `error` — the hook's own words only.
    package static func errorMessage(from payload: [String: Any]) -> String {
        var text = string(payload, keys: ["last_assistant_message", "error_details", "error", "message"])
        if text.isEmpty, let error = payload["error"] as? [String: Any] {
            text = string(error, keys: ["message", "name"])
            if text.isEmpty, let data = error["data"] as? [String: Any] { text = string(data, keys: ["message"]) }
        }
        return condenseOneLine(text, limit: 200)
    }

    /// What is actually being asked, when the vendor sends no prose.
    ///
    /// Claude's `PermissionRequest` payload has **no** `message` field — the
    /// ask *is* the tool call (`tool_name` + `tool_input`). Field priority
    /// mirrors the vendor's own permission label (`command` → `file_path` →
    /// `url`). Copilot sends `toolArgs` as a JSON string; it is read as the
    /// object it encodes. Everything here still passes through `cleanField`,
    /// which redacts credentials and bounds the field.
    package static func toolDescriptor(from payload: [String: Any]) -> String {
        let tool = toolLabel(string(payload, keys: ["tool_name", "toolName"]))
        guard !tool.isEmpty else { return "" }
        guard let input = toolInput(payload) else { return tool }
        for key in ["command", "file_path", "url", "path", "notebook_path", "pattern", "query"] {
            guard let raw = input[key] as? String else { continue }
            let target = condenseOneLine(raw)
            guard !target.isEmpty else { continue }
            return "\(tool): \(target)"
        }
        return tool
    }

    /// The tool column's name for a vendor's tool, at most 64 characters:
    /// an MCP tool (`mcp__<server>__<tool>`, Claude's and Codex's spelling)
    /// is "server · tool", the server shortened first so the tool's own
    /// name survives the bound; any other name as it is, bounded. Pure.
    package static func toolLabel(_ raw: String) -> String {
        let limit = 64
        let parts = raw.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return cleanField(raw, limit: limit) }
        let server = cleanField(parts[1], limit: limit)
        let name = cleanField(parts.dropFirst(2).joined(separator: "__"), limit: limit)
        guard !server.isEmpty, !name.isEmpty else { return cleanField(raw, limit: limit) }
        let joiner = " · "
        let room = limit - joiner.count - name.count
        guard room >= 2 else { return name }
        let shown = server.count > room ? String(server.prefix(room - 1)) + "…" : server
        return shown + joiner + name
    }

    /// A tool call's arguments: `tool_input` / `toolArgs` as an object, or
    /// `toolArgs` as a JSON string holding one (Copilot).
    package static func toolInput(_ payload: [String: Any]) -> [String: Any]? {
        if let input = payload["tool_input"] as? [String: Any] { return input }
        if let input = payload["toolArgs"] as? [String: Any] { return input }
        guard let raw = payload["toolArgs"] as? String,
              raw.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
              let data = raw.data(using: .utf8)
        else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// A banner, a tray row and a TSV field are all single-line: fold every
    /// run of whitespace and bound the result before it ever reaches them.
    /// Credentials are redacted from the whole value first: a cut made
    /// before redaction could leave a token's head too short to match.
    package static func condenseOneLine(_ raw: String, limit: Int = 140) -> String {
        let folded = ContentSanitizer.redact(raw).split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard folded.count > limit else { return folded }
        return String(folded.prefix(limit - 1)) + "…"
    }

    package static func string(_ payload: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let value = payload[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    /// One field of a v10 line: credentials redacted, every tab and line
    /// break — `\n`, `\r`, VT, FF, NEL, U+2028, U+2029 — a space
    /// (`AttentionProtocol.flatten`), bounded.
    package static func cleanField(_ value: String, limit: Int) -> String {
        let flat = AttentionProtocol.flatten(ContentSanitizer.redact(value))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(limit))
    }
}

/// The identity fields every vendor's payload spells its own way.
package struct HookContext: Equatable {
    package var session: String
    package var cwd: String
    /// The vendor's transcript path, when its payload names one — used only
    /// to name a session that has no id; never written, never read.
    package var transcript: String

    /// The keys that name a session, in the order they are trusted —
    /// unless an adapter orders them its own way (`AgentSpec.sessionKeys`).
    package static let sessionKeys = [
        "session_id", "sessionId", "sessionID", "thread_id", "threadId",
        "conversation_id", "conversationId",
    ]

    /// The keys that list a session's workspace roots, read when the
    /// payload gives no working directory.
    package static let workspaceRootKeys = ["workspace_roots", "workspacePaths"]

    package init(payload: [String: Any], sessionKeys: [String] = HookContext.sessionKeys) {
        session = String(PulseHookReceiver.string(payload, keys: sessionKeys).prefix(80))
        transcript = PulseHookReceiver.string(payload, keys: [
            "transcript_path", "transcriptPath", "session_file", "sessionFile", "rollout_path",
        ])
        var dir = PulseHookReceiver.string(payload, keys: ["cwd", "directory", "workdir", "working_directory", "workspace_root"])
        // No working directory (or an empty one): the first workspace root
        // the payload lists.
        for key in HookContext.workspaceRootKeys where dir.isEmpty {
            if let roots = payload[key] as? [Any], let first = roots.compactMap({ $0 as? String }).first {
                dir = first
            }
        }
        cwd = dir.hasPrefix("/") ? String(dir.prefix(240)) : ""
        // A session named only by its transcript file (a vendor that sends
        // no id): the file's own name. The file itself is never read.
        if session.isEmpty, !transcript.isEmpty {
            var name = URL(fileURLWithPath: transcript).lastPathComponent
            if name.hasSuffix(".jsonl") { name = String(name.dropLast(".jsonl".count)) }
            session = String(name.prefix(80))
        }
    }
}


/// The launcher's round trip, for Settings' "Test connection": the app runs
/// the installed `pulse-hook --ping`; the launcher finds a Pulse and runs
/// it with `--hook --ping`; that Pulse writes the time to `hook-ping` beside
/// the event log. The app then reads the file: a time at or after the click
/// proves the whole path a hook takes — launcher, runner, folder — without
/// writing an event line or pretending to be an agent.
package enum HookPing {
    package static let argument = "--ping"
    package static let fileName = "hook-ping"

    package static func url(in directory: URL? = nil) -> URL {
        (directory ?? EventLog.directory).appendingPathComponent(fileName)
    }

    /// The receiver's side: write `nowMs`.
    package static func answer(nowMs: Int64, at directory: URL? = nil) -> Bool {
        PrivateFile.write(Data(String(nowMs).utf8), to: url(in: directory))
    }

    /// The app's side: the time the last ping was answered; nil none.
    package static func answeredMs(in directory: URL? = nil) -> Int64? {
        guard let data = SafeRead.regularFile(atPath: url(in: directory).path, limit: 64) else { return nil }
        return Int64(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// What a test found.
    package enum Result: Equatable, Sendable {
        case running
        /// The launcher reached a Pulse that wrote its answer.
        case ok(atMs: Int64)
        /// There is no launcher (nothing installed yet).
        case noLauncher
        /// The launcher ran and no Pulse answered: it found none.
        case noAnswer
    }
}
