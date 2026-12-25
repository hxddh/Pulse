import Foundation

/// What a finished turn changed in its repository, as Git tells it — never
/// what the agent says it did. Read once when the turn ends
/// (`GitChanges.measure`) and kept in memory beside the row. Pure.
package struct TurnChanges: Equatable, Sendable {
    package struct File: Equatable, Hashable, Sendable, Identifiable {
        /// Relative to the repository's folder.
        package var path: String
        /// Lines added and removed; nil when Git calls the file binary.
        package var added: Int?
        package var removed: Int?
        /// Some of it is in a commit the turn made.
        package var committed: Bool
        /// Some of it is not in a commit yet.
        package var uncommitted: Bool
        /// Not known to Git yet: its whole text is the change.
        package var untracked: Bool

        package var id: String { path }
        package var name: String { path.split(separator: "/").last.map(String.init) ?? path }

        package init(path: String, added: Int? = nil, removed: Int? = nil, committed: Bool = false, uncommitted: Bool = false, untracked: Bool = false) {
            self.path = path
            self.added = added
            self.removed = removed
            self.committed = committed
            self.uncommitted = uncommitted
            self.untracked = untracked
        }
    }

    /// Another session's agent that changed one of the same files in its own
    /// worktree.
    package struct Clash: Equatable, Hashable, Sendable {
        package var agent: AgentID
        package var path: String

        package init(agent: AgentID, path: String) {
            self.agent = agent
            self.path = path
        }
    }

    /// Two commits to compare; no `to` is the folder as it is.
    package struct Range: Equatable, Hashable, Sendable {
        package var from: String
        package var to: String?

        package init(from: String, to: String? = nil) {
            self.from = from
            self.to = to
        }
    }

    /// The repository (or linked worktree) folder.
    package var root: String
    /// Where each file's lines come from (a file Git does not know yet has
    /// none), oldest first.
    package var ranges: [String: [Range]] = [:]
    package var files: [File]
    /// Agents of other sessions that worked in the same folder during this
    /// turn: Git cannot say whose change is whose.
    package var sharedWith: [AgentID] = []
    package var clashes: [Clash] = []

    package init(
        root: String, files: [File] = [],
        sharedWith: [AgentID] = [], clashes: [Clash] = []
    ) {
        self.root = root
        self.files = files
        self.sharedWith = sharedWith
        self.clashes = clashes
    }

    package var added: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    package var removed: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }

    /// "3 files changed · +120 −34 · not committed", in pieces. `reported`:
    /// how many files the agent's own events named — when Git sees none of
    /// them (ignored, or outside this folder) nothing is claimed.
    package func said(reported: Int, lang: ResolvedLanguage) -> [String] {
        func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }
        guard !files.isEmpty else { return reported == 0 ? [t(.factNoChanges)] : [] }
        var bits = [Self.count(files.count, lang)]
        if added + removed > 0 { bits.append("+\(added) −\(removed)") }
        let open = files.contains(where: \.uncommitted), kept = files.contains(where: \.committed)
        bits.append(t(!open ? .factCommitted : kept ? .factPartlyCommitted : .factUncommitted))
        return bits
    }

    package static func count(_ files: Int, _ lang: ResolvedLanguage) -> String {
        String(format: L10n.t(files == 1 ? .factFile : .factFiles, lang), files)
    }

    /// Who else was at the same files; nil when nobody was.
    package func caution(lang: ResolvedLanguage) -> String? {
        if !sharedWith.isEmpty, !files.isEmpty {
            return String(format: L10n.t(.cautionShared, lang), Self.names(sharedWith, lang))
        }
        guard let first = clashes.first else { return nil }
        let name = first.path.split(separator: "/").last.map(String.init) ?? first.path
        let others = Set(clashes.map(\.path)).count - 1
        let what = others > 0 ? String(format: L10n.t(.cautionMoreFiles, lang), name, others) : name
        return String(format: L10n.t(.cautionClash, lang), Self.names(clashes.map(\.agent), lang), what)
    }

    package static func names(_ agents: [AgentID], _ lang: ResolvedLanguage) -> String {
        var seen = Set<AgentID>()
        return L10n.joinNames(agents.filter { seen.insert($0).inserted }.map(\.displayName), lang)
    }
}

/// Which sessions meet: the same folder now, during a finished turn, or the
/// same file from two worktrees. Pure — folders are given resolved.
package enum TurnOverlap {
    /// One session's stretch of work: a turn going on has no end.
    package struct Work: Equatable, Sendable {
        package var key: SessionKey
        /// The repository folder; "" unknown.
        package var root: String
        package var startMs: Int64
        package var endMs: Int64?

        package init(key: SessionKey, root: String, startMs: Int64, endMs: Int64? = nil) {
            self.key = key
            self.root = root
            self.startMs = startMs
            self.endMs = endMs
        }

        /// The two stretches share a moment. An unknown start proves nothing.
        package func meets(_ other: Work) -> Bool {
            guard startMs > 0, other.startMs > 0 else { return false }
            return startMs <= other.endMs ?? .max && other.startMs <= endMs ?? .max
        }
    }

    /// Agents of the other sessions that worked in `work`'s folder during it.
    package static func shared(_ work: Work, among all: [Work]) -> [AgentID] {
        guard !work.root.isEmpty else { return [] }
        return all.filter { $0.key != work.key && $0.root == work.root && $0.meets(work) }.map(\.key.agent)
    }

    /// Turns going on right now in one folder: each with who else is there.
    package static func together(_ all: [Work]) -> [SessionKey: [AgentID]] {
        let live = all.filter { $0.endMs == nil && !$0.root.isEmpty }
        var out: [SessionKey: [AgentID]] = [:]
        for work in live {
            let others = live.filter { $0.key != work.key && $0.root == work.root }.map(\.key.agent)
            if !others.isEmpty { out[work.key] = others }
        }
        return out
    }

    /// Files both changed, each in its own worktree of one repository.
    package static func clashes(_ mine: TurnChanges, _ others: [(agent: AgentID, changes: TurnChanges)]) -> [TurnChanges.Clash] {
        let paths = Set(mine.files.map(\.path))
        return others.flatMap { other -> [TurnChanges.Clash] in
            guard other.changes.root != mine.root else { return [] }
            return other.changes.files.filter { paths.contains($0.path) }
                .map { TurnChanges.Clash(agent: other.agent, path: $0.path) }
        }
    }
}

