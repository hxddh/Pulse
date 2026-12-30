import Foundation

/// Adds hooks to a settings file, and takes them out again, by changing only the bytes they stand in. Comments, key
/// order, spacing and the way numbers are written stay as the person left them; `JSONSerialization` keeps none of it.
package enum JSONSplice {
    /// A value in the order it is written.
    package indirect enum Value {
        case string(String), int(Int), bool(Bool), array([Value]), object([(String, Value)])

        var line: String {
            switch self {
            case .array(let values): "[" + values.map(\.line).joined(separator: ", ") + "]"
            case .object(let members): "{" + members.map { JSONSplice.quoted($0) + ": " + $1.line }.joined(separator: ", ") + "}"
            default: text(indent: "", unit: "")
            }
        }

        func text(indent: String, unit: String) -> String {
            let inner = indent + unit
            switch self {
            case .string(let string): return JSONSplice.quoted(string)
            case .int(let int): return String(int)
            case .bool(let bool): return bool ? "true" : "false"
            case .array(let values):
                guard !values.isEmpty else { return "[]" }
                return "[\n" + values.map { inner + $0.text(indent: inner, unit: unit) }.joined(separator: ",\n") + "\n\(indent)]"
            case .object(let members):
                guard !members.isEmpty else { return "{}" }
                return "{\n" + members.map { "\(inner)\(JSONSplice.quoted($0)): " + $1.text(indent: inner, unit: unit) }
                    .joined(separator: ",\n") + "\n\(indent)}"
            }
        }
    }

    /// `text` with each event's entry put after the ones already there. No text makes a file of its own.
    package static func adding(_ entries: [(event: String, entry: Value)], version: Bool, to text: String) throws -> String {
        var file = try File(text)
        if version, try file.members(at: file.root).allSatisfy({ $0.key != "version" }) {
            try file.append(.int(1), key: "version", to: file.root)
        }
        for (event, entry) in entries {
            if let hooks = try file.member("hooks", of: file.root) {
                guard file.bytes[hooks.value.lowerBound] == UInt8(ascii: "{") else { throw JSONPatcher.PatchError.hooksNotObject }
                if let list = try file.member(event, of: hooks.value.lowerBound) {
                    guard file.bytes[list.value.lowerBound] == UInt8(ascii: "[") else { throw JSONPatcher.PatchError.hooksNotObject }
                    try file.append(entry, key: nil, to: list.value.lowerBound)
                } else {
                    try file.append(.array([entry]), key: event, to: hooks.value.lowerBound)
                }
            } else {
                try file.append(.object([(event, .array([entry]))]), key: "hooks", to: file.root)
            }
        }
        return file.text
    }

    /// `text` without the entries whose command is Pulse's, and without what they leave empty.
    package static func removingPulse(from text: String) throws -> String {
        var file = try File(text)
        while let target = try file.firstPulse() { try file.remove(target.item, from: target.container) }
        return file.text
    }

    /// `text` without one member of its root object.
    package static func removing(_ key: String, from text: String) throws -> String {
        var file = try File(text)
        guard let member = try file.member(key, of: file.root) else { return text }
        try file.remove(member.range, from: file.root)
        return file.text
    }

    static func quoted(_ string: String) -> String {
        (try? JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    // MARK: - Reading

    private struct Member {
        var key: String
        var start: Int
        var value: Range<Int>
        var range: Range<Int> { start..<value.upperBound }
    }

    /// The bytes, and where things are in them. Follows comments and trailing commas; throws on anything else.
    private struct File {
        var bytes: [UInt8]
        /// The root object's `{`.
        var root = 0
        private let unit: String
        private let bom: String
        private let crlf: Bool

        var text: String { bom + String(decoding: bytes, as: UTF8.self) }

        init(_ raw: String) throws {
            let (bom, body) = JSONPatcher.splitBOM(raw)
            self.bom = bom
            crlf = body.contains("\r\n")
            // Nothing in it yet, or only a comment.
            let blank = JSONPatcher.stripJSONC(body).allSatisfy(\.isWhitespace)
            bytes = Array((blank ? body + (body.isEmpty || body.hasSuffix("\n") ? "" : "\n") + "{\n}\n" : body).utf8)
            unit = Self.indentUnit(bytes)
            root = try skip(0)
            guard root < bytes.count, bytes[root] == UInt8(ascii: "{") else { throw JSONPatcher.PatchError.rootNotObject }
        }

        /// The next byte that is neither space nor comment.
        func skip(_ from: Int) throws -> Int {
            var i = from
            while i < bytes.count {
                if Self.isSpace(bytes[i]) {
                    i += 1
                } else if bytes[i] == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "/") {
                    while i < bytes.count, bytes[i] != 0x0A, bytes[i] != 0x0D { i += 1 }
                } else if bytes[i] == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "*") {
                    i += 2
                    while i + 1 < bytes.count, !(bytes[i] == UInt8(ascii: "*") && bytes[i + 1] == UInt8(ascii: "/")) { i += 1 }
                    guard i + 1 < bytes.count else { throw JSONPatcher.PatchError.invalidJSON }
                    i += 2
                } else {
                    break
                }
            }
            return i
        }

        private func stringEnd(_ start: Int) throws -> Int {
            guard start < bytes.count, bytes[start] == UInt8(ascii: "\"") else { throw JSONPatcher.PatchError.invalidJSON }
            var i = start + 1
            while i < bytes.count, bytes[i] != UInt8(ascii: "\"") { i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1 }
            guard i < bytes.count else { throw JSONPatcher.PatchError.invalidJSON }
            return i + 1
        }

        func string(_ start: Int) throws -> String {
            guard let text = try JSONSerialization.jsonObject(with: Data(bytes[start..<stringEnd(start)]), options: .fragmentsAllowed) as? String
            else { throw JSONPatcher.PatchError.invalidJSON }
            return text
        }

        private func valueEnd(_ start: Int) throws -> Int {
            guard start < bytes.count else { throw JSONPatcher.PatchError.invalidJSON }
            switch bytes[start] {
            case UInt8(ascii: "\""): return try stringEnd(start)
            case UInt8(ascii: "{"), UInt8(ascii: "["): return try contents(start).close + 1
            default:
                var i = start
                while i < bytes.count, !Self.isSpace(bytes[i]), !",]}/".utf8.contains(bytes[i]) { i += 1 }
                guard i > start else { throw JSONPatcher.PatchError.invalidJSON }
                return i
            }
        }

        /// What is in the object or list that opens at `open`, each with its key if it has one.
        func contents(_ open: Int) throws -> (items: [(start: Int, value: Range<Int>)], close: Int, comma: Int?) {
            let isObject = bytes[open] == UInt8(ascii: "{"), end = UInt8(ascii: isObject ? "}" : "]")
            var items: [(start: Int, value: Range<Int>)] = [], comma: Int?
            var i = try skip(open + 1)
            while i < bytes.count, bytes[i] != end {
                guard items.isEmpty || comma != nil else { throw JSONPatcher.PatchError.invalidJSON }
                let start = i
                if isObject {
                    i = try skip(stringEnd(i))
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw JSONPatcher.PatchError.invalidJSON }
                    i = try skip(i + 1)
                }
                let value = try i..<valueEnd(i)
                items.append((start, value))
                i = try skip(value.upperBound)
                comma = nil
                if i < bytes.count, bytes[i] == UInt8(ascii: ",") {
                    comma = i
                    i = try skip(i + 1)
                }
            }
            guard i < bytes.count else { throw JSONPatcher.PatchError.invalidJSON }
            return (items, i, comma)
        }

        func members(at open: Int) throws -> [Member] {
            guard bytes[open] == UInt8(ascii: "{") else { return [] }
            return try contents(open).items.map { Member(key: try string($0.start), start: $0.start, value: $0.value) }
        }

        func member(_ key: String, of open: Int) throws -> Member? {
            try members(at: open).last { $0.key == key }
        }

        /// The first thing that is Pulse's alone: a handler, the group it is the only one in, the event, or all of `hooks`.
        func firstPulse() throws -> (item: Range<Int>, container: Int)? {
            guard let hooks = try member("hooks", of: root) else { return nil }
            func isPulse(_ open: Int) throws -> Bool {
                guard let command = try member("command", of: open), bytes[command.value.lowerBound] == UInt8(ascii: "\"") else { return false }
                return try JSONPatcher.isPulseCommand(string(command.value.lowerBound))
            }
            func list(_ range: Range<Int>) throws -> [Range<Int>]? {
                bytes[range.lowerBound] == UInt8(ascii: "[") ? try contents(range.lowerBound).items.map(\.value) : nil
            }
            let events = try members(at: hooks.value.lowerBound)
            for event in events {
                guard let groups = try list(event.value) else { continue }
                for group in groups {
                    var found: (item: Range<Int>, container: Int)?
                    if let inner = try member("hooks", of: group.lowerBound), let handlers = try list(inner.value) {
                        guard let own = try handlers.first(where: { try isPulse($0.lowerBound) }) else { continue }
                        found = handlers.count == 1 ? nil : (own, inner.value.lowerBound)
                    } else if try !isPulse(group.lowerBound) {
                        continue
                    }
                    if let found { return found }
                    if groups.count > 1 { return (group, event.value.lowerBound) }
                    return events.count > 1 ? (event.range, hooks.value.lowerBound) : (hooks.range, root)
                }
            }
            return nil
        }

        // MARK: - Writing

        mutating func append(_ value: Value, key: String?, to open: Int) throws {
            let (items, close, comma) = try contents(open)
            let outer = lineIndent(at: open)
            let indent = items.last.flatMap { ownLineIndent(at: $0.start) } ?? outer + unit
            let name = key.map { JSONSplice.quoted($0) + ": " } ?? ""
            // After whatever stands last in there, a comment too. A comma after the last one stays the custom.
            var end = close
            while Self.isSpace(bytes[end - 1]) { end -= 1 }
            // A list on one line stays on one line; the whole file does not.
            if open != root, let last = items.last, !bytes[open..<close].contains(0x0A) {
                replace(end..<end, with: " " + name + value.line)
                if comma == nil { replace(last.value.upperBound..<last.value.upperBound, with: ",") }
                return
            }
            let added = "\n" + indent + name + value.text(indent: indent, unit: unit) + (comma == nil ? "" : ",")
            let closesItsLine = bytes[end..<close].contains(0x0A)
            replace(end..<(closesItsLine ? end : close), with: added + (closesItsLine ? "" : "\n" + outer))
            if let last = items.last, comma == nil { replace(last.value.upperBound..<last.value.upperBound, with: ",") }
        }

        mutating func remove(_ item: Range<Int>, from open: Int) throws {
            let (items, _, trailing) = try contents(open)
            guard let index = items.firstIndex(where: { $0.value.upperBound == item.upperBound }) else { return }
            // One comma goes with it: its own, or for the last one the comma before it.
            var comma: Int?
            if index < items.count - 1 {
                comma = try skip(item.upperBound)
            } else if let trailing {
                comma = trailing
            } else if index > 0 {
                comma = try skip(items[index - 1].value.upperBound)
            }
            var start = item.lowerBound, end = item.upperBound
            if comma == end {
                end += 1
                comma = nil
            }
            // Its line goes with it when nothing else is on it.
            var after = end
            while after < bytes.count, bytes[after] == 0x20 || bytes[after] == 0x09 { after += 1 }
            var before = start
            while before > open + 1, Self.isSpace(bytes[before - 1]) { before -= 1 }
            let inline = !bytes[before..<start].contains(0x0A)
            if inline || after == bytes.count || bytes[after] == 0x0A || bytes[after] == 0x0D { start = before }
            if inline, index == 0, items.count > 1 {
                end = after
                if comma == end {
                    end += 1
                    comma = nil
                    while end < bytes.count, bytes[end] == 0x20 || bytes[end] == 0x09 { end += 1 }
                }
            }
            if let comma, comma > end { bytes.remove(at: comma) }
            bytes.removeSubrange(start..<end)
            if let comma, comma < start { bytes.remove(at: comma) }
        }

        private mutating func replace(_ range: Range<Int>, with text: String) {
            bytes.replaceSubrange(range, with: Array((crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text).utf8))
        }

        private static func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }

        /// The indentation of the line this is on.
        private func lineIndent(at offset: Int) -> String {
            let start = bytes[..<offset].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
            return String(decoding: bytes[start...].prefix { $0 == 0x20 || $0 == 0x09 }, as: UTF8.self)
        }

        /// The same, when this is the first thing on its line.
        private func ownLineIndent(at offset: Int) -> String? {
            let start = bytes[..<offset].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
            let indent = bytes[start..<offset]
            return start > 0 && indent.allSatisfy { $0 == 0x20 || $0 == 0x09 } ? String(decoding: indent, as: UTF8.self) : nil
        }

        /// One step of the file's own indentation: that of its first indented line.
        private static func indentUnit(_ bytes: [UInt8]) -> String {
            for line in bytes.split(separator: 0x0A).dropFirst() {
                let lead = line.prefix { $0 == 0x20 || $0 == 0x09 }
                if !lead.isEmpty, lead.count < line.count, line[line.startIndex + lead.count] != 0x0D {
                    return String(decoding: lead, as: UTF8.self)
                }
            }
            return "  "
        }
    }
}
