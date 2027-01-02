import Darwin
import Foundation

/// Single native hook ingestion entry point (`pulse-hook`).
/// Reads JSON payload strictly from stdin (never `argv`, so secrets never touch process tables),
/// writes atomically to SQLite WAL, and fires a non-blocking SOCK_DGRAM ping (<5ms total).
package enum HookReceiver {
    package static let maxStdinBytes = 2 * 1024 * 1024 // 2 MiB

    /// Reads stdin non-blockingly with a tight deadline so an open pipe never stalls an agent.
    /// Drains any excess bytes past `maxBytes` so callers writing >2 MiB never hit SIGPIPE.
    package static func readStdin(timeoutSeconds: Double = 1.0, maxBytes: Int = maxStdinBytes) -> String {
        let fd = STDIN_FILENO
        guard isatty(fd) == 0 else { return "" }

        let oldFlags = Darwin.fcntl(fd, F_GETFL)
        if oldFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, oldFlags | O_NONBLOCK)
        }
        defer {
            if oldFlags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, oldFlags) }
        }

        let deadline = Date().timeIntervalSinceReferenceDate + timeoutSeconds
        var collected = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        var overflowDrained = 0
        let maxDrainBytes = 8 * 1024 * 1024

        while true {
            let remaining = deadline - Date().timeIntervalSinceReferenceDate
            if remaining <= 0 { break }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let waitMs = Int32(max(1, min(1000, Int(remaining * 1000))))
            let ready = Darwin.poll(&pfd, 1, waitMs)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { break }

            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                if collected.count < maxBytes {
                    let keep = min(n, maxBytes - collected.count)
                    collected.append(contentsOf: buf[0..<keep])
                } else {
                    overflowDrained += n
                    if overflowDrained >= maxDrainBytes { break }
                }
            } else if n == 0 {
                break // EOF
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                continue
            } else {
                break
            }
        }
        return String(decoding: collected, as: UTF8.self)
    }

    /// Executes `pulse-hook` CLI arguments. Always returns exit code 0 for hook events so agents never block.
    package static func run(
        arguments: [String],
        stdin: String,
        directory: URL = SQLiteStore.defaultDirectory(),
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int32 {
        // Hooks installed by 49.x still carry the approval flags until they are refreshed: accepted, ignored.
        let args = Array(arguments.dropFirst().filter {
            $0 != "--hook" && $0 != "--sync-decision" && !$0.hasPrefix("--decision-timeout=")
        })

        if args.contains("--ping") {
            return runPing(directory: directory, nowMs: nowMs)
        }
        if args.contains("--status") || args.first == "status" {
            let output = StatusCLI.render(arguments: args, directory: directory, nowMs: nowMs)
            if !output.isEmpty {
                try? FileHandle.standardOutput.write(contentsOf: Data((output + "\n").utf8))
            }
            return 0
        }
        if args.first == "doctor" || args.contains("--doctor") {
            let output = StatusCLI.renderDoctor(directory: directory, nowMs: nowMs)
            try? FileHandle.standardOutput.write(contentsOf: Data((output + "\n").utf8))
            return 0
        }
        if args.first == "diff" || args.contains("--diff") {
            let query = args.dropFirst().first { !$0.hasPrefix("-") }
            let output = StatusCLI.renderDiff(query: query, directory: directory, nowMs: nowMs)
            if !output.isEmpty {
                try? FileHandle.standardOutput.write(contentsOf: Data((output + "\n").utf8))
            }
            return 0
        }

        guard args.count >= 2, let agent = AgentID.parse(args[0]) else {
            return 0 // Never pollute an agent's diagnostics on empty/unknown invocations.
        }
        let eventName = args[1]

        guard let store = try? SQLiteStore(directory: directory) else {
            return 0
        }

        let event = buildEvent(
            agent: agent,
            eventName: eventName,
            stdin: stdin,
            nowMs: nowMs,
            environment: environment,
            readsTranscripts: PulseSettings.load(from: directory).transcriptEnrichment
        )
        // Qwen says "done" and "idle" at once, each through a program of its own: what was done is written first.
        if agent == .qwen, event.kind == .stopped { usleep(300_000) }
        _ = try? store.appendEvent(event)
        _ = WakeSocketClient.ping(directory: directory)
        return 0
    }

    package static func buildEvent(
        agent: AgentID,
        eventName: String,
        stdin: String,
        nowMs: Int64,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        readsTranscripts: Bool = true,
        overridePID: Int32? = nil,
        overrideLanding: LandingHandle? = nil
    ) -> PulseEvent {
        let trimmed = stdin.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [:]
        var parseFailed = false

        if !trimmed.isEmpty {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                payload = obj
            } else if let whole = replacingCutEmoji(trimmed),
                      let obj = try? JSONSerialization.jsonObject(with: Data(whole.utf8)) as? [String: Any]
            {
                payload = obj
            } else if let salvaged = salvageLargePostToolPayload(eventName: eventName, raw: trimmed) {
                payload = salvaged
            } else {
                parseFailed = true
            }
        }

        if parseFailed {
            return PulseEvent(
                tsMs: nowMs,
                agent: agent,
                kind: .ignored,
                eventName: eventName,
                message: "payload was not a valid JSON object"
            )
        }

        // Resolve enclosing agent PID and verify it is not a non-interactive `-p`/`exec` run.
        let pid: Int32
        if let overridePID {
            pid = overridePID
        } else if let claimed = payload["pid"] as? Int, claimed > 1, Int32(claimed) == getppid() {
            pid = Int32(claimed)
        } else {
            pid = ProcessMonitor.findAncestorAgentPID(for: agent)
        }

        if pid > 1, let argv = ProcessMonitor.arguments(pid: pid),
           ProcessMonitor.isNonInteractiveRun(agent: agent, argv: argv)
        {
            return PulseEvent(
                tsMs: nowMs,
                agent: agent,
                kind: .ignored,
                eventName: eventName,
                message: "non-interactive run"
            )
        }

        let sessionID = AgentRegistry.sessionID(for: agent, payload: payload)
        let subagentID = AgentRegistry.subagentID(for: agent, payload: payload)
        // Never mutate filesystem paths through token redaction regexes.
        let cwd = AgentRegistry.cwd(for: agent, payload: payload)
        let landing = overrideLanding ?? LandingPlanner.captureFromEnvironment(env: environment, agent: agent, agentPID: pid)

        if agent == .codex, readsTranscripts, eventName == "PostToolUse", payload["exit_code"] == nil,
           VerificationDetector.isShellTool(payload["tool_name"] as? String),
           let path = payload["transcript_path"] as? String, let call = payload["tool_use_id"] as? String,
           let code = TranscriptEnricher.codexExitCode(transcriptPath: path, callID: call)
        {
            payload["exit_code"] = code
            if code != 0, let printed = payload["tool_response"] as? String {
                payload["error"] = "Exit code \(code)\n\(printed.suffix(500))"
            }
        }

        // Copilot's end of a turn says where its record is, and not what was said.
        if agent == .copilot, readsTranscripts, eventName == "agentStop", payload["last_assistant_message"] == nil,
           let path = payload["transcriptPath"] as? String, let words = TranscriptEnricher.copilotLastWords(transcriptPath: path)
        {
            payload["last_assistant_message"] = words
        }

        let action = AgentRegistry.interpret(agent: agent, event: eventName, payload: payload)
        switch action {
        case .ignore(let reason):
            return PulseEvent(
                tsMs: nowMs,
                agent: agent,
                kind: .ignored,
                eventName: eventName,
                sessionID: sessionID,
                subagentID: subagentID,
                cwd: cwd,
                pid: pid,
                message: ContentSanitizer.flatten(reason, maxChars: 120)
            )
        case .emit(let kind, let tool, let isError, let meta, let rawMessage):
            // Require session ID for activity/prompt/title events.
            if sessionID.isEmpty && (kind == .tool || kind == .working || kind == .status || kind == .title) {
                return PulseEvent(
                    tsMs: nowMs,
                    agent: agent,
                    kind: .ignored,
                    eventName: eventName,
                    cwd: cwd,
                    pid: pid,
                    message: "missing session id"
                )
            }
            var cleanMeta = meta
            if let err = cleanMeta.errorDetail {
                cleanMeta.errorDetail = ContentSanitizer.flatten(ContentSanitizer.redact(err), maxChars: 600)
            }
            if kind == .tool {
                // The whole line is here alone: what is stored is one line, cut short.
                let input = payload["tool_input"] as? [String: Any] ?? [:]
                let response = payload["tool_response"] as? [String: Any] ?? [:]
                let left = input["run_in_background"] as? Bool == true || input["is_background"] as? Bool == true
                    || response["backgroundTaskId"] is String
                if left || (rawMessage.contains(where: { $0.isNewline }) || rawMessage.count > 180)
                    && !VerificationDetector.exitSpeaks(for: rawMessage, isError: isError)
                {
                    cleanMeta.exitCodeKnown = false
                }
            }
            cleanMeta.sessionName = cleanMeta.sessionName.map(ContentSanitizer.redact)
            cleanMeta.taskID = cleanMeta.taskID.map(ContentSanitizer.redact)
            if let step = cleanMeta.plan?.activeStep {
                cleanMeta.plan?.activeStep = ContentSanitizer.redact(step)
            }
            let boundedRaw: String
            let formattedMessage: String
            if kind == .turn || kind == .failed || (kind == .tool && tool == nil) {
                boundedRaw = TurnText.preserveHeadAndTail(rawMessage, maxBytes: TurnText.maxStoredBytes * 2)
                formattedMessage = TurnText.preserveHeadAndTail(ContentSanitizer.redact(boundedRaw))
            } else {
                let prepared = kind == .tool && VerificationDetector.isShellTool(tool)
                    ? VerificationDetector.oneLine(rawMessage) : rawMessage
                boundedRaw = String(prepared.prefix(4096))
                formattedMessage = ContentSanitizer.flatten(ContentSanitizer.redact(boundedRaw), maxChars: 400)
            }
            return PulseEvent(
                tsMs: nowMs,
                agent: agent,
                kind: kind,
                eventName: eventName,
                sessionID: sessionID,
                subagentID: subagentID,
                cwd: cwd,
                pid: pid,
                landing: landing,
                tool: tool.map { ContentSanitizer.flatten($0, maxChars: 80) },
                isError: isError,
                meta: cleanMeta,
                message: formattedMessage
            )
        }
    }

    /// JavaScript cuts text between the halves of an emoji and writes the half left over as "\ud83d", which is no
    /// character: the whole event would be refused. Nil when there is none.
    private static func replacingCutEmoji(_ raw: String) -> String? {
        let pattern = #"\\\\|\\u[dD][89abAB][0-9a-fA-F]{2}\\u[dD][c-fC-F][0-9a-fA-F]{2}|(\\u[dD][89a-fA-F][0-9a-fA-F]{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let text = NSMutableString(string: raw)
        let halves = regex.matches(in: raw, range: NSRange(location: 0, length: text.length))
            .map { $0.range(at: 1) }.filter { $0.location != NSNotFound }
        for range in halves.reversed() { text.replaceCharacters(in: range, with: "\\ufffd") }
        return halves.isEmpty ? nil : text as String
    }

    /// Safely salvages ONLY post-tool events whose giant `tool_response` exceeded `maxStdinBytes`.
    /// Searches both head and tail so large preceding `output` doesn't hide trailing `session_id`.
    private static func salvageLargePostToolPayload(eventName: String, raw: String) -> [String: Any]? {
        let allowed: Set<String> = ["PostToolUse", "PostToolUseFailure", "postToolUse", "afterShellExecution", "afterFileEdit"]
        guard allowed.contains(eventName) else { return nil }
        let head = String(raw.prefix(32768))
        let tail = raw.count > 32768 ? String(raw.suffix(32768)) : ""
        var out: [String: Any] = [:]
        for key in ["session_id", "conversation_id", "cwd", "tool_name", "toolName", "agent_id"] {
            if let val = extractTopLevelString(key: key, from: head)
                ?? (!tail.isEmpty ? extractTopLevelString(key: key, from: tail) : nil)
            {
                out[key] = val
            }
        }
        guard out["session_id"] != nil || out["conversation_id"] != nil else { return nil }
        return out
    }

    private static func extractTopLevelString(key: String, from json: String) -> String? {
        let pattern = "\"\(NSRegularExpression.escapedPattern(for: key))\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: json, range: NSRange(json.startIndex..<json.endIndex, in: json)),
              let range = Range(match.range(at: 1), in: json)
        else { return nil }
        let escaped = "\"" + String(json[range]) + "\""
        guard let data = escaped.data(using: .utf8),
              let unescaped = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String
        else { return nil }
        return unescaped
    }

    private static func runPing(directory: URL, nowMs: Int64) -> Int32 {
        do {
            try SQLiteStore.ensurePrivateDirectory(directory)
            let pingFile = directory.appendingPathComponent("hook-ping", isDirectory: false)
            try "\(nowMs)\n".write(to: pingFile, atomically: true, encoding: .utf8)
            _ = Darwin.chmod(pingFile.path, 0o600)
            _ = WakeSocketClient.ping(directory: directory)
            return 0
        } catch {
            return 1
        }
    }
}

