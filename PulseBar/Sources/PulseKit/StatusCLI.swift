import Foundation

/// Read-only CLI status output for terminal workflows (`pulse-hook --status`),
/// supporting plain text, JSON (for Raycast / SketchyBar / scripts), and tmux
/// status-line formatting.
///
/// Reads only the local `BookSnapshot` and `EventLog` tail — zero network,
/// zero daemon startup, and no raw prompt text in default output. It sees
/// what the events say; the app's process scan, mutes and hidden rows are
/// the app's, so counts can differ from the tray by a process-only row.
package enum StatusCLI {
    package enum Format: String, Equatable, Sendable {
        case plain
        case json
        case tmux
    }

    /// The JSON's shape. Bumped when a field changes meaning or goes away;
    /// a new field does not bump it.
    package static let schema = 2

    /// Whether the hooks are alive, as the files say: the log, the
    /// snapshot, and when each agent's hook last wrote a line. Pure value.
    package struct Health: Equatable, Sendable {
        package struct Agent: Equatable, Sendable {
            package var lastEventMs: Int64
            package var lastIgnoredMs: Int64?
            package var lastIgnoredReason: String?
        }

        package var logBytes: Int = 0
        package var logSeq: Int64 = 0
        package var rotated = false
        package var snapshot = false
        package var agents: [AgentID: Agent] = [:]

        package init() {}
    }

    /// The state and the health, read once.
    package struct Status {
        package var state: TrayState
        package var health: Health
    }

    /// `pulse-hook --status [--json | --tmux]`: the text to print, or nil
    /// when `arguments` do not ask for status. Both entry points (the hook
    /// receiver and the app binary) use this.
    package static func run(
        arguments: [String],
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        logURL: URL? = nil,
        snapshotURL: URL? = nil
    ) -> String? {
        guard arguments.contains("--status") else { return nil }
        let format: Format = arguments.contains("--json")
            ? .json
            : arguments.contains("--tmux") ? .tmux : .plain
        let status = load(nowMs: nowMs, logURL: logURL, snapshotURL: snapshotURL)
        return render(status.state, format: format, nowMs: nowMs, health: status.health)
    }

    /// Reconstruct the current `TrayState` from `snapshotURL` (optional) and
    /// `logURL`, verifying process liveness for recorded PIDs.
    package static func loadState(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        logURL: URL? = nil,
        snapshotURL: URL? = nil,
        isAlive: (Int32) -> Bool = AgentProcesses.isAlive
    ) -> TrayState {
        load(nowMs: nowMs, logURL: logURL, snapshotURL: snapshotURL, isAlive: isAlive).state
    }

    /// The state and the health from the snapshot and the log past it.
    package static func load(
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        logURL: URL? = nil,
        snapshotURL: URL? = nil,
        isAlive: (Int32) -> Bool = AgentProcesses.isAlive
    ) -> Status {
        var book = SessionBook()
        var cursor: EventLog.Cursor? = nil
        var health = Health()
        if let snapshot = BookSnapshot.load(at: snapshotURL) {
            book = snapshot.book
            cursor = snapshot.cursor
            health.snapshot = true
            health.logSeq = snapshot.seq
            for (agent, heard) in snapshot.heard {
                health.agents[agent] = Health.Agent(lastEventMs: heard.ms)
            }
            for (agent, ignored) in snapshot.ignored {
                var entry = health.agents[agent] ?? Health.Agent(lastEventMs: ignored.ms)
                entry.lastIgnoredMs = ignored.ms
                entry.lastIgnoredReason = Connection.reportReason(ignored.reason)
                health.agents[agent] = entry
            }
        }
        if let chunk = EventLog.read(at: logURL, after: cursor) {
            for record in chunk.unapplied(after: cursor) {
                book.apply(record, nowMs: nowMs)
                note(record, into: &health)
            }
        }
        let log = logURL ?? EventLog.path
        let fm = FileManager.default
        health.logBytes = ((try? fm.attributesOfItem(atPath: log.path))?[.size] as? NSNumber)?.intValue ?? 0
        health.rotated = fm.fileExists(atPath: log.deletingLastPathComponent()
            .appendingPathComponent(EventLog.rotatedFileName).path)
        book.endSessions(whosePidIsDead: isAlive)
        book.settleHeldTurns(nowMs: nowMs)
        book.prune(nowMs: nowMs)
        let state = TrayState.project(book: book, processes: [], context: TrayState.Context(nowMs: nowMs))
        return Status(state: state, health: health)
    }

    /// One line past the snapshot, in the health: the newest per agent wins.
    package static func note(_ record: AttentionRecord, into health: inout Health) {
        health.logSeq = max(health.logSeq, record.seq)
        guard record.kind != .dismiss, record.ms > 0 else { return }
        var entry = health.agents[record.agent] ?? Health.Agent(lastEventMs: record.ms)
        entry.lastEventMs = max(entry.lastEventMs, record.ms)
        if record.kind == .ignored, record.ms >= (entry.lastIgnoredMs ?? 0) {
            entry.lastIgnoredMs = record.ms
            entry.lastIgnoredReason = Connection.reportReason(record.message)
        }
        health.agents[record.agent] = entry
    }

    /// Format `state` for stdout in `format`. Pure.
    package static func render(_ state: TrayState, format: Format, nowMs: Int64, health: Health? = nil) -> String {
        switch format {
        case .plain:
            return renderPlain(state, nowMs: nowMs)
        case .tmux:
            return renderTmux(state)
        case .json:
            return renderJSON(state, nowMs: nowMs, health: health)
        }
    }

    private static func renderPlain(_ state: TrayState, nowMs: Int64) -> String {
        let c = state.snapshot.counts
        var parts: [String] = []
        if c.blocked > 0 { parts.append("waiting=\(c.blocked)") }
        if c.running > 0 { parts.append("running=\(c.running)") }
        if c.stalled > 0 { parts.append("stalled=\(c.stalled)") }
        if c.yourTurn > c.failed { parts.append("done=\(c.yourTurn - c.failed)") }
        if c.failed > 0 { parts.append("failed=\(c.failed)") }
        if c.recent > 0 { parts.append("recent=\(c.recent)") }
        let header = parts.isEmpty ? "idle" : parts.joined(separator: " ")
        let waiting = state.rows.filter(\.isBlocked)
        guard !waiting.isEmpty else { return header }
        var lines = [header]
        for row in waiting {
            var cols = [row.agent.rawValue]
            if !row.project.isEmpty { cols.append(row.project) }
            if !row.branch.isEmpty { cols.append("(\(row.branch))") }
            if let since = row.wait?.sinceMs, since > 0 {
                cols.append(L10n.duration(Double(max(0, nowMs - since)) / 1000.0, .en))
            }
            lines.append("  " + cols.joined(separator: "  "))
        }
        return lines.joined(separator: "\n")
    }

    private static func renderTmux(_ state: TrayState) -> String {
        let c = state.snapshot.counts
        var segments: [String] = []
        if c.blocked > 0 { segments.append("#[fg=red]● \(c.blocked)#[default]") }
        if c.failed > 0 { segments.append("#[fg=blue]! \(c.failed)#[default]") }
        if c.yourTurn > c.failed { segments.append("#[fg=blue]✓ \(c.yourTurn - c.failed)#[default]") }
        if c.stalled > 0 { segments.append("#[fg=yellow]◐ \(c.stalled)#[default]") }
        if c.running > 0 { segments.append("#[fg=green]○ \(c.running)#[default]") }
        return segments.joined(separator: " ")
    }

    private static func renderJSON(_ state: TrayState, nowMs: Int64, health: Health?) -> String {
        let c = state.snapshot.counts
        let sessions: [[String: Any]] = state.rows.map { row in
            var entry: [String: Any] = [
                "agent": row.agent.rawValue,
                "status": statusName(row.status),
                "project": row.project,
                "branch": row.branch,
                "live": row.liveProcess,
            ]
            if let since = row.wait?.sinceMs, since > 0 {
                entry["waitSeconds"] = max(0, Int((nowMs - since) / 1000))
            }
            return entry
        }
        var payload: [String: Any] = [
            "schema": schema,
            "lamp": state.snapshot.lamp.rawValue,
            "counts": [
                "blocked": c.blocked,
                "running": c.running,
                "stalled": c.stalled,
                "yourTurn": c.yourTurn,
                "failed": c.failed,
                "processOnly": c.processOnly,
                "recent": c.recent,
            ],
            "sessions": sessions,
        ]
        if let health { payload["health"] = healthJSON(health, nowMs: nowMs) }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The health as JSON: seconds since each agent's last line, never a
    /// word of the line. Pure.
    package static func healthJSON(_ health: Health, nowMs: Int64) -> [String: Any] {
        var agents: [String: Any] = [:]
        for (agent, entry) in health.agents {
            var item: [String: Any] = [
                "lastEventSeconds": max(0, Int((nowMs - entry.lastEventMs) / 1000)),
            ]
            if let ms = entry.lastIgnoredMs {
                item["lastNotUsedSeconds"] = max(0, Int((nowMs - ms) / 1000))
            }
            if let reason = entry.lastIgnoredReason { item["lastNotUsedReason"] = reason }
            agents[agent.rawValue] = item
        }
        return [
            "logBytes": health.logBytes,
            "logSeq": health.logSeq,
            "rotated": health.rotated,
            "snapshot": health.snapshot,
            "agents": agents,
        ]
    }

    private static func statusName(_ status: AgentRow.Status) -> String {
        switch status {
        case .needsYou: return "waiting"
        case .running(stalled: true): return "stalled"
        case .running(stalled: false): return "running"
        case .yourTurn(_, let failed): return failed ? "failed" : "done"
        case .processOnly: return "process_only"
        case .recent: return "recent"
        }
    }
}
