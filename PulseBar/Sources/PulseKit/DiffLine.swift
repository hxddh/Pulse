import Foundation

/// One line of a turn's changes as a person reads it. What Git writes for itself — `diff --git`, `index`,
/// `---`/`+++`, `@@` counts — becomes the file's name, the place in it, and line numbers.
package struct DiffLine: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        case file, hunk, added, removed, context
        /// The file changed without text to show: binary, renamed, or its permissions only.
        case noText
        case noNewline
    }

    package var kind: Kind
    /// Code keeps its leading mark. A `file` line is the path; a `hunk` line, what it is inside of.
    package var text: String
    /// Where the line is now, or was when it is gone.
    package var number: Int?
    package var path: String

    package static func lines(of patch: String) -> [DiffLine] {
        var out: [DiffLine] = []
        var path = "", fileLine: Int?
        var old = 0, new = 0, oldLeft = 0, newLeft = 0

        func endFile() {
            if let fileLine, fileLine == out.count - 1 { out.append(DiffLine(kind: .noText, text: "", path: path)) }
        }
        func rename(_ name: String) {
            guard let fileLine, !name.isEmpty else { return }
            path = name
            out[fileLine].text = name
            out[fileLine].path = name
        }

        for raw in TurnDiff.lines(of: patch) {
            // The counts say where a hunk ends: a removed "-- comment" reads "--- comment" like a file's own line.
            if oldLeft > 0 || newLeft > 0 || raw.unicodeScalars.first == "\\" {
                let text = raw.unicodeScalars.last == "\r" ? String(Substring(raw.unicodeScalars.dropLast())) : String(raw)
                switch raw.unicodeScalars.first {
                case "+":
                    out.append(DiffLine(kind: .added, text: text, number: new, path: path))
                    new += 1; newLeft -= 1
                case "-":
                    out.append(DiffLine(kind: .removed, text: text, number: old, path: path))
                    old += 1; oldLeft -= 1
                case "\\":
                    out.append(DiffLine(kind: .noNewline, text: "", path: path))
                default:
                    out.append(DiffLine(kind: .context, text: text, number: new, path: path))
                    old += 1; new += 1; oldLeft -= 1; newLeft -= 1
                }
            } else if raw.hasPrefix("diff --git ") {
                endFile()
                path = pathInHeader(raw.dropFirst("diff --git ".count))
                fileLine = out.count
                out.append(DiffLine(kind: .file, text: path, path: path))
            } else if raw.hasPrefix("+++ ") || raw.hasPrefix("--- ") {
                rename(unprefixed(raw.dropFirst(4)))
            } else if raw.hasPrefix("@@ "), let hunk = Hunk(raw) {
                (old, oldLeft, new, newLeft) = (hunk.old, hunk.oldCount, hunk.new, hunk.newCount)
                out.append(DiffLine(kind: .hunk, text: hunk.inside, path: path))
            }
        }
        endFile()
        return out
    }

    private struct Hunk {
        var old: Int, oldCount: Int, new: Int, newCount: Int, inside: String

        init?(_ line: Substring) {
            let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count >= 4, parts[3] == "@@",
                  let old = Self.range(parts[1], "-"), let new = Self.range(parts[2], "+")
            else { return nil }
            (self.old, oldCount) = old
            (self.new, newCount) = new
            inside = parts.count > 4 ? parts[4].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }

        private static func range(_ text: Substring, _ mark: String) -> (Int, Int)? {
            guard text.hasPrefix(mark) else { return nil }
            let numbers = text.dropFirst().split(separator: ",").map { Int($0) }
            guard let start = numbers.first ?? nil else { return nil }
            return (start, numbers.count > 1 ? numbers[1] ?? 1 : 1)
        }
    }

    /// `a/name b/name`: both halves are the same file, so the second half is it whatever spaces it has.
    private static func pathInHeader(_ header: Substring) -> String {
        let half = header.unicodeScalars.count / 2
        return unprefixed(Substring(header.unicodeScalars.suffix(half)))
    }

    private static func unprefixed(_ name: Substring) -> String {
        var name = String(name)
        // Git ends a name that holds spaces with a tab.
        if name.hasSuffix("\t") { name.removeLast() }
        name = unquoted(name)
        return name.hasPrefix("a/") || name.hasPrefix("b/") ? String(name.dropFirst(2)) : ""
    }

    /// The name behind Git's `"b/a\tb"` form.
    private static func unquoted(_ name: String) -> String {
        guard name.count > 1, name.hasPrefix("\""), name.hasSuffix("\"") else { return name }
        let named: [UInt8: UInt8] = [97: 7, 98: 8, 116: 9, 110: 10, 118: 11, 102: 12, 114: 13]
        var bytes: [UInt8] = []
        let source = Array(name.utf8.dropFirst().dropLast())
        var i = 0
        while i < source.count {
            guard source[i] == 92, i + 1 < source.count else { bytes.append(source[i]); i += 1; continue }
            if i + 3 < source.count, let value = UInt8(String(decoding: source[(i + 1)...(i + 3)], as: UTF8.self), radix: 8) {
                bytes.append(value)
                i += 4
            } else {
                bytes.append(named[source[i + 1]] ?? source[i + 1])
                i += 2
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
