import Foundation

/// JSONC-aware, BOM/CRLF-preserving JSON patcher for vendor hook config files.
/// Handles `//` line comments, `/* */` block comments, and trailing commas in hand-edited settings files
/// while preserving user keys and formatting cleanly.
package enum JSONPatcher {
    package enum PatchError: Error, Equatable, Sendable {
        case invalidJSON
        case rootNotObject
        case hooksNotObject
    }

    /// Strips UTF-8 BOM if present, returning `(bom, body)`.
    package static func splitBOM(_ text: String) -> (bom: String, body: String) {
        if text.hasPrefix("\u{FEFF}") {
            return ("\u{FEFF}", String(text.dropFirst()))
        }
        return ("", text)
    }

    /// Strips JSONC comments (`//`, `/* */`) and trailing commas outside string literals
    /// so `JSONSerialization` can safely parse hand-edited settings files.
    package static func stripJSONC(_ raw: String) -> String {
        let (_, body) = splitBOM(raw)
        let chars = Array(body.unicodeScalars)
        var out: [UnicodeScalar] = []
        out.reserveCapacity(chars.count)

        var i = 0
        var inString = false
        var escaped = false

        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                out.append(c)
                i += 1
                continue
            }

            // Line comment //
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                i += 2
                while i < chars.count && chars[i] != "\n" && chars[i] != "\r" {
                    i += 1
                }
                continue
            }

            // Block comment /* ... */
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") {
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                i += 2
                continue
            }

            out.append(c)
            i += 1
        }

        // Remove trailing commas before `}` or `]` outside strings.
        var cleaned: [UnicodeScalar] = []
        cleaned.reserveCapacity(out.count)
        inString = false
        escaped = false
        var j = 0
        while j < out.count {
            let c = out[j]
            if inString {
                cleaned.append(c)
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                j += 1
                continue
            }
            if c == "\"" {
                inString = true
                cleaned.append(c)
                j += 1
                continue
            }
            if c == "," {
                var k = j + 1
                while k < out.count && (out[k] == " " || out[k] == "\t" || out[k] == "\n" || out[k] == "\r") {
                    k += 1
                }
                if k < out.count && (out[k] == "}" || out[k] == "]") {
                    j += 1
                    continue
                }
            }
            cleaned.append(c)
            j += 1
        }

        return String(String.UnicodeScalarView(cleaned))
    }

    package static func parseObject(_ raw: String) throws -> [String: Any] {
        let stripped = stripJSONC(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.isEmpty { return [:] }
        guard let data = stripped.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data)
        else {
            throw PatchError.invalidJSON
        }
        guard let obj = parsed as? [String: Any] else {
            throw PatchError.rootNotObject
        }
        return obj
    }

    /// Quotes a filesystem path safely for POSIX `/bin/sh` execution.
    package static func shellQuote(_ path: String) -> String {
        if path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-:".contains($0)) }) {
            return path
        }
        // Single-quote escaping handles spaces, `$`, backticks, `"`, `!`, and `'` cleanly.
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Extracts the launcher executable path from a Pulse hook command string.
    /// Properly unquotes shell-quoted paths including usernames containing apostrophes (e.g. `O'Brien`).
    package static func extractPulseLauncherPath(from command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let token = firstShellToken(trimmed)
        guard token == "pulse-hook" || token.hasSuffix("/pulse-hook") else { return nil }
        return token
    }

    package static func isPulseCommand(_ command: String) -> Bool {
        extractPulseLauncherPath(from: command) != nil
    }

    private static func firstShellToken(_ command: String) -> String {
        var result = ""
        var i = command.startIndex
        enum Quote { case none, single, double }
        var quote: Quote = .none

        while i < command.endIndex {
            let ch = command[i]
            switch quote {
            case .none:
                if ch.isWhitespace { return result }
                if ch == "'" {
                    quote = .single
                } else if ch == "\"" {
                    quote = .double
                } else if ch == "\\" {
                    let next = command.index(after: i)
                    if next < command.endIndex {
                        result.append(command[next])
                        i = next
                    }
                } else {
                    result.append(ch)
                }
            case .single:
                if ch == "'" {
                    quote = .none
                } else {
                    result.append(ch)
                }
            case .double:
                if ch == "\"" {
                    quote = .none
                } else if ch == "\\" {
                    let next = command.index(after: i)
                    if next < command.endIndex {
                        result.append(command[next])
                        i = next
                    }
                } else {
                    result.append(ch)
                }
            }
            i = command.index(after: i)
        }
        return result
    }

    /// Serializes a JSON object deterministically with clean 2-space indentation, keeping BOM & CRLF.
    package static func serialize(
        _ object: [String: Any],
        bom: String = "",
        crlf: Bool = false
    ) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard var text = String(data: data, encoding: .utf8) else {
            throw PatchError.invalidJSON
        }
        text += "\n"
        if crlf {
            text = text.replacingOccurrences(of: "\n", with: "\r\n")
        }
        return bom + text
    }
}
