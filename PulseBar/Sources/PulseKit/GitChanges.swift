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
/// since it started (so a pull is not the agent's work), and uncommitted
/// files whose file time is no older than the turn.
package enum GitChanges {
    package static let timeout: TimeInterval = 5
    package static let outputLimit = 4 * 1024 * 1024
    /// An untracked file larger than this is listed without a line count.
    package static let fileLimit = 1024 * 1024
    package static let maxLog = 200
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

        var commits: [Commit] = []
        if !head.isEmpty {
            guard let log = runner.run(["log", "-g", "--no-show-signature", "-n", "\(maxLog)", "--date=unix", "--format=%H%x00%gd%x00%gs", "HEAD"])
            else { return nil }
            commits = turnCommits(text(log), sinceMs: sinceMs)
        }
        var committed = Set<String>()
        for commit in commits {
            guard let names = runner.run(diff + ["--name-only", "-z", commit.old, commit.new]) else { return nil }
            committed.formUnion(fields(names))
        }

        var changes = TurnChanges(root: root)
        changes.base = commits.last?.old ?? (head.isEmpty ? emptyTree : head)
        if let newest = commits.first?.new, newest != head,
           runner.status(["merge-base", "--is-ancestor", newest, "HEAD"]) == 1,
           let kept = runner.run(["for-each-ref", "--count=1", "--format=x", "--contains", newest, "refs/heads", "refs/remotes"]),
           !kept.isEmpty {
            // Committed on a branch the folder has since left.
            changes.tip = newest
        }

        let open = Set(dirty.map(\.path))
        var files: [TurnChanges.File] = []
        func add(from: String, to: String?, paths: Set<String>, committed: Bool) -> Bool {
            guard !paths.isEmpty else { return true }
            guard let stat = runner.run(diff + ["--numstat", "-z", from] + (to.map { [$0] } ?? [])) else { return false }
            for line in numstat(stat) where paths.contains(line.path) {
                files.append(TurnChanges.File(
                    path: line.path, added: line.added, removed: line.removed,
                    uncommitted: !committed && open.contains(line.path)
                ))
            }
            return true
        }
        let loose = Set(recent.filter { !$0.untracked }.map(\.path))
        if changes.tip.isEmpty {
            guard add(from: changes.base, to: nil, paths: committed.union(loose), committed: false) else { return nil }
        } else {
            guard add(from: changes.base, to: changes.tip, paths: committed, committed: true),
                  add(from: head, to: nil, paths: loose.subtracting(committed), committed: false) else { return nil }
        }
        for entry in recent where entry.untracked && !files.contains(where: { $0.path == entry.path }) {
            files.append(TurnChanges.File(
                path: entry.path, added: lineCount(root + "/" + entry.path), removed: 0, uncommitted: true, untracked: true
            ))
        }
        changes.files = files.sorted { $0.path < $1.path }
        return changes
    }

    /// One file's lines; nil when Git could not answer. An empty patch is a
    /// binary file, or one with no line changed.
    package static func patch(_ file: TurnChanges.File, in changes: TurnChanges, git: String) -> FilePatch? {
        if file.untracked {
            guard let data = SafeRead.regularFile(atPath: changes.root + "/" + file.path, limit: fileLimit),
                  !data.prefix(8_000).contains(0) else { return FilePatch() }
            return FilePatch.whole(String(decoding: data, as: UTF8.self))
        }
        guard let runner = Runner(git: git, root: changes.root) else { return nil }
        // Committed on a branch the folder left, or in the folder as it is.
        let split = !changes.tip.isEmpty
        let range = split ? (file.uncommitted ? ["HEAD"] : [changes.base, changes.tip]) : [changes.base]
        guard let out = runner.run(diff + ["--no-color", "-U3"] + range + ["--", file.path]) else { return nil }
        return FilePatch.parse(text(out))
    }

    private static let diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--ignore-submodules=dirty"]

    // MARK: - Reading Git's answers (pure)

    struct Commit: Equatable {
        var old: String
        var new: String
    }

    /// The commits made in this folder since `sinceMs`, newest first, out of
    /// its HEAD log (newest first). Only what was made here counts — a commit,
    /// an amend, a cherry-pick, a revert, an applied patch; a pull, a checkout,
    /// a merge, a reset or a rebase brings in work from elsewhere.
    static func turnCommits(_ log: String, sinceMs: Int64) -> [Commit] {
        let rows = log.split(separator: "\n").map { $0.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) }
        var out: [Commit] = []
        for (index, row) in rows.enumerated() where row.count == 3 {
            // "HEAD@{1766000000}", in whole seconds.
            guard let open = row[1].firstIndex(of: "{"), let at = Int64(row[1][row[1].index(after: open)...].dropLast()) else { continue }
            if (at + 1) * 1000 <= sinceMs { break }
            let action = row[2]
            guard ["commit:", "commit (amend):", "commit (initial):", "cherry-pick:", "revert:", "am:"].contains(where: action.hasPrefix)
            else { continue }
            if index + 1 < rows.count {
                out.append(Commit(old: rows[index + 1][0], new: row[0]))
            } else if action.hasPrefix("commit (initial):") {
                out.append(Commit(old: emptyTree, new: row[0]))
            }
        }
        return out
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
