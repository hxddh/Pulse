import Foundation

/// Explicit human decision returned for a pending permission request.
/// Pulse never auto-approves or runs a rules engine: every `.allow` or `.deny`
/// comes from an explicit click or keypress by the user after seeing the full
/// request; `.pass` yields cleanly back to the agent's native terminal prompt.
package enum DecisionVerdict: String, Codable, Equatable, Sendable {
    case allow
    case deny
    case pass
}

/// Wire request sent from `pulse-hook` to the running Pulse app over the local
/// 0600 Unix domain socket when an agent asks for tool permission.
package struct DecisionRequest: Codable, Equatable, Sendable {
    package var id: String
    package var agent: AgentID
    package var session: String
    package var cwd: String
    package var pid: Int32
    package var hookPID: Int32
    package var tool: String
    /// Short one-line summary (matches the row headline/ask).
    package var ask: String
    /// Full, untruncated command / target / request text (up to `maxFullText`
    /// chars, secrets redacted) shown inline so the user never blind-approves.
    package var fullText: String
    package var dangerous: Bool
    package var canBannerAllow: Bool
    package var createdAtMs: Int64
    package var timeoutSeconds: Int

    package static let maxFullText = 4096

    package init(
        id: String = UUID().uuidString,
        agent: AgentID,
        session: String,
        cwd: String,
        pid: Int32,
        hookPID: Int32,
        tool: String,
        ask: String,
        fullText: String,
        dangerous: Bool,
        canBannerAllow: Bool,
        createdAtMs: Int64,
        timeoutSeconds: Int
    ) {
        self.id = id
        self.agent = agent
        self.session = session
        self.cwd = cwd
        self.pid = pid
        self.hookPID = hookPID
        self.tool = tool
        self.ask = ask
        self.fullText = fullText
        self.dangerous = dangerous
        self.canBannerAllow = canBannerAllow
        self.createdAtMs = createdAtMs
        self.timeoutSeconds = timeoutSeconds
    }

    /// Stable session identity matching `AgentRow.key` so the UI and notifier
    /// attach the pending decision directly to its row.
    package var sessionKey: SessionKey {
        SessionKey(agent, session, cwd: cwd)
    }
}

/// Wire reply returned by the running Pulse app to `pulse-hook`.
package struct DecisionReply: Codable, Equatable, Sendable {
    package var decision: DecisionVerdict

    package init(_ decision: DecisionVerdict) {
        self.decision = decision
    }
}

/// Wire envelope multiplexed on `pulse.sock`.
/// - `ping`: notifies the running app that a new hook event arrived.
/// - `decide`: holds the connection open until the user clicks Allow/Deny/Pass
///   or the request times out / disconnects.
/// The app's answer to a `front` frame: nil when it could not tell.
package struct FrontReply: Codable, Equatable, Sendable {
    package var front: Bool?
    package init(front: Bool?) { self.front = front }
}

package struct SocketFrame: Codable, Equatable, Sendable {
    package enum Op: String, Codable, Sendable {
        case ping
        case decide
        /// Is the prompt of the hook with this pid in front? `pulse-hook`
        /// links no AppKit, so the running app answers (`FrontReply`).
        case front
    }

    package var op: Op
    package var request: DecisionRequest?
    package var pid: Int32?

    package static let ping = SocketFrame(op: .ping, request: nil)

    package static func front(pid: Int32) -> SocketFrame {
        SocketFrame(op: .front, request: nil, pid: pid)
    }

    package static func decide(_ request: DecisionRequest) -> SocketFrame {
        SocketFrame(op: .decide, request: request)
    }
}

/// Live pending decision held by `PulseApp` and rendered directly inside the
/// session row in the single popover (never in a separate window).
package struct PendingDecision: Equatable, Sendable {
    package var id: String
    package var key: SessionKey
    package var agent: AgentID
    package var tool: String
    package var fullText: String
    package var dangerous: Bool
    package var canBannerAllow: Bool
    package var createdAtMs: Int64

    package init(from request: DecisionRequest) {
        id = request.id
        key = request.sessionKey
        agent = request.agent
        tool = request.tool
        fullText = request.fullText
        dangerous = request.dangerous
        canBannerAllow = request.canBannerAllow
        createdAtMs = request.createdAtMs
    }

    package init(
        id: String,
        key: SessionKey,
        agent: AgentID,
        tool: String,
        fullText: String,
        dangerous: Bool,
        canBannerAllow: Bool,
        createdAtMs: Int64
    ) {
        self.id = id
        self.key = key
        self.agent = agent
        self.tool = tool
        self.fullText = fullText
        self.dangerous = dangerous
        self.canBannerAllow = canBannerAllow
        self.createdAtMs = createdAtMs
    }
}

