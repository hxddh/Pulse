import Foundation

// MARK: - Credential Sanitizer

package enum ContentSanitizer {
    private static let patterns: [NSRegularExpression] = {
        // One group: all of it is the secret. Two: the second is. Three: the middle one is.
        let raw = [
            // API tokens & provider keys; a hyphenated name ("sk-loading-spinner") holds no digit
            #"\b(sk-(?:proj|ant|live|test|admin|svcacct|or)-(?=[A-Za-z0-9_\-]*\d)[A-Za-z0-9_\-]{12,}|sk-[A-Za-z0-9]{20,})"#,
            #"\b((?:[sr]k_(?:live|test)|whsec)_[A-Za-z0-9]{10,})\b"#,
            #"\b(gh[pousr]_[A-Za-z0-9_]{20,})\b"#,
            #"\b(github_pat_[A-Za-z0-9_]{20,})\b"#,
            #"\b(glpat-[A-Za-z0-9_\-]{16,})\b"#,
            #"\b(hf_[A-Za-z0-9]{20,})\b"#,
            #"\b(npm_[A-Za-z0-9]{30,})\b"#,
            #"\b(ya29\.[A-Za-z0-9_\-\.]{20,})\b"#,
            #"\b(AIza[A-Za-z0-9_\-]{30,})"#,
            #"\b((?:AKIA|ASIA)[0-9A-Z]{16})\b"#,
            #"\b(sbp_[A-Za-z0-9]{20,})\b"#,
            #"\b(pypi-AgE[A-Za-z0-9_\-]{10,})"#,
            #"\b(xox[baprs]-[A-Za-z0-9\-]{10,})\b"#,
            #"\b(eyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]*)"#,
            #"(-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z))"#,
            // Headers
            #"(?i)(Authorization\s*:\s*(?:Bearer|Basic|Token)\s+)([^\s"'`]+)"#,
            #"(?i)\b(Bearer\s+)(?=\S*\d)([A-Za-z0-9_\-\.=+/]{16,})"#,
            #"(?i)\b((?:x-)?api-key\s*:\s*)([^\s"'`]{6,})"#,
            #"(?i)\b((?:Set-)?Cookie\s*:\s*)([^\s"'`=]+=[^\r\n"'`]+)"#,
            // Addresses that are a key, or carry one
            #"(https://hooks\.slack\.com/[a-z]+/)([A-Za-z0-9/_\-]{8,})"#,
            #"(https://(?:\w+\.)?discord(?:app)?\.com/api/webhooks/)([\w/\-]{8,})"#,
            #"(?i)([?&](?:[a-z0-9_\-]*(?:api_?key|token|secret|password|signature)|key|sig)=)(?=[^\s&#"'`]*\d)([^\s&#"'`<${]{6,})"#,
            // Command lines: `-u` is a login to curl alone, `-p` a password to MySQL alone
            #"(\bcurl\b[^\n;|&]*?\s(?:-u\s*|--user[=\s]+)["']?)([^\s"'`:]+:[^\s"'`]+)"#,
            #"(\bmysql\w*\b[^\n;|&]*?\s-p)([^\s"'`]+)"#,
            #"(?i)(--(?:token|password|api-key|secret)[=\s]+["']?)(?=\S*\d)([^\s"'`<$]{6,})"#,
            #"(?i)(--(?:password|passwd|pwd)[=\s]+["']?)(?!argument|parameter|instead|prompting)([^\s"'`<$\-][^\s"'`]{7,})"#,
            // Environment: NAME=value, and "name": "value" or name = 'value'
            #"\b([A-Z0-9_]*(?:PASSWORD|PASSWD|MYSQL_PWD|SECRET|TOKEN|API_?KEY|ACCESS_KEY|PRIVATE_KEY)(?:_[A-Z0-9_]+)?=["']?)(?!os\.|process\.|env\.)([^\s"'`;&|$<({\[]{3,})"#,
            #"(?i)((?:password|passwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key)["']?\s*[:=]\s*["'])(?=[^"'\s]*\d)([^"'\s]{6,})(["'])"#,
            #"(?i)((?:password|passwd)["']?\s*[:=]\s*["'])([^"'\s<$%{][^"'\s]{9,})(["'])"#,
            // The same with no quotes: a password in a connection string, YAML, an .ini file. Letters and digits both,
            // and longer where there is a space, as code has: `token = parser2` is no secret.
            #"(?i)\b([a-z0-9_\-]*(?:password|passwd|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key)=)(?=\S*\d)(?=\S*[a-z])([\w\-+/=!@#%^*~]{8,})(?=[\s;,&"'`)]|$)"#,
            #"(?i)\b([a-z0-9_\-]*(?:password|passwd|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key)(?:\s+=|:)\s+)(?=\S*\d)(?=\S*[a-z])([\w\-+/=!@#%^*~]{12,})(?=[\s;,&"'`)]|$)"#,
            // Credentials in an address of any kind
            #"(\b[A-Za-z][A-Za-z0-9+.\-]*://)([^/\s:@"'`]*:[^/\s@"'`]+)(@)"#,
        ]
        return raw.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    /// Redact secrets and tokens before persisting or displaying text.
    package static func redact(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var result = input
        for regex in patterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let groupCount = regex.numberOfCaptureGroups
            if groupCount == 1 {
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "[REDACTED]")
            } else if groupCount == 2 {
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]")
            } else if groupCount == 3 {
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]$3")
            }
        }
        return result
    }

    package static func flatten(_ input: String, maxChars: Int = 200) -> String {
        let single = input
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{0085}", with: " ")
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard single.count > maxChars else { return single }
        return String(single.prefix(max(1, maxChars - 1))) + "…"
    }
}

