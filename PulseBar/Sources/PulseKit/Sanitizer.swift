import Foundation

// MARK: - Credential Sanitizer

package enum ContentSanitizer {
    private static let patterns: [NSRegularExpression] = {
        // What a secret is made of is `[!-~]`: no spaces, and no Chinese, which has none to end it at. A name in front
        // of one is kept short, so a long token costs no more than its length.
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
            #"(?i)\b((?:x-)?api-key\s*:\s*)(?=[!-~]*\d)([!-~&&[^"'`]]{6,})"#,
            // Its pairs alone: the sentence after them is not a secret, and neither is a cookie's attribute.
            #"(?i)\b((?:Set-)?Cookie\s*:\s*)(?!(?:SameSite|Path|Domain|Max-Age|Expires)=)([a-z0-9_.\-]+=[!-~&&[^;,"'`]]+(?:;\s*[a-z0-9_.\-]+=[!-~&&[^;,"'`]]*)*)"#,
            // Addresses that are a key, or carry one
            #"(https://hooks\.slack\.com/[a-z]+/)([A-Za-z0-9/_\-]{8,})"#,
            #"(https://(?:\w+\.)?discord(?:app)?\.com/api/webhooks/)([\w/\-]{8,})"#,
            #"(?i)([?&][a-z0-9_\-]{0,40}(?:api_?key|token|secret|password|signature)=)(?=[!-~&&[^&#"'`]]*\d)([!-~&&[^&#"'`<${]]{6,})"#,
            #"(?i)([?&](?:key|sig)=)(?=[!-~&&[^&#"'`]]*\d)([!-~&&[^&#"'`<${]]{16,})"#,
            // Command lines: `-u` is a login to curl alone, `-p` a password to MySQL alone
            #"(\bcurl\b[^\n;|&]{0,200}?\s(?:-u\s*|--user[=\s]+)["']?)([^\s"'`:]+:[^\s"'`]+)"#,
            #"(\bmysql\w*\b[^\n;|&]{0,200}?\s-p)(?!(?:retty|rint|ort|rotocol|ath)\b)([!-~&&[^"'`]]+)"#,
            #"(?i)(--(?:token|password|api-key|secret)[=\s]+["']?)(?=[!-~]*\d)([!-~&&[^"'`<$]]{6,})"#,
            #"(?i)(--(?:password|passwd|pwd)[=\s]+["']?)(?![a-z]+(?:[^!-~]|[.,;:)]|$))([!-~&&[^"'`<$\-]][!-~&&[^"'`]]{7,})"#,
            #"(?i)(--(?:password|passwd|pwd)=["']?)([!-~&&[^"'`<$\-]][!-~&&[^"'`]]{7,})"#,
            // Environment: NAME=value, and "name": "value" or name = 'value'
            #"\b(?![A-Z0-9_]{0,60}_(?:TTL|LIMIT|COUNT|LENGTH|SIZE|BUDGET|TIMEOUT|EXPIRY|SECONDS|MINUTES|HOURS|DAYS)=)([A-Z0-9_]{0,60}(?:PASSWORD|PASSWD|MYSQL_PWD|SECRET|TOKEN|API_?KEY|ACCESS_KEY|PRIVATE_KEY)(?:_[A-Z0-9_]+)?=["']?)(?!=|os\.|process\.|env\.)([!-~&&[^"'`;&|$<({\[]][!-~&&[^"'`;&|<({\[]]{2,})"#,
            #"(?i)((?:password|passwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key)["']?\s*[:=]\s*["'])(?=[^"'\s]*\d)([^"'\s]{6,})(["'])"#,
            #"(?i)((?:password|passwd)["']?\s*[:=]\s*["'])([^"'\s<$%{][^"'\s]{9,})(["'])"#,
            // The same with no quotes: a password in a connection string, YAML, an .ini file. Letters and digits both,
            // and longer where there is a space, as code has: `token = parser2` is no secret.
            #"(?i)\b(?!(?:old)?pwd=/)([a-z0-9_\-]{0,40}(?:password|passwd|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key)=)(?=[!-~]*\d)(?=[!-~]*[a-z])([a-z0-9_\-+/=!@#%^*~$]{8,})(?=[\s;,&"'`)]|[^\x00-\x7F]|$)"#,
            #"(?i)\b([a-z0-9_\-]{0,40}(?:password|passwd|pwd|secret|token|api[_\-]?key|access[_\-]?key|private[_\-]?key)(?:\s+=|:)\s+)(?=[!-~]*\d)(?=[!-~]*[a-z])([a-z0-9_\-+/=!@#%^*~$]{12,})(?=[\s;,&"'`)]|[^\x00-\x7F]|$)"#,
            // Credentials in an address of any kind
            #"(\b[A-Za-z][A-Za-z0-9+.\-]{0,20}://)([^/\s:@"'`]*:[^/\s@"'`]+)(@)"#,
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

    /// The same for a patch, line by line: a secret hides its own line, and every line keeps its place. A private key
    /// ends where its lines do, so code that only names one ("-----BEGIN PRIVATE KEY-----" in a test) hides nothing else.
    package static func redactPatch(_ patch: String) -> String {
        var inKey = false
        // By bytes: to Swift, a Windows line end is one character and no "\n".
        return patch.utf8.split(separator: 10, omittingEmptySubsequences: false).map { raw -> String in
            let line = String(Substring(raw))
            if inKey {
                let body = line.dropFirst()
                if body.allSatisfy(\.isWhitespace), !line.isEmpty { return line }
                let isKey = !line.isEmpty && "+- ".contains(line.first!)
                    && body.range(of: #"^\s*["']?(?:[A-Za-z0-9+/=]*|(?:Proc-Type|DEK-Info): .*)(?:\\n)?["']?[\s,+\\;]*$"#, options: .regularExpression) != nil
                if isKey { return String(line.prefix(1)) + "[REDACTED]" }
                inKey = false
            }
            guard let begin = line.range(of: #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, options: .regularExpression) else { return redact(line) }
            inKey = line.range(of: "-----END ", range: begin.upperBound..<line.endIndex) == nil
            // All of it on this one line, its line ends written out.
            let rest = line[begin.upperBound...].replacingOccurrences(of: #"[A-Za-z0-9+/=\\]{16,}"#, with: "[REDACTED]", options: .regularExpression)
            return redact(String(line[..<begin.lowerBound])) + line[begin] + rest
        }.joined(separator: "\n")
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
        // Written by the agent's own program, not by the person: its instructions, a command's output, a caveat.
        if text.hasPrefix("# AGENTS.md") || text.range(of: #"^<[A-Za-z][\w\-]*[>\s]"#, options: .regularExpression) != nil { return nil }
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

    /// How one command in a line is tied to the next.
    private enum Joint { case and, or, pipe, sequence, background, end }

    /// What a shell reads of several lines, as one: a line end between commands is `;`, one inside quotes a space. What
    /// a here-document holds is text, not commands, and is left out, as comments are.
    package static func oneLine(_ raw: String) -> String {
        guard raw.contains(where: \.isNewline) else { return raw }
        var out = "", quote: Character?, documents: [String] = []
        let chars = Array(raw)
        var i = 0
        func endLine() {
            while out.last?.isWhitespace == true { out.removeLast() }
            let goesOn = out.isEmpty || ";&|{(".contains(out.last!)
                || ["then", "do", "else"].contains(out.split(whereSeparator: { $0.isWhitespace || $0 == ";" }).last.map(String.init) ?? "")
            out += goesOn ? " " : "; "
        }
        while i < chars.count {
            let c = chars[i], next = i + 1 < chars.count ? chars[i + 1] : nil
            i += 1
            if c == "\\", quote != "'", let next {
                if next.isNewline { out.append(" ") } else { out.append(c); out.append(next) }
                i += 1
            } else if let open = quote {
                out.append(c.isNewline ? " " : c)
                if c == open { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
                out.append(c)
            } else if c == "#", out.isEmpty || out.last?.isWhitespace == true {
                while i < chars.count, !chars[i].isNewline { i += 1 }
            } else if c == "<", next == "<", i + 1 < chars.count, chars[i + 1] != "<", out.last != "<" {
                // `<<EOF`, `<<-EOF`, `<<'EOF'`: its text starts on the next line.
                out += "<<"
                i += 1
                if i < chars.count, chars[i] == "-" { out.append("-"); i += 1 }
                while i < chars.count, chars[i] == " " { i += 1 }
                var word = ""
                while i < chars.count, !chars[i].isWhitespace, !";&|)<>".contains(chars[i]) { word.append(chars[i]); i += 1 }
                out += word
                let name = word.filter { !"'\"\\".contains($0) }
                if !name.isEmpty { documents.append(name) }
            } else if c.isNewline {
                for name in documents {
                    while i < chars.count {
                        let end = chars[i...].firstIndex(where: \.isNewline) ?? chars.count
                        let line = String(chars[i..<end]).trimmingCharacters(in: .whitespaces)
                        i = min(end + 1, chars.count)
                        if line == name { break }
                    }
                }
                documents = []
                endLine()
            } else {
                out.append(c)
            }
        }
        while let last = out.last, last.isWhitespace || last == ";" { out.removeLast() }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// The commands of a shell line, and what follows each. Nil when a quote is left open.
    private static func commands(in raw: String) -> [(text: String, joint: Joint)]? {
        let line = oneLine(raw)
        var out: [(text: String, joint: Joint)] = []
        var current = "", quote: Character?
        let chars = Array(line)
        var i = 0
        func close(_ joint: Joint) {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^(?:(?:then|do|else|\{)\s+)+"#, with: "", options: .regularExpression)
            current = ""
            if !text.isEmpty { out.append((text, joint)) } else if joint == .background, !out.isEmpty { out[out.count - 1].joint = joint }
        }
        while i < chars.count {
            let c = chars[i], next = i + 1 < chars.count ? chars[i + 1] : nil
            if let open = quote {
                current.append(c)
                if c == "\\", open == "\"", let next {
                    current.append(next)
                    i += 1
                } else if c == open { quote = nil }
            } else if c == "\\" {
                if let next, !next.isNewline { current.append(c); current.append(next) }
                i += 1
            } else if c == "'" || c == "\"" {
                quote = c
                current.append(c)
            } else if c == "#", current.isEmpty || current.last?.isWhitespace == true {
                while i + 1 < chars.count, !chars[i + 1].isNewline { i += 1 }
            } else if c == "&", next == "&" {
                close(.and)
                i += 1
            } else if c == "|", next == "|" {
                close(.or)
                i += 1
            } else if c == "|" {
                close(.pipe)
                if next == "&" { i += 1 }
            } else if c == "&", next != ">", current.last != ">", current.last != "<" {
                close(.background)
            } else if c == ";" || c.isNewline {
                close(.sequence)
            } else {
                current.append(c)
            }
            i += 1
        }
        guard quote == nil else { return nil }
        close(.end)
        return out
    }

    /// Commands that only make ready for the next one: when the line fails, it was not by them.
    private static let preparing: Set<String> = ["cd", "pushd", "export", "set", "source", ".", "mkdir", "rm", "echo", "true", "clear", "sleep"]

    /// Pure output formatters / pagers that do not fail on normal output (unlike `grep`, which exits 1 on 0 matches).
    private static let passthroughPipeCommands: Set<String> = [
        "tee", "cat", "tail", "head", "sed", "awk", "xcbeautify", "col", "tr", "cut", "sort", "uniq", "wc",
    ]

    /// Whether `tool` is a shell execution tool that runs command lines.
    package static func isShellTool(_ tool: String?) -> Bool {
        let lowerTool = (tool ?? "").lowercased()
        let shellTools: Set<String> = [
            "bash", "shell", "sh", "exec_command", "run_command", "terminal", "execute", "powershell",
        ]
        return shellTools.contains(lowerTool) || lowerTool.contains("bash") || lowerTool.contains("shell")
    }

    /// Whether how a whole line ended says how the check in it did. A pipe, `||`, `;` and `&` after it put another
    /// command's end in place of its own, and a line that failed may have failed elsewhere.
    package static func exitSpeaks(for line: String, isError: Bool) -> Bool {
        guard let commands = commands(in: line) else { return false }
        func matchedLabel(_ text: String) -> String? {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return compiled.first { $0.regex.firstMatch(in: text, options: .anchored, range: range) != nil }?.label
        }
        guard let chosen = compiled.first(where: { item in
            commands.contains { cmd in
                let range = NSRange(cmd.text.startIndex..<cmd.text.endIndex, in: cmd.text)
                return item.regex.firstMatch(in: cmd.text, options: .anchored, range: range) != nil
            }
        }),
            let at = commands.lastIndex(where: { cmd in
                let range = NSRange(cmd.text.startIndex..<cmd.text.endIndex, in: cmd.text)
                return chosen.regex.firstMatch(in: cmd.text, options: .anchored, range: range) != nil
            })
        else { return false }

        let before = commands[..<at]
        var stopsAtError = false
        var keepsPipeError = false
        for cmd in before {
            let tokens = cmd.text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.first == "set" else { continue }
            var i = 1
            while i < tokens.count {
                let tok = tokens[i]
                if tok == "-o", i + 1 < tokens.count {
                    if tokens[i + 1] == "pipefail" { keepsPipeError = true }
                    if tokens[i + 1] == "errexit" { stopsAtError = true }
                    i += 2
                    continue
                } else if tok == "+o", i + 1 < tokens.count {
                    if tokens[i + 1] == "pipefail" { keepsPipeError = false }
                    if tokens[i + 1] == "errexit" { stopsAtError = false }
                    i += 2
                    continue
                } else if tok.hasPrefix("-"), !tok.hasPrefix("--") {
                    if tok.dropFirst().contains("e") { stopsAtError = true }
                } else if tok.hasPrefix("+"), !tok.hasPrefix("++") {
                    if tok.dropFirst().contains("e") { stopsAtError = false }
                }
                i += 1
            }
        }

        for index in at..<commands.count {
            let last = index == commands.count - 1
            switch commands[index].joint {
            case .end: break
            case .background, .or: return false
            case .pipe: if !keepsPipeError { return false }
            case .and: break
            case .sequence: if !last && !stopsAtError { return false }
            }
            if isError, index > at {
                if commands[index - 1].joint == .pipe {
                    let pipeName = commands[index].text.split(whereSeparator: \.isWhitespace).first.map {
                        ($0 as NSString).lastPathComponent
                    } ?? ""
                    if !passthroughPipeCommands.contains(pipeName) { return false }
                } else {
                    // Any distinct command after `at` (even another check like `eslint`) may have caused the failure.
                    let label = matchedLabel(commands[index].text)
                    if label != chosen.label { return false }
                }
            }
        }
        guard isError else { return true }
        for command in before.reversed() {
            guard command.joint == .and || (command.joint == .sequence && stopsAtError) else { break }
            let name = command.text.split(separator: " ").first.map(String.init) ?? ""
            guard preparing.contains(name) || matchedLabel(command.text) != nil else { return false }
        }
        return true
    }

    /// A test that failed is not made good by a build that passed, nor by another check whose end is not known. Run
    /// again itself, it may have passed since: then nothing is known of it, and "failed" is no longer so.
    package static func replaces(_ new: VerificationSignal, _ old: VerificationSignal?) -> Bool {
        guard let old, old.status == .failed, new.status != .failed else { return true }
        if new.command == old.command { return true }
        if new.status == .ran { return false }
        func isTest(_ signal: VerificationSignal) -> Bool {
            signal.command.contains("test") || ["vitest", "jest", "gates"].contains(signal.command)
        }
        return isTest(new) && (isTest(old) || ["swift build", "cargo check", "tsc"].contains(old.command))
    }

    /// Detects test / build / lint shell commands at actual command positions. Passed or failed is said only when
    /// the exit code is known and speaks for the check itself (`exitSpeaks`).
    package static func detect(
        tool: String?,
        target: String,
        isError: Bool,
        exitCodeKnown: Bool = true,
        errorExcerpt: String? = nil,
        nowMs: Int64
    ) -> VerificationSignal? {
        guard isShellTool(tool) else { return nil }
        let cleanTarget = ContentSanitizer.flatten(target, maxChars: 180)
        guard !cleanTarget.isEmpty else { return nil }
        // A command as the shell sees it: words inside quotes only look like one.
        let parts = commands(in: target)?.map(\.text)
        for item in compiled {
            let found = parts.map { $0.contains { part in
                item.regex.firstMatch(in: part, options: .anchored, range: NSRange(part.startIndex..<part.endIndex, in: part)) != nil
            } } ?? (item.regex.firstMatch(in: cleanTarget, range: NSRange(cleanTarget.startIndex..<cleanTarget.endIndex, in: cleanTarget)) != nil)
            if found {
                let status: VerificationStatus
                if !exitCodeKnown || !exitSpeaks(for: target, isError: isError) {
                    status = .ran
                } else {
                    status = isError ? .failed : .passed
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