/// Pure safety classification and full-text formatting for in-place decisions.
package enum DecisionSafety {
    /// Maximum single-line length guaranteed to render untruncated inside a
    /// macOS notification banner. Longer or multi-line commands must be opened
    /// in the popover before the user can allow them.
    package static let bannerAllowMaxLength = 96

    /// High-risk shell / file patterns that always show a red warning banner
    /// in the popover and are never eligible for one-tap notification approval.
    private static let dangerousPatterns: [String] = [
        // `rm`, `sudo` also by absolute path (`/bin/rm`, `/usr/bin/sudo`).
        #"(?:^|[\s;|&`(])(?:/\S*/)?rm\s+-[a-zA-Z]*[rf][a-zA-Z]*\b"#,
        #"(?:^|[\s;|&`(])(?:/\S*/)?(sudo|doas)\b"#,
        #"\bgit\s+push\b[^\n]*(\s--force\b|\s-f\b|\s--force-with-lease\b|\s\+\S)"#,
        #"\bfind\b[^\n]*\s-delete\b"#,
        #"\b(ba|z|da|a)?sh\s+<\(\s*(curl|wget)\b"#,
        #"\bgit\s+reset\s+--hard\b"#,
        #"\bgit\s+clean\s+-[a-zA-Z]*f"#,
        #"(?i)\bdrop\s+(table|database|schema)\b"#,
        #"(?i)\btruncate\s+table\b"#,
        #"\bchmod\s+(-R\s+)?0?777\b"#,
        #"(?:^|[\s;|&`(])(mkfs|fdisk|diskutil\s+erase|dd\s+if=)"#,
        #">\s*/dev/"#,
        #"\b(curl|wget)\b[^\n]*\|\s*(ba|z|da|a)?sh\b"#,
        #"(?:^|[\s;|&`(])(kill\s+-9|killall|pkill|shutdown|reboot)\b"#,
        #"(?:^|[\s"'/])(~?/?\.ssh/|/etc/|/System/|\.env(\.|$))"#,
    ]

    /// The patterns, compiled once (a row's card asks on every redraw).
    /// NSRegularExpression is immutable and safe to share across threads.
    nonisolated(unsafe) private static let dangerousRegexes: [NSRegularExpression] =
        dangerousPatterns.compactMap { try? NSRegularExpression(pattern: $0) }

    /// True when `text` (or `tool`) contains a destructive or privileged
    /// operation that deserves an explicit visual warning. Pure.
    package static func isDangerous(tool: String = "", text: String) -> Bool {
        let combined = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { return false }
        let range = NSRange(combined.startIndex..., in: combined)
        return dangerousRegexes.contains { $0.firstMatch(in: combined, range: range) != nil }
    }

    /// True ONLY when the full request fits untruncated on one line inside a
    /// macOS notification banner AND is not flagged as dangerous. Pure.
    package static func canApproveFromBanner(fullText: String, dangerous: Bool) -> Bool {
        guard !dangerous else { return false }
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= bannerAllowMaxLength else { return false }
        return !trimmed.contains(where: \.isNewline)
    }

    /// The one assessment both hook paths use. Danger is judged on the raw
    /// text — before redaction and before the 4096-character cut, so a long
    /// heredoc cannot push `rm -rf` out of view. Banner approval needs the
    /// whole request to be a shell command shown in full: a Write, an Edit or
    /// an MCP call shows only its target here, never its content, so it is
    /// reviewed in the tray. Pure.
    package static func assess(payload: [String: Any], fallbackAsk: String)
        -> (fullText: String, dangerous: Bool, canBannerAllow: Bool)
    {
        let raw = extractRawText(from: payload)
        let isCommand = !raw.isEmpty && commandText(in: payload) != nil
        let candidate = raw.isEmpty ? fallbackAsk : raw
        let fullText = fullRequestText(payload: payload, fallbackAsk: fallbackAsk)
        let dangerous = isDangerous(text: candidate)
        let shownWhole = fullText == candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let banner = isCommand && shownWhole && canApproveFromBanner(fullText: fullText, dangerous: dangerous)
        return (fullText, dangerous, banner)
    }

    private static func commandText(in payload: [String: Any]) -> String? {
        guard let input = payload["tool_input"] as? [String: Any] else { return nil }
        for key in ["command", "cmd", "script"] {
            if let value = input[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// Extracts the complete, untruncated request body from a vendor hook
    /// payload (redacting credentials while keeping line breaks intact). Pure.
    package static func fullRequestText(payload: [String: Any], fallbackAsk: String) -> String {
        let raw = extractRawText(from: payload)
        let candidate = raw.isEmpty ? fallbackAsk : raw
        let redacted = ContentSanitizer.redact(candidate)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard redacted.count > DecisionRequest.maxFullText else { return redacted }
        return String(redacted.prefix(DecisionRequest.maxFullText - 1)) + "…"
    }

    private static func extractRawText(from payload: [String: Any]) -> String {
        // Claude / nested tool_input payloads carry the full command or path.
        if let command = commandText(in: payload) { return command }
        if let input = payload["tool_input"] as? [String: Any] {
            for key in ["file_path", "filePath", "path", "url", "pattern", "query"] {
                if let value = input[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let tool = PulseHookReceiver.string(payload, keys: ["tool_name", "toolName"])
                    return tool.isEmpty ? value : "\(tool): \(value)"
                }
            }
        }
        // OpenCode permission payloads carry patterns/resources + title/message.
        if let patterns = payload["patterns"] as? [Any] {
            let lines = patterns.compactMap { $0 as? String }.filter { !$0.isEmpty }
            if !lines.isEmpty {
                let title = PulseHookReceiver.string(payload, keys: ["title", "message"])
                let joined = lines.joined(separator: "\n")
                return title.isEmpty ? joined : "\(title)\n\(joined)"
            }
        }
        for key in ["command", "cmd", "message", "title"] {
            if let value = payload[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return ""
    }
}