/// One file's change as lines to draw. Pure.
package struct FilePatch: Equatable, Sendable {
    package enum Kind: Equatable, Sendable { case context, added, removed, gap }

    package struct Line: Equatable, Sendable {
        package var kind: Kind
        /// The line's number in the new file, or in the old one for a
        /// removed line; nil for a gap.
        package var number: Int?
        package var text: String

        package init(_ kind: Kind, _ number: Int?, _ text: String) {
            self.kind = kind
            self.number = number
            self.text = text
        }
    }

    package var lines: [Line] = []
    /// More lines than the window shows.
    package var cut = false

    package static let maxLines = 3_000
    /// A minified file is one line of a megabyte: never laid out whole.
    package static let maxLineLength = 1_000

    package init(lines: [Line] = [], cut: Bool = false) {
        self.lines = lines
        self.cut = cut
    }

    /// Another stretch of the same file, after a gap.
    mutating func append(_ next: FilePatch) {
        guard !next.lines.isEmpty else { return }
        if !lines.isEmpty { lines.append(Line(.gap, nil, "")) }
        lines += next.lines
        cut = cut || next.cut || lines.count > Self.maxLines
        lines = Array(lines.prefix(Self.maxLines))
    }

    /// One file's `git diff` output; everything before its first hunk is
    /// Git's own header.
    package static func parse(_ text: String) -> FilePatch {
        var patch = FilePatch()
        var old = 0, new = 0, inHunk = false
        for raw in rows(text) {
            if raw.hasPrefix("@@ "), let start = hunk(raw) {
                if inHunk { patch.lines.append(Line(.gap, nil, "")) }
                inHunk = true
                (old, new) = start
                continue
            }
            guard inHunk, let mark = raw.first else { continue }
            if patch.lines.count >= maxLines {
                patch.cut = true
                break
            }
            let body = shown(raw.dropFirst())
            switch mark {
            case "+": patch.lines.append(Line(.added, new, body)); new += 1
            case "-": patch.lines.append(Line(.removed, old, body)); old += 1
            case " ": patch.lines.append(Line(.context, new, body)); old += 1; new += 1
            default: continue
            }
        }
        return patch
    }

    /// A file Git does not know yet: every line is new.
    package static func whole(_ text: String) -> FilePatch {
        var rows = Self.rows(text)
        if rows.last?.isEmpty == true { rows.removeLast() }
        let lines = rows.prefix(maxLines).enumerated().map { Line(.added, $0.offset + 1, shown($0.element)) }
        return FilePatch(lines: lines, cut: rows.count > maxLines)
    }

    /// "\r\n" is one character to Swift: a split on "\n" alone would leave a
    /// Windows file as one line.
    private static func rows(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
    }

    private static func shown(_ line: Substring) -> String {
        line.count > maxLineLength ? String(line.prefix(maxLineLength)) + "…" : String(line)
    }

    /// "@@ -12,7 +12,9 @@" → where each side starts.
    private static func hunk(_ line: Substring) -> (Int, Int)? {
        let parts = line.split(separator: " ")
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+"),
              let old = Int(parts[1].dropFirst().split(separator: ",").first ?? ""),
              let new = Int(parts[2].dropFirst().split(separator: ",").first ?? "")
        else { return nil }
        return (old, new)
    }
}

/// The changes window as a value. Pure.
package struct ChangesModel: Equatable, Sendable {
    package enum Detail: Equatable, Sendable {
        case loading
        case lines(FilePatch)
        /// Nothing to draw, and why.
        case words(String)
    }

    package var lang: ResolvedLanguage
    package var title: String
    package var place: String
    /// Nil while Git is being read.
    package var changes: TurnChanges?
    /// Git could not be read.
    package var failed = false
    package var selected: String?
    package var detail: Detail = .loading

    package init(lang: ResolvedLanguage, title: String, place: String, changes: TurnChanges? = nil) {
        self.lang = lang
        self.title = title
        self.place = place
        self.changes = changes
    }

    package var summary: String {
        changes?.said(reported: 0, lang: lang).joined(separator: " · ") ?? ""
    }

    /// What stands in place of the list, when there is none.
    package var emptyText: String? {
        if failed { return L10n.t(.changesUnreadable, lang) }
        guard let changes else { return nil }
        return changes.files.isEmpty ? L10n.t(.factNoChanges, lang) : nil
    }
}
