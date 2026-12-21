import Foundation

/// Removes credential-shaped content before it reaches any user-visible
/// surface. What an agent's hook sends is untrusted input: a prompt, tool target, or
/// waiting message may contain a secret even when Pulse only intends to show a
/// short title.
package enum ContentSanitizer {
    package static let replacement = "••••"

    private struct Rule {
        package let expression: NSRegularExpression
        package let replacement: String

        package init?(_ pattern: String, replacement: String = ContentSanitizer.replacement) {
            guard let expression = try? NSRegularExpression(
                pattern: pattern,
                options: [.caseInsensitive]
            ) else { return nil }
            self.expression = expression
            self.replacement = replacement
        }
    }

    private static let rules: [Rule] = [
        // Common provider and service tokens.
        Rule(#"\bsk-(?:proj-)?[A-Za-z0-9_-]{12,}\b"#),
        Rule(#"\b(?:sk|rk)_live_[A-Za-z0-9]{16,}\b"#),
        Rule(#"\bgithub_pat_[A-Za-z0-9_]{12,}\b"#),
        Rule(#"\bgh[pousr]_[A-Za-z0-9_]{12,}\b"#),
        Rule(#"\bxox[a-z]-[A-Za-z0-9-]{12,}\b"#),
        Rule(#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        Rule(#"\bAIza[0-9A-Za-z_-]{30,}\b"#),
        Rule(#"\b(?:npm_[A-Za-z0-9]{20,}|pypi-[A-Za-z0-9_-]{20,}|sbp_[A-Za-z0-9]{20,})\b"#),
        Rule(#"\b(?:glpat-[A-Za-z0-9_-]{16,}|hf_[A-Za-z0-9]{20,}|ya29\.[A-Za-z0-9_-]{20,})"#),
        // Compact JWTs (header.payload.signature).
        Rule(#"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#),
        // Authorization headers and credential assignments retain the label so
        // the surrounding sentence remains understandable.
        Rule(#"\b(Bearer\s+)[A-Za-z0-9._~+/\-=]{8,}"#, replacement: "$1••••"),
        Rule(#"(\bAuthorization:\s*Basic\s+)[A-Za-z0-9+/=]{8,}"#, replacement: "$1••••"),
        // Password variables the generic rule's names miss: PGPASSWORD,
        // MYSQL_PWD.
        Rule(#"(\b(?:PGPASSWORD|MYSQL_PWD|[A-Z][A-Z0-9_]*_PWD)\s*=\s*['"]?)[^\s'";]+"#, replacement: "$1••••"),
        // `curl -u user:secret`, `--user user:secret`.
        Rule(#"((?:^|\s)(?:-u|--user)(?:\s+|=)['"]?[^\s:'"]+:)[^\s'"]+"#, replacement: "$1••••"),
        Rule(
            // Also as the tail of a longer name: AWS_SECRET_ACCESS_KEY=…,
            // DB_PASSWORD=…, GITHUB_TOKEN=….
            #"((?:\b|_)(?:api[_-]?key|access[_-]?key|access[_-]?token|auth[_-]?token|secret|password|passwd|token)\s*[:=]\s*['"]?)[^\s'";,]{6,}"#,
            replacement: "$1••••"
        ),
        // Command-line passwords: `--password hunter2`, `--token=…`, `mysql -pXXXX`.
        Rule(#"(--(?:password|passwd|token|secret|api-key)(?:\s+|=)['"]?)[^\s'"]{4,}"#, replacement: "$1••••"),
        Rule(#"(\bmysql(?:dump)?\b[^\n]*?\s-p)[^\s'"]{4,}"#, replacement: "$1••••"),
        // URL user info (HTTP, database, and broker URIs) and SSH identity paths.
        Rule(#"((?:https?|postgres(?:ql)?|mysql|mariadb|redis|rediss|mongodb(?:\+srv)?|amqps?)://[^/\s:@]*:)[^@\s/]+@"#, replacement: "$1••••@"),
        Rule(#"(\b(?:ssh\s+)?-i\s+)(?:~|/)[^\s'"]+"#, replacement: "$1••••"),
        // Collapse an entire PEM private-key block, not just its header.
        Rule(
            #"-----BEGIN[ A-Z0-9_-]*PRIVATE KEY-----[\s\S]*?-----END[ A-Z0-9_-]*PRIVATE KEY-----"#
        ),
    ].compactMap { $0 }

    package static func redact(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var value = raw
        for rule in rules {
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            value = rule.expression.stringByReplacingMatches(
                in: value,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return value
    }
}
