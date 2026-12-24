import Foundation

/// What an agent said as its turn ended: how much of it a line keeps, and
/// how it is shown. The start says what was done and the end says what is
/// left ("two tests still fail — shall I look?"), so a long one loses its
/// middle, never its end. Pure.
package enum TurnWords {
    /// The most a line keeps, in UTF-8 bytes. Well inside a line
    /// (`EventLog.maxLineBytes`), escapes included.
    package static let maxBytes = 2_048
    /// Of a cut one, what the start gets; the end gets the rest.
    static let headBytes = 700
    /// Where the middle was.
    package static let gap = "…"

    // MARK: - Kept

    /// The words as a line keeps them: credentials redacted from the whole
    /// first, line breaks `\n` alone, tabs spaces, no trailing space, at
    /// most one blank line in a row, at most `maxBytes`.
    package static func clean(_ raw: String) -> String {
        var lines: [String] = []
        for part in ContentSanitizer.redact(raw).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = spaced(part)
            while let last = line.last, last.isWhitespace { line.removeLast() }
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return bounded(lines.joined(separator: "\n"))
    }

    private static func spaced(_ text: Substring) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            out.append(AttentionProtocol.breakingScalars.contains(scalar) || scalar.value == 0 ? " " : scalar)
        }
        return String(out)
    }

    private static func bounded(_ text: String) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let joint = "\n" + gap + "\n"
        let head = prefix(text, bytes: headBytes)
        let tail = suffix(text, bytes: maxBytes - headBytes - joint.utf8.count)
        return head.trimmingCharacters(in: .whitespacesAndNewlines) + joint + tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whole characters, ending at a space or a line break when one is near.
    private static func prefix(_ text: String, bytes: Int) -> String {
        var out = "", used = 0
        for character in text {
            used += character.utf8.count
            if used > bytes { break }
            out.append(character)
        }
        if let stop = out.lastIndex(where: \.isWhitespace), out.distance(from: stop, to: out.endIndex) < 40 {
            out = String(out[..<stop])
        }
        return out
    }

    private static func suffix(_ text: String, bytes: Int) -> String {
        var kept: [Character] = [], used = 0
        for character in text.reversed() {
            used += character.utf8.count
            if used > bytes { break }
            kept.append(character)
        }
        var out = String(kept.reversed())
        if let start = out.firstIndex(where: \.isWhitespace), out.distance(from: out.startIndex, to: start) < 40 {
            out = String(out[start...])
        }
        return out
    }

    // MARK: - Shown

    /// The words without their Markdown marks: headings, bold, code and
    /// links read as plain text, a list item starts with a dot. What cannot
    /// be read as a mark stays as written.
    package static func plain(_ words: String) -> String {
        var lines: [String] = []
        var fenced = false
        for raw in words.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let bare = raw.trimmingCharacters(in: .whitespaces)
            if bare.hasPrefix("```") {
                fenced.toggle()
                continue
            }
            lines.append(fenced ? raw : unmarked(raw))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unmarked(_ raw: String) -> String {
        var line = raw
        func replace(_ pattern: String, _ template: String) {
            line = line.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        replace(#"^\s{0,3}#{1,6}\s+"#, "")
        replace(#"^(\s*)[-*+]\s+"#, "$1• ")
        replace(#"!?\[([^\]\n]+)\]\([^)\s]+\)"#, "$1")
        replace(#"\*\*(\S(?:[^*]*\S)?)\*\*"#, "$1")
        replace(#"`([^`\n]+)`"#, "$1")
        return line
    }

    /// The first line that says something: a heading only when nothing
    /// follows it.
    package static func opening(_ words: String) -> String {
        var heading = "", fenced = false
        for raw in words.split(separator: "\n").map(String.init) {
            let bare = raw.trimmingCharacters(in: .whitespaces)
            if bare.hasPrefix("```") {
                fenced.toggle()
                continue
            }
            let text = plain(raw)
            if text.isEmpty { continue }
            let isHeading = !fenced && (bare.hasPrefix("#") || (bare.hasPrefix("**") && bare.hasSuffix("**")))
            if !isHeading { return text }
            if heading.isEmpty { heading = text }
        }
        return heading
    }

    /// The last line, when it is not the first: where what is left, or what
    /// is asked, is said. Cut from its front — its end is the point.
    package static func closing(_ words: String, limit: Int) -> String {
        let lines = plain(words).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let last = lines.last, last != opening(words) else { return "" }
        guard last.count > limit else { return last }
        var tail = String(last.suffix(limit - 1))
        if let space = tail.firstIndex(of: " "), tail.distance(from: tail.startIndex, to: space) < 20 {
            tail = String(tail[tail.index(after: space)...])
        }
        return gap + tail
    }

    /// The words cut to what a card shows closed: its first lines and its
    /// last ones; nil when all of it fits. A line of `cells` cells wraps.
    package static func folded(_ plain: String, cells: Int = 54, lines budget: Int = 6) -> String? {
        let lines = plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
        func rows(_ line: String) -> Int { max(1, (GlanceTitle.cells(line) + cells - 1) / cells) }
        let blanks = plain.split(separator: "\n", omittingEmptySubsequences: false).filter(\.isEmpty).count
        guard lines.reduce(blanks, { $0 + rows($1) }) > budget else { return nil }
        let end = cut(lines[lines.count - 1], cells: cells * 3, fromFront: true)
        if lines.count == 1 {
            return cut(lines[0], cells: cells * 3, fromFront: false)
                + "\n" + cut(lines[0], cells: cells * 2, fromFront: true)
        }
        var head = [cut(lines[0], cells: cells * 2, fromFront: false)]
        var left = budget - rows(head[0]) - rows(end)
        for line in lines.dropFirst().dropLast() {
            // One row is the gap's, unless nothing is left out.
            guard rows(line) < left else { break }
            head.append(line)
            left -= rows(line)
        }
        let skipped = head.count + 1 < lines.count
        return (head + (skipped ? [gap] : []) + [end]).joined(separator: "\n")
    }

    /// `text` in at most `cells` cells, a wide character two.
    private static func cut(_ text: String, cells: Int, fromFront: Bool) -> String {
        guard GlanceTitle.cells(text) > cells else { return text }
        var kept: [Character] = [], used = 1
        for character in fromFront ? Array(text.reversed()) : Array(text) {
            used += GlanceTitle.cells(String(character))
            if used > cells { break }
            kept.append(character)
        }
        return fromFront ? gap + String(kept.reversed()) : String(kept) + gap
    }

    // MARK: - On a line

    /// A message as the last column holds it: a line break is `\n`, a
    /// backslash `\\`, so a record stays one line whatever was said.
    package static func escape(_ message: String) -> String {
        guard message.contains(where: { $0 == "\\" || $0.isNewline }) else { return message }
        var out = ""
        for character in message {
            if character == "\\" { out += "\\\\" } else if character.isNewline { out += "\\n" } else { out.append(character) }
        }
        return out
    }

    package static func unescape(_ field: String) -> String {
        guard field.contains("\\") else { return field }
        var out = ""
        var escaping = false
        for character in field {
            if escaping {
                out += character == "n" ? "\n" : character == "\\" ? "\\" : "\\" + String(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                out.append(character)
            }
        }
        return escaping ? out + "\\" : out
    }
}