// MARK: - Read-Only Status CLI (`pulse-hook --status [--json | --tmux]`)

package enum StatusCLI {
    package static let schemaVersion = 2

    package struct StatusOutput: Codable, Sendable {
        package var schema: Int
        package var lamp: String
        package var waiting: Int
        package var ready: Int
        package var failed: Int
        package var working: Int
        package var sessions: [StatusSession]
        package var diagnostics: StoreDiagnostics
    }

    package struct StatusSession: Codable, Sendable {
        package var key: String
        package var agent: String
        package var title: String
        package var status: String
        package var project: String?
        /// The last check it ran and how that ended: `npm test failed`.
        package var check: String?
    }

    package static func render(
        arguments: [String],
        directory: URL = SQLiteStore.defaultDirectory(),
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> String {
        guard let store = try? SQLiteStore(directory: directory) else {
            return arguments.contains("--json") ? "{}" : ""
        }
        var book = SessionBook()
        if let snap = try? store.loadSnapshot() {
            book.load(snap.sessions)
            if let tail = try? store.readAllEvents(afterSeq: snap.lastSeq) {
                for ev in tail { book.apply(ev) }
            }
        } else if let all = try? store.readAllEvents(afterSeq: 0) {
            for ev in all { book.apply(ev) }
        }
        book.tick(nowMs: nowMs)
        let proj = book.project(nowMs: nowMs)

        if arguments.contains("--tmux") {
            switch proj.lamp {
            case .needsYou(let count, _): return "#[fg=red]● \(count)#[default]"
            case .ready(let count, let hasFail): return hasFail ? "#[fg=yellow]● \(count)#[default]" : "#[fg=blue]● \(count)#[default]"
            case .active(let count): return "#[fg=green]○ \(count)#[default]"
            case .quiet: return ""
            }
        }

        if arguments.contains("--json") {
            let lampName: String = switch proj.lamp {
            case .needsYou: "needs_you"
            case .ready(_, let hasFail): hasFail ? "failed" : "ready"
            case .active: "working"
            case .quiet: "quiet"
            }
            let sessions = proj.items.map { item -> StatusSession in
                let st: String = switch item.record.status {
                case .waiting: "waiting"
                case .ready(let o): o.failed ? "failed" : "ready"
                case .working: "working"
                case .idle: "idle"
                }
                return StatusSession(
                    key: item.record.key.description,
                    agent: item.record.agent.rawValue,
                    title: item.record.displayTitle,
                    status: st,
                    project: item.record.projectName,
                    check: item.record.latestVerification.map { "\($0.command) \($0.status.rawValue)" }
                )
            }
            let payload = StatusOutput(
                schema: schemaVersion,
                lamp: lampName,
                waiting: proj.waitingCount,
                ready: proj.readyCount,
                failed: proj.failedCount,
                working: proj.workingCount,
                sessions: sessions,
                diagnostics: store.diagnostics()
            )
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            return (try? enc.encode(payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }

        // Compact plain-text summary
        switch proj.lamp {
        case .needsYou(let c, _): return "needs_you \(c)"
        case .ready(let c, let fail): return fail ? "failed \(c)" : "ready \(c)"
        case .active(let c): return "working \(c)"
        case .quiet: return "quiet"
        }
    }

    /// `pulse doctor` — concise local health check (SQLite, launcher, hook ping, active sessions).
    package static func renderDoctor(
        directory: URL = SQLiteStore.defaultDirectory(),
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> String {
        var lines: [String] = ["Pulse Doctor"]
        let dbPath = directory.appendingPathComponent("pulse.sqlite").path
        let launcherPath = directory.appendingPathComponent("pulse-hook").path
        let pingPath = directory.appendingPathComponent("hook-ping").path

        lines.append("  data_dir: \(directory.path)")
        lines.append("  launcher: \(FileManager.default.isExecutableFile(atPath: launcherPath) ? "OK (\(launcherPath))" : "missing")")
        if let pingRaw = try? String(contentsOfFile: pingPath, encoding: .utf8),
           let pingMs = Int64(pingRaw.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            let ageSec = max(0, (nowMs - pingMs) / 1000)
            lines.append("  hook_ping: OK (\(ageSec)s ago)")
        } else {
            lines.append("  hook_ping: not yet tested (run `pulse-hook --ping`)")
        }

        guard let store = try? SQLiteStore(directory: directory) else {
            lines.append("  sqlite: FAILED to open \(dbPath)")
            return lines.joined(separator: "\n")
        }
        let diag = store.diagnostics()
        lines.append("  sqlite: OK (\(diag.eventCount) events, lastSeq=\(diag.lastSeq), \(diag.databaseBytes) bytes)")

        var book = SessionBook()
        if let snap = try? store.loadSnapshot() {
            book.load(snap.sessions)
            if let tail = try? store.readAllEvents(afterSeq: snap.lastSeq) {
                for ev in tail { book.apply(ev) }
            }
        } else if let all = try? store.readAllEvents(afterSeq: 0) {
            for ev in all { book.apply(ev) }
        }
        book.tick(nowMs: nowMs)
        let proj = book.project(nowMs: nowMs)
        lines.append("  sessions: waiting=\(proj.waitingCount) ready=\(proj.readyCount) working=\(proj.workingCount) quiet=\(proj.quietCount)")
        if !diag.agents.isEmpty {
            lines.append("  agents_heard:")
            for agent in diag.agents.keys.sorted() {
                if let d = diag.agents[agent] {
                    let last = d.lastHeardEvent ?? "none"
                    let age = d.lastHeardMs.map { "\(max(0, (nowMs - $0) / 1000))s ago" } ?? "never"
                    lines.append("    - \(agent.rawValue): last=\(last) (\(age))")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `pulse diff [query]` — prints the latest cached TurnDiff matching optional query (agent, project, title, or key).
    package static func renderDiff(
        query: String? = nil,
        directory: URL = SQLiteStore.defaultDirectory(),
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> String {
        guard let store = try? SQLiteStore(directory: directory) else { return "" }
        var book = SessionBook()
        if let snap = try? store.loadSnapshot() {
            book.load(snap.sessions)
            if let tail = try? store.readAllEvents(afterSeq: snap.lastSeq) {
                for ev in tail { book.apply(ev) }
            }
        } else if let all = try? store.readAllEvents(afterSeq: 0) {
            for ev in all { book.apply(ev) }
        }
        book.tick(nowMs: nowMs)
        struct Turn {
            var agent: AgentID, key: SessionKey, title: String, project: String?, branch: String?, endedAtMs: Int64
        }
        var turns = book.allSessions.compactMap { session -> Turn? in
            guard case .ready(let outcome) = session.status else { return nil }
            return Turn(
                agent: session.agent, key: session.key, title: session.displayTitle,
                project: session.projectName, branch: session.branch, endedAtMs: outcome.endedAtMs
            )
        }
        turns += ((try? store.searchReviewedTurns(limit: 150)) ?? []).map {
            Turn(
                agent: $0.agent, key: $0.key, title: $0.title,
                project: $0.projectName, branch: $0.branch, endedAtMs: $0.outcome.endedAtMs
            )
        }

        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        for turn in turns.sorted(by: { $0.endedAtMs > $1.endedAtMs }) {
            let hay = [turn.agent.rawValue, turn.title, turn.project ?? "", turn.branch ?? "", turn.key.description]
                .joined(separator: " ").lowercased()
            guard needle.isEmpty || hay.contains(needle),
                  let diff = try? store.loadDiff(forKey: turn.key, endedAtMs: turn.endedAtMs), !diff.unifiedPatch.isEmpty
            else { continue }
            return "# \(turn.agent.displayName) · \(turn.title) (\(diff.summary.fileCount) files, +\(diff.summary.additions) -\(diff.summary.deletions))\n"
                + diff.unifiedPatch
        }
        return needle.isEmpty ? "No cached turn diff available." : "No cached turn diff matching '\(needle)'."
    }
}