// MARK: - Turn Text (Never Cut From Tail)

package enum TurnText {
    package static let maxStoredBytes = 12 * 1024

    /// Preserves both the beginning (what was done) and the end (remaining work / questions),
    /// trimming only the middle when a response exceeds `maxBytes`, and repairing split code fences.
    package static func preserveHeadAndTail(_ raw: String, maxBytes: Int = maxStoredBytes) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.utf8.count > maxBytes else { return normalized }
        let separator = "\n…\n"
        let budget = max(32, maxBytes - separator.utf8.count)
        let headBudget = Int(Double(budget) * 0.58)
        let tailBudget = budget - headBudget

        var head = prefixUTF8(normalized, maxBytes: headBudget)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var tail = suffixUTF8(normalized, maxBytes: tailBudget)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Close an unclosed fenced code block in head/tail so Markdown never swallows the remainder.
        if countCodeFences(in: head) % 2 != 0 {
            head += "\n```"
        }
        if countCodeFences(in: tail) % 2 != 0 {
            tail = "```\n" + tail
        }
        return head + separator + tail
    }

    private static func countCodeFences(in text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { acc, line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("```") ? acc + 1 : acc
        }
    }

    /// Extract a clean one-line summary (first meaningful line, skipping markdown headings/fences).
    package static func firstMeaningfulLine(_ text: String, maxChars: Int = 120) -> String {
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") || line.hasPrefix("---") || line.hasPrefix("===") {
                continue
            }
            while line.hasPrefix("#") || line.hasPrefix(">") || line.hasPrefix("-") || line.hasPrefix("*") {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            line = stripInlineMarkdown(line)
            if !line.isEmpty {
                return ContentSanitizer.flatten(line, maxChars: maxChars)
            }
        }
        return ContentSanitizer.flatten(text, maxChars: maxChars)
    }

    /// Last meaningful line — ideal for notifications so trailing questions aren't lost.
    package static func lastMeaningfulLine(_ text: String, maxChars: Int = 120) -> String {
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") || line.hasPrefix("---") || line.hasPrefix("===") {
                continue
            }
            while line.hasPrefix("#") || line.hasPrefix(">") || line.hasPrefix("-") || line.hasPrefix("*") {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            line = stripInlineMarkdown(line)
            if !line.isEmpty {
                return ContentSanitizer.flatten(line, maxChars: maxChars)
            }
        }
        return ""
    }

    private static func stripInlineMarkdown(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    private static func prefixUTF8(_ text: String, maxBytes: Int) -> String {
        var count = 0
        var end = text.startIndex
        for idx in text.indices {
            let charBytes = text[idx].utf8.count
            if count + charBytes > maxBytes { break }
            count += charBytes
            end = text.index(after: idx)
        }
        return String(text[..<end])
    }

    private static func suffixUTF8(_ text: String, maxBytes: Int) -> String {
        var count = 0
        var start = text.endIndex
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            let charBytes = text[prev].utf8.count
            if count + charBytes > maxBytes { break }
            count += charBytes
            start = prev
            idx = prev
        }
        return String(text[start...])
    }
}

// MARK: - Title Heuristics

