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
    /// Return may allow it: not dangerous, and a shell command is one plain
    /// command shown whole (`DecisionSafety.isPlainCommand`).
    package var quickAllow: Bool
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
        quickAllow: Bool? = nil,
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
        self.quickAllow = (quickAllow ?? !dangerous) && !dangerous
        self.canBannerAllow = canBannerAllow && self.quickAllow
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
    package var quickAllow: Bool
    package var canBannerAllow: Bool
    package var createdAtMs: Int64

    package init(from request: DecisionRequest) {
        id = request.id
        key = request.sessionKey
        agent = request.agent
        tool = request.tool
        fullText = request.fullText
        dangerous = request.dangerous
        quickAllow = request.quickAllow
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
        quickAllow: Bool? = nil,
        canBannerAllow: Bool,
        createdAtMs: Int64
    ) {
        self.id = id
        self.key = key
        self.agent = agent
        self.tool = tool
        self.fullText = fullText
        self.dangerous = dangerous
        self.quickAllow = (quickAllow ?? !dangerous) && !dangerous
        self.canBannerAllow = canBannerAllow && self.quickAllow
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
    /// The characters a pattern treats as the start of a word: whitespace,
    /// shell separators, quotes and the backslash that defeats an alias.
    private static let edge = #"(?:^|[\s;|&`(){}'"\\])"#

    private static let dangerousPatterns: [String] = [
        // `rm`, `sudo` also by absolute path (`/bin/rm`, `/usr/bin/sudo`),
        // quoted (`sh -c 'rm -rf ~'`) or escaped (`\rm`).
        edge + #"(?:/\S*/)?rm\s+(?:\S+\s+)*-[a-zA-Z]*[rRf][a-zA-Z]*\b"#,
        edge + #"(?:/\S*/)?rm\s+(?:\S+\s+)*--(?:recursive|force)\b"#,
        edge + #"(?:/\S*/)?(?:sudo|doas|su)\b"#,
        #"\bgit\s+push\b[^\n]*(\s--force\b|\s-f\b|\s--force-with-lease\b|\s--mirror\b|\s--delete\b|\s-d\b|\s\+\S|\s:\S)"#,
        #"\bgit\s+(?:branch|tag)\s+(?:\S+\s+)*-D\b"#,
        #"\bfind\b[^\n]*\s-(?:delete|exec(?:dir)?)\b"#,
        #"\b(ba|z|da|a|k|c|tc|fi)?sh\s+<\(\s*(curl|wget)\b"#,
        #"\bgit\s+reset\s+--hard\b"#,
        #"\bgit\s+clean\s+-[a-zA-Z]*f"#,
        #"\bgit\s+checkout\s+(?:--\s+)?\.(?:\s|$)"#,
        #"(?i)\bdrop\s+(table|database|schema)\b"#,
        #"(?i)\btruncate\s+table\b"#,
        #"(?i)\bdelete\s+from\b"#,
        #"\bchmod\s+(-R\s+)?0?777\b"#,
        #"\bch(?:mod|own)\s+(?:\S+\s+)*-R\b"#,
        edge + #"(mkfs|fdisk|diskutil\s+erase|dd\s+if=|shred|wipefs)"#,
        #">\s*/dev/(?!null\b)"#,
        #"\b(curl|wget)\b[^\n]*\|\s*(?:sudo\s+)?(ba|z|da|a|k|c|tc|fi)?sh\b"#,
        #"\b(curl|wget)\b[^\n]*\|\s*(?:python3?|perl|ruby|node)\b"#,
        edge + #"(kill\s+-9|kill\s+-KILL|killall|pkill|shutdown|reboot|halt|launchctl\s+(?:unload|bootout|remove))\b"#,
        #"(?:^|[\s"'/=])(~?/?\.ssh/|/etc/|/System/|/Library/|\.env(\.|$|\s|["']))"#,
        #"\bshutil\.rmtree\b|\bos\.(?:remove|unlink|rmdir)\b|\bfs\.(?:rm|rmdir|unlink)Sync\b|\bFileUtils\.rm_r"#,
        #"\b(?:npm|yarn|pnpm)\s+publish\b|\bcargo\s+publish\b|\bgh\s+release\s+delete\b|\bgh\s+repo\s+delete\b"#,
        #"\b(?:docker|podman)\s+(?:system\s+prune|rm\s+-f|rmi\s+-f|volume\s+rm)\b"#,
        #"\bkubectl\s+delete\b|\bterraform\s+destroy\b"#,
        #"(?:^|\s)crontab\s+-r\b|\bsecurity\s+(?:delete|dump)-"#,
    ]

    /// First words that run another command, or code, the line itself does
    /// not show: never approved by Return or a banner.
    private static let indirectCommands: Set<String> = [
        "sh", "bash", "zsh", "dash", "fish", "ksh", "csh", "tcsh",
        "eval", "exec", "source", ".", "env", "xargs", "command", "builtin",
        "nohup", "time", "nice", "timeout", "watch", "caffeinate", "script",
        "sudo", "doas", "su", "osascript", "open", "ssh", "scp", "rsync",
        "python", "python3", "node", "ruby", "perl", "php", "lua", "deno", "bun",
        "awk", "gawk", "sed", "npx", "pnpx", "bunx", "uvx", "dd", "tee",
    ]

    /// One simple command shown whole: no shell grammar that can chain,
    /// substitute, redirect or quote another command; a first word that
    /// neither runs code nor names a path. The quick paths (Return, a
    /// banner's Allow) need it; the tray's Allow button never does. Pure.
    package static func isPlainCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let grammar: Set<Character> = [";", "|", "&", "`", "$", "(", ")", "{", "}", "<", ">", "\\", "'", "\"", "\n", "\r", "*", "?", "!", "#"]
        guard !trimmed.contains(where: { grammar.contains($0) }) else { return false }
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, !first.contains("/"), !first.contains("=") else { return false }
        guard !indirectCommands.contains(first) else { return false }
        return !words.dropFirst().contains { word in
            ["-c", "-e", "--eval", "-exec", "-execdir", "-delete", "--exec"].contains(word)
        }
    }

    /// The patterns, compiled once (a row's card asks on every redraw).
    /// NSRegularExpression is immutable and safe to share across threads.
    private static let dangerousRegexes: [NSRegularExpression] =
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
        -> (fullText: String, dangerous: Bool, quickAllow: Bool, canBannerAllow: Bool)
    {
        let raw = extractRawText(from: payload)
        let commands = shellCommands(in: payload)
        let candidate = raw.isEmpty ? fallbackAsk : raw
        let fullText = fullRequestText(payload: payload, fallbackAsk: fallbackAsk)
        // A request the plugin cut (`truncated`) is never shown whole.
        let cut = (payload["truncated"] as? Bool) == true
        let dangerous = isDangerous(text: candidate) || commands.contains { isDangerous(text: $0) }
        let shownWhole = !cut && fullText == candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a shell command is all there is to see: a Write, an Edit or
        // an MCP call shows its target here, never its content, so it is
        // allowed by a click after reading it in the tray.
        let isCommand = !raw.isEmpty && !commands.isEmpty
        let quick = !dangerous && shownWhole && isCommand && commands.count == 1
            && commands.allSatisfy(isPlainCommand)
        let banner = quick
            && canApproveFromBanner(fullText: commands[0], dangerous: dangerous)
            && fullText == commands[0].trimmingCharacters(in: .whitespacesAndNewlines)
        return (fullText, dangerous, quick, banner)
    }

    /// The shell commands a request would run: Claude's `tool_input.command`,
    /// or each pattern of an OpenCode `bash` permission.
    private static func shellCommands(in payload: [String: Any]) -> [String] {
        if let command = commandText(in: payload) { return [command] }
        let permission = PulseHookReceiver.string(payload, keys: ["permission", "type"]).lowercased()
        guard permission == "bash" || permission == "shell",
              let patterns = payload["patterns"] as? [Any] else { return [] }
        return patterns.compactMap { $0 as? String }.filter { !$0.isEmpty }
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
