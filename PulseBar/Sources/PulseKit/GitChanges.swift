import Darwin
import Foundation

/// Reads what a turn changed out of its Git repository, by running `git`
/// itself — read-only, bounded, never through a shell.
///
/// The one subprocess Pulse runs without a click, once as a turn ends (an
/// owner decision). It writes nothing (`GIT_OPTIONAL_LOCKS=0`), reaches no
/// network (`GIT_ALLOW_PROTOCOL`, no lazy fetch) and runs nothing the
/// repository names: no fsmonitor, hook, external diff or textconv, and no
/// content filter set by the repository's own config. An agent can write that
/// config from inside its sandbox, and Pulse is outside it.
///
/// What belongs to a turn: the commits this folder's own HEAD log records
/// since it started (a pull is not the agent's work), and uncommitted
/// files whose file time is no older than the turn.
package enum GitChanges {
    package static let timeout: TimeInterval = 5
    package static let outputLimit = 4 * 1024 * 1024
    /// An untracked file larger than this is listed without a line count.
    package static let fileLimit = 1024 * 1024
    package static let maxLog = 2_000
    /// Commits counted one by one, at most.
    package static let maxCommits = 100
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// A real `git`, never `/usr/bin/git`: on a Mac without the developer
    /// tools that one is a stub that asks to install them.
    package static func executable(
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        developerFolder: String? = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
    ) -> String? {
        var candidates = [String]()
        if let developerFolder { candidates.append(developerFolder + "/usr/bin/git") }
        candidates += [
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
        ]
        return candidates.first(where: isExecutable)
    }

    /// The repository folder `cwd` is in; nil when it is in none.
    package static func root(cwd: String) -> String? {
        guard cwd.hasPrefix("/") else { return nil }
        let root = GitBranch.worktreeRoot(cwd: cwd)
        return FileManager.default.fileExists(atPath: root + "/.git") ? root : nil
    }

    /// The folder every worktree of one repository shares; "" unknown.
    package static func commonFolder(root: String, git: String) -> String {
        guard let out = Runner(git: git, root: root)?.run(["rev-parse", "--git-common-dir"]) else { return "" }
        let path = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard !path.isEmpty else { return "" }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: root).appendingPathComponent(path)
        return url.resolvingSymlinksInPath().path
    }

    // MARK: - Measuring

    /// What changed under `root` since `sinceMs`; nil when Git could not
    /// answer whole — never a partial answer.
    package static func measure(root: String, sinceMs: Int64, git: String) -> TurnChanges? {
        guard sinceMs > 0, let runner = Runner(git: git, root: root) else { return nil }
        guard let status = runner.run([
            "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=dirty",
        ]) else { return nil }
        // No commit yet: every file is compared with an empty folder.
        let head = runner.run(["rev-parse", "--verify", "--quiet", "HEAD"]).map(text)?.trimmingCharacters(in: .newlines) ?? ""
        let dirty = entries(status)
        let recent = dirty.filter { changedSince(sinceMs, path: root + "/" + $0.path) }
        let loose = Set(recent.filter { !$0.untracked }.map(\.path))
        let open = Set(dirty.map(\.path))

        var made = Made()
        if !head.isEmpty {
            guard let log = runner.run([
                "log", "-g", "--no-show-signature", "-n", "\(maxLog)", "--date=unix", "--format=%H%x00%P%x00%at%x00%gd%x00%gs", "HEAD",
            ]), let read = turnCommits(text(log), sinceMs: sinceMs) else { return nil }
            made = read
        }

        var ranges: [String: [TurnChanges.Range]] = [:]
        var counts: [String: (added: Int?, removed: Int?)] = [:]
        /// The lines between two commits — or a commit and the folder — of
        /// the files asked for.
        func count(_ range: TurnChanges.Range, only paths: Set<String>?) -> Bool {
            guard let stat = runner.run(diff + ["--numstat", "-z", range.from] + (range.to.map { [$0] } ?? [])) else { return false }
            for line in numstat(stat) where paths?.contains(line.path) ?? true {
                ranges[line.path, default: []].append(range)
                let before = counts[line.path] ?? (0, 0)
                counts[line.path] = (
                    before.added.flatMap { sum in line.added.map { sum + $0 } },
                    before.removed.flatMap { sum in line.removed.map { sum + $0 } }
                )
            }
            return true
        }

        var committed = Set<String>()
        if made.commits.isEmpty || made.linear {
            // One stretch: from where the turn began committing to the
            // folder as it is, so what it wrote and took back is nothing.
            let base = made.commits.first?.from ?? (head.isEmpty ? emptyTree : head)
            if !made.commits.isEmpty {
                for commit in made.commits {
                    guard let names = runner.run(diff + ["--name-only", "-z", commit.from, commit.new]) else { return nil }
                    committed.formUnion(fields(names))
                }
                guard let kept = runner.run(diff + ["--name-only", "-z", base, "HEAD"]) else { return nil }
                let paths = committed.union(loose)
                committed.formIntersection(fields(kept))
                guard count(.init(from: base), only: paths) else { return nil }
            } else if !loose.isEmpty {
                guard count(.init(from: base), only: loose) else { return nil }
            }
        } else {
            // Work from elsewhere came in between (a pull, a merge, a rebase),
            // or the folder left the branch: each commit the turn made is
            // counted by itself, then what lies uncommitted. One no branch
            // holds any more was taken back, or rewritten into another.
            guard let held = runner.run(
                ["rev-list", "--max-age=\(sinceMs / 1000 - 1)", "HEAD", "--branches"] + (made.rebased ? [] : ["--remotes"])
            ) else { return nil }
            let kept = Set(text(held).split(separator: "\n").map(String.init))
            let live = made.commits.filter { kept.contains($0.new) }
            guard live.count <= maxCommits else { return nil }
            for commit in live { guard count(.init(from: commit.from, to: commit.new), only: nil) else { return nil } }
            committed = Set(ranges.keys)
            if !loose.isEmpty { guard count(.init(from: head), only: loose) else { return nil } }
        }

        let untracked = Set(recent.filter(\.untracked).map(\.path))
        for path in untracked {
            let lines = lineCount(root + "/" + path)
            let before = counts[path] ?? (0, 0)
            counts[path] = (before.added.flatMap { sum in lines.map { sum + $0 } }, before.removed)
        }
        var changes = TurnChanges(root: root)
        changes.ranges = ranges
        changes.files = counts.map { path, lines in
            TurnChanges.File(
                path: path, added: lines.added, removed: lines.removed, committed: committed.contains(path),
                uncommitted: made.linear || made.commits.isEmpty ? open.contains(path) : loose.contains(path) || untracked.contains(path),
                untracked: untracked.contains(path)
            )
        }.sorted { $0.path < $1.path }
        return changes
    }

    /// One file's lines; nil when Git could not answer. An empty patch is a
    /// binary file, or one with no line changed.
    package static func patch(_ file: TurnChanges.File, in changes: TurnChanges, git: String) -> FilePatch? {
        var patch = FilePatch()
        let ranges = changes.ranges[file.path] ?? []
        if !ranges.isEmpty {
            guard let runner = Runner(git: git, root: changes.root) else { return nil }
            for range in ranges {
                guard let out = runner.run(diff + ["--no-color", "-U3", range.from] + (range.to.map { [$0] } ?? []) + ["--", file.path])
                else { return nil }
                patch.append(FilePatch.parse(text(out)))
            }
        }
        if file.untracked, let data = SafeRead.regularFile(atPath: changes.root + "/" + file.path, limit: fileLimit),
           !data.prefix(8_000).contains(0) {
            patch.append(FilePatch.whole(String(decoding: data, as: UTF8.self)))
        }
        return patch
    }

    private static let diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--ignore-submodules=dirty"]

    // MARK: - Reading Git's answers (pure)

    /// One commit the turn made, and what it is counted from: its parent, or
    /// what it rewrote (an amend counts only what it added).
    struct Commit: Equatable {
        var from: String
        var new: String
    }

    struct Made: Equatable {
        /// Oldest first.
        var commits: [Commit] = []
        /// Nothing but these commits moved the folder since the first.
        var linear = true
        var rebased = false
    }

    /// The commits made in this folder since `sinceMs`, out of its HEAD log
    /// (newest first). Only what was made here counts — a commit, an amend, a
    /// cherry-pick, a revert, an applied patch, and this turn's own commits
    /// where a rebase put them; a pull, a checkout, a merge or a reset brings
    /// in work from elsewhere. Nil when the log was cut before the turn began.
    static func turnCommits(_ log: String, sinceMs: Int64, limit: Int = maxLog) -> Made? {
        let rows = log.split(separator: "\n").map { $0.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) }
        func seconds(_ row: [String]) -> Int64? {
            // "HEAD@{1766000000}", in whole seconds.
            row[3].firstIndex(of: "{").flatMap { Int64(row[3][row[3].index(after: $0)...].dropLast()) }
        }
        guard rows.allSatisfy({ $0.count == 5 && seconds($0) != nil }) else { return nil }
        let end = rows.firstIndex { ((seconds($0) ?? 0) + 1) * 1000 <= sinceMs } ?? rows.count
        if end == rows.count, rows.count >= limit { return nil }
        var made = Made()
        var origin: [String: String] = [:]
        for index in stride(from: end - 1, through: 0, by: -1) {
            let (new, parents, written, action) = (rows[index][0], rows[index][1], Int64(rows[index][2]) ?? 0, rows[index][4])
            let own = ["commit:", "commit (amend):", "commit (initial):", "cherry-pick:", "revert:", "am:"].contains(where: action.hasPrefix)
            let rebase = action.hasPrefix("rebase") || action.hasPrefix("pull")
            let picked = rebase && ["pick", "reword", "edit", "continue", "squash", "fixup"].contains { action.contains("(\($0)):") }
            if !own, !made.commits.isEmpty { made.linear = false }
            if rebase { made.rebased = true }
            // A rebase replays older commits as well: those kept their date.
            guard own || (picked && (written + 1) * 1000 > sinceMs) else { continue }
            let from: String
            if index + 1 < rows.count {
                let old = rows[index + 1][0]
                from = parents.split(separator: " ").first.map(String.init) == old ? old : origin[old] ?? old
            } else if parents.isEmpty {
                from = emptyTree
            } else {
                continue
            }
            origin[new] = from
            made.commits.append(Commit(from: from, new: new))
        }
        return made
    }

    struct Entry: Equatable {
        var path: String
        var untracked: Bool
    }

    /// `git status --porcelain=v1 -z --no-renames`.
    static func entries(_ data: Data) -> [Entry] {
        fields(data).compactMap { field in
            guard field.count > 3 else { return nil }
            return Entry(path: String(field.dropFirst(3)), untracked: field.hasPrefix("??"))
        }
        // A nested repository is listed as its folder: not a file.
        .filter { !$0.path.hasSuffix("/") }
    }

    /// `git diff --numstat -z --no-renames`; "-" counts are a binary file.
    static func numstat(_ data: Data) -> [(path: String, added: Int?, removed: Int?)] {
        fields(data).compactMap { field in
            let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            return (String(parts[2]), Int(parts[0]), Int(parts[1]))
        }
    }

    private static func fields(_ data: Data) -> [String] {
        data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    // MARK: - Files

    /// Whether the file is no older than `ms`: written, or moved into place.
    /// A deleted one left no time of its own — its folder was touched by it.
    private static func changedSince(_ ms: Int64, path: String) -> Bool {
        if let time = fileTime(path) { return time >= ms }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if let time = fileTime(folder) { return time >= ms }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    private static func fileTime(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        func ms(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1000 + Int64(time.tv_nsec) / 1_000_000 }
        return max(ms(info.st_mtimespec), ms(info.st_ctimespec))
    }

    /// Nil for a binary, oversized or unreadable file.
    private static func lineCount(_ path: String) -> Int? {
        guard let data = SafeRead.regularFile(atPath: path, limit: fileLimit), !data.prefix(8_000).contains(0) else { return nil }
        guard let last = data.last else { return 0 }
        return data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) } + (last == 0x0A ? 0 : 1)
    }

    // MARK: - Running git

    private struct Runner {
        let git: String
        let root: String
        private var environment: [String: String]

        /// Nil when the repository's config cannot be read: what it names is
        /// then unknown, and nothing is run.
        init?(git: String, root: String) {
            self.git = git
            self.root = root
            environment = [
                "HOME": NSHomeDirectory(),
                "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                "LC_ALL": "C",
                "GIT_OPTIONAL_LOCKS": "0",
                "GIT_NO_LAZY_FETCH": "1",
                "GIT_ALLOW_PROTOCOL": "none",
                "GIT_TERMINAL_PROMPT": "0",
                "GIT_LITERAL_PATHSPECS": "1",
            ]
            var set = [("core.fsmonitor", "false"), ("core.hooksPath", "/dev/null")]
            // Set before anything but this read, which runs no program.
            configure(set)
            guard let listed = ProcessIO.run(
                executable: git, arguments: ["-C", root, "config", "--show-scope", "--null", "--name-only", "--list"],
                environment: environment, timeout: GitChanges.timeout, outputLimit: GitChanges.outputLimit
            ), !listed.timedOut, listed.status == 0, listed.stdout.count < GitChanges.outputLimit else { return nil }
            let names = GitChanges.fields(listed.stdout)
            // A Git too old to take these settings would run what they turn off.
            guard names.contains("command") else { return nil }
            set += Self.unfiltered(names)
            configure(set)
        }

        /// The repository's own content filters, turned off; the person's
        /// (`git lfs install`) stay. Scope and name alternate.
        static func unfiltered(_ listed: [String]) -> [(String, String)] {
            var names = Set<String>()
            for index in stride(from: 0, to: listed.count - 1, by: 2) where ["local", "worktree"].contains(listed[index]) {
                let key = listed[index + 1]
                guard key.lowercased().hasPrefix("filter."), let dot = key.lastIndex(of: ".") else { continue }
                names.insert(String(key[..<dot]))
            }
            return names.sorted().flatMap { [($0 + ".clean", ""), ($0 + ".smudge", ""), ($0 + ".process", ""), ($0 + ".required", "false")] }
        }

        private mutating func configure(_ values: [(String, String)]) {
            environment["GIT_CONFIG_COUNT"] = "\(values.count)"
            for (index, value) in values.enumerated() {
                environment["GIT_CONFIG_KEY_\(index)"] = value.0
                environment["GIT_CONFIG_VALUE_\(index)"] = value.1
            }
        }

        private func result(_ arguments: [String]) -> ProcessIO.Result? {
            let result = ProcessIO.run(
                executable: git, arguments: ["-C", root, "--no-pager"] + arguments,
                environment: environment, timeout: GitChanges.timeout, outputLimit: GitChanges.outputLimit
            )
            return result?.timedOut == true ? nil : result
        }

        /// The whole output of a command that succeeded.
        func run(_ arguments: [String]) -> Data? {
            guard let result = result(arguments), result.status == 0, result.stdout.count < GitChanges.outputLimit else { return nil }
            return result.stdout
        }

        func status(_ arguments: [String]) -> Int32? { result(arguments)?.status }
    }
}
