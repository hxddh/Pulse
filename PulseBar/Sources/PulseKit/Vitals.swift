import Foundation

/// What Pulse itself did since it launched: counts and timings, in memory
/// only — never a file of its own, never a word of a payload. An agent, the
/// receiver's own reason for a line it did not use, and numbers.
///
/// The engine and the notifier keep their parts; "Copy report" puts them
/// together (`SettingsModel.report`). Pure value, pure rendering.
package struct Vitals: Equatable, Sendable {
    /// One agent's lines since launch.
    package struct Tally: Equatable, Sendable {
        /// Every line its hook wrote (an `ignored` one too: the hook ran).
        package var lines = 0
        /// `ignored` lines, by the receiver's reason (`Connection.reportReason`).
        package var ignored: [String: Int] = [:]

        package init(lines: Int = 0, ignored: [String: Int] = [:]) {
            self.lines = lines
            self.ignored = ignored
        }

        package var ignoredTotal: Int { ignored.values.reduce(0, +) }
    }

    /// When this launch started (ms); 0 when not started.
    package var startedMs: Int64 = 0
    package var tallies: [AgentID: Tally] = [:]

    /// The launch replay: how many lines it applied, how long it took, and
    /// whether it started from a snapshot. `replayMs` is nil until it landed.
    package var replayLines = 0
    package var replayMs: Int64?
    package var restoredSnapshot = false

    /// The event log as the engine last read it: the last `seq` applied and
    /// the byte after the last line read (its size, near enough).
    package var logSeq: Int64 = 0
    package var logBytes = 0
    /// Logs started over (another `gen`) since launch: a rotation the hook
    /// did, or a log that was not v10.
    package var logsStartedOver = 0
    package var logReadFailures = 0

    /// Process scans and the cadence in force.
    package var processScans = 0
    package var processScanFailures = 0
    package var processScanInterval: TimeInterval?
    package var tickInterval: TimeInterval?

    /// "Needs you" banners: handed to Notification Center, refused by it,
    /// withdrawn because the wait ended; waits held during quiet mode and
    /// the ones still owed when it ended.
    package var bannersPosted = 0
    package var bannersRefused = 0
    package var bannersWithdrawn = 0
    package var quietQueued = 0

    package init() {}

    /// One line an agent's hook wrote (never Pulse's own `dismiss`).
    package mutating func heard(_ record: AttentionRecord) {
        guard record.kind != .dismiss else { return }
        var tally = tallies[record.agent] ?? Tally()
        tally.lines += 1
        if record.kind == .ignored {
            tally.ignored[Connection.reportReason(record.message), default: 0] += 1
        }
        tallies[record.agent] = tally
    }

    /// The report's section: plain text, numbers and reasons only. Pure.
    package func reportLines(nowMs: Int64) -> [String] {
        var lines = ["since launch:"]
        let up = startedMs > 0 ? Self.span(Double(max(0, nowMs - startedMs)) / 1000) : "?"
        var first = "  up \(up)"
        if let replayMs {
            first += ", replay \(replayLines) lines in \(replayMs) ms"
            first += restoredSnapshot ? " (from snapshot)" : " (whole log)"
        } else {
            first += ", replay not landed"
        }
        lines.append(first)
        lines.append("  log seq \(logSeq), \(Self.bytes(logBytes)), started over \(logsStartedOver), read failures \(logReadFailures)")
        lines.append("  scans \(processScans) (\(processScanFailures) failed), scan \(Self.interval(processScanInterval)), tick \(Self.interval(tickInterval))")
        lines.append("  banners \(bannersPosted) posted, \(bannersRefused) refused, \(bannersWithdrawn) withdrawn, \(quietQueued) held in quiet")
        for agent in AgentID.priority {
            guard let tally = tallies[agent], tally.lines > 0 else { continue }
            var line = "  \(agent.rawValue): \(tally.lines) lines"
            if tally.ignoredTotal > 0 {
                let reasons = tally.ignored
                    .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
                    .map { "\($0.key) ×\($0.value)" }
                    .joined(separator: ", ")
                line += ", \(tally.ignoredTotal) not used (\(reasons))"
            }
            lines.append(line)
        }
        return lines
    }

    /// "3h 12m", "4m", "12s". Pure.
    package static func span(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.down))
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m" }
        return "\(s)s"
    }

    /// "812 B", "37 KiB", "1.0 MiB". Pure.
    package static func bytes(_ count: Int) -> String {
        if count >= 1024 * 1024 { return String(format: "%.1f MiB", Double(count) / 1_048_576) }
        if count >= 1024 { return "\(count / 1024) KiB" }
        return "\(count) B"
    }

    /// "60s", "parked". Pure.
    package static func interval(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "parked" }
        return "\(Int(seconds.rounded()))s"
    }
}