package enum TitleHeuristics {
    private static let placeholders: Set<String> = [
        "continue", "go", "go on", "proceed", "yes", "ok", "okay", "y", "sure",
        "继续", "好的", "好", "开始", "可以", "嗯", "行", "收到", "确认",
        "new chat", "untitled", "new session", "session",
    ]

    package static func isUsefulTitle(_ raw: String) -> Bool {
        let clean = ContentSanitizer.flatten(raw, maxChars: 120)
        guard clean.count >= 2 else { return false }
        let lower = clean.lowercased()
        if placeholders.contains(lower) { return false }
        if lower.hasPrefix("/") && !lower.contains(" ") { return false }
        if lower.hasPrefix("~/") && !lower.contains(" ") { return false }
        for agent in AgentID.allCases {
            if lower == agent.rawValue || lower == agent.displayName.lowercased()
                || lower == agent.shortName.lowercased()
                || lower == "\(agent.rawValue) session"
            {
                return false
            }
        }
        return true
    }

    package static func cleanPromptTitle(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip common wrapper headers (e.g. IDE prompt prefixes)
        if let range = text.range(of: "## My request for Codex:\n") {
            text = String(text[range.upperBound...])
        }
        let first = ContentSanitizer.flatten(text, maxChars: 80)
        return isUsefulTitle(first) ? first : nil
    }

    package static func projectName(cwd: String, home: String = NSHomeDirectory()) -> String? {
        let normalized = SessionKey.normalizePath(cwd)
        let normHome = SessionKey.normalizePath(home)
        guard !normalized.isEmpty, normalized != "/", normalized != normHome else { return nil }
        let name = URL(fileURLWithPath: normalized).lastPathComponent
        return name.isEmpty ? nil : name
    }
}

// MARK: - Verification Signal Detector (Command-Position Strict + Tri-State)

package enum VerificationDetector {
    private static let cmdPrefix = #"(?:^|(?:&&|\|\||[;|\n])\s*)(?:(?:[A-Za-z_][A-Za-z0-9_]*=\S+|env|npx|uv\s+run|poetry\s+run|bundle\s+exec|bash|sh)\s+)*"#

    private static let testPatterns: [(label: String, pattern: String)] = [
        ("swift test", cmdPrefix + #"swift\s+test\b"#),
        ("swift build", cmdPrefix + #"swift\s+build\b"#),
        ("cargo test", cmdPrefix + #"cargo\s+test\b"#),
        ("cargo check", cmdPrefix + #"cargo\s+(?:check|clippy)\b"#),
        ("go test", cmdPrefix + #"go\s+test\b"#),
        ("pytest", cmdPrefix + #"(?:python3?\s+-m\s+)?pytest\b"#),
        ("npm test", cmdPrefix + #"(?:npm|pnpm|yarn|bun)\s+(?:run\s+)?test\b"#),
        ("vitest", cmdPrefix + #"vitest\b"#),
        ("jest", cmdPrefix + #"jest\b"#),
        ("xcodebuild test", cmdPrefix + #"xcodebuild\b[^\n;&|]*\btest\b"#),
        ("make test", cmdPrefix + #"make\s+test\b"#),
        ("tsc", cmdPrefix + #"tsc\b"#),
        ("eslint", cmdPrefix + #"eslint\b"#),
        ("ruff", cmdPrefix + #"ruff\s+check\b"#),
        ("gates", cmdPrefix + #"(?:\./|scripts/)?gates\.sh\b"#),
    ]

    private static let compiled: [(label: String, regex: NSRegularExpression)] = {
        testPatterns.compactMap { label, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            return (label, regex)
        }
    }()

    /// Detects test / build / lint shell commands at actual command positions.
    /// Never fabricates `.passed` unless `exitCodeKnown == true` and `isError == false`.
    package static func detect(
        tool: String?,
        target: String,
        isError: Bool,
        exitCodeKnown: Bool = true,
        errorExcerpt: String? = nil,
        nowMs: Int64
    ) -> VerificationSignal? {
        let lowerTool = (tool ?? "").lowercased()
        let shellTools: Set<String> = [
            "bash", "shell", "sh", "exec_command", "run_command", "terminal", "execute", "powershell",
        ]
        guard shellTools.contains(lowerTool) || lowerTool.contains("bash") || lowerTool.contains("shell") else {
            return nil
        }
        let cleanTarget = ContentSanitizer.flatten(target, maxChars: 180)
        guard !cleanTarget.isEmpty else { return nil }
        let range = NSRange(cleanTarget.startIndex..<cleanTarget.endIndex, in: cleanTarget)
        for item in compiled {
            if item.regex.firstMatch(in: cleanTarget, range: range) != nil {
                let status: VerificationStatus
                if isError {
                    status = .failed
                } else if exitCodeKnown {
                    status = .passed
                } else {
                    status = .ran
                }
                return VerificationSignal(
                    command: item.label,
                    status: status,
                    summary: cleanTarget,
                    errorExcerpt: errorExcerpt,
                    recordedAtMs: nowMs
                )
            }
        }
        return nil
    }
}
