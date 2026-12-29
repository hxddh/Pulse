import CryptoKit
import Darwin
import Foundation

/// Reads what a turn changed out of its Git repository, by running `git` itself — read-only, bounded, never
/// through a shell.
///
/// It writes nothing (`GIT_OPTIONAL_LOCKS=0`), reaches no network (`GIT_ALLOW_PROTOCOL`, no lazy fetch) and
/// runs nothing the repository names: no fsmonitor, hook, external diff or textconv, and no content filter set
/// by the repository's own config. An agent can write that config from inside its sandbox; Pulse is outside it.
///
/// What belongs to a turn: the commits this folder's own HEAD log records since the turn began (a pull is not
/// the agent's work), and uncommitted files that are not as they were when it began — told by what they held then,
/// or, when nobody looked, by their file time. A partial answer is no answer: whatever Git could not tell whole is
/// nil, and what it cannot tell at all (`DiffSummary.incomplete`) is said.
package enum GitDiffEngine {
    package static let timeout: TimeInterval = 5
    package static let outputLimit = 4 * 1024 * 1024
    /// An untracked file larger than this is listed without a line count.
    package static let fileLimit = 1024 * 1024
    package static let maxPatchBytes = 256 * 1024
    package static let maxLog = 2_000
    /// Commits counted one by one, at most.
    package static let maxCommits = 100
    /// Other worktrees compared with, at most.
    package static let maxOthers = 4
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    /// One repository is read at a time, off the main thread.
    private static let queue = DispatchQueue(label: "io.github.hxddh.pulse.git", qos: .utility)

    /// Fast, zero-subprocess `.git/HEAD` branch reader for live running rows.
    package static func quickBranch(cwd: String) -> String? {
        guard !cwd.isEmpty else { return nil }
        var current = URL(fileURLWithPath: cwd).standardizedFileURL
        for _ in 0..<12 {
            let dotGit = current.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                let headURL: URL
                if isDir.boolValue {
                    headURL = dotGit.appendingPathComponent("HEAD")
                } else if let text = try? String(contentsOf: dotGit, encoding: .utf8),
                          text.hasPrefix("gitdir:")
                {
                    let raw = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = raw.hasPrefix("/")
                        ? URL(fileURLWithPath: raw)
                        : current.appendingPathComponent(raw).standardizedFileURL
                    headURL = resolved.appendingPathComponent("HEAD")
                } else {
                    return nil
                }
                guard let head = try? String(contentsOf: headURL, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                else { return nil }
                if head.hasPrefix("ref: refs/heads/") {
                    return String(head.dropFirst("ref: refs/heads/".count))
                }
                if head.count >= 7 {
                    return String(head.prefix(7))
                }
                return nil
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    /// A real `git`, never `/usr/bin/git`: on a Mac without the developer tools that one is a stub that asks
    /// to install them.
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

    /// The repository (or linked worktree) folder `cwd` is in, links resolved; nil when it is in none.
    package static func root(cwd: String) -> String? {
        guard cwd.hasPrefix("/") else { return nil }
        var folder = URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath()
        for _ in 0..<64 {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
            guard folder.path != "/" else { return nil }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// What is already changed in the folder of `cwd` now; ask as a turn begins. Nil in no repository, when
    /// Git did not answer, or when it is too much to keep.
    package static func dirtyState(cwd: String) async -> DirtyState? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: executable().flatMap { dirtyState(cwd: cwd, git: $0) })
            }
        }
    }

    static func dirtyState(cwd: String, git: String) -> DirtyState? {
        guard let root = root(cwd: cwd), let runner = Runner(git: git, root: root),
              let status = runner.run(Self.status)
        else { return nil }
        let paths = Set(entries(status).map(\.path))
        guard paths.count <= DirtyState.maxFiles else { return nil }
        return DirtyState(
            takenAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            files: Dictionary(uniqueKeysWithValues: paths.map { ($0, held(root + "/" + $0)) })
        )
    }

    // MARK: - One Turn

    /// What `turn` changed, who else worked in its folder meanwhile, and who changed the same files in another
    /// worktree. Nil when `turn` is in no repository or Git could not answer whole.
    package static func measureTurn(_ turn: WorkStretch, others: [WorkStretch] = []) async -> TurnDiff? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: executable().flatMap { measure(turn, others: others, git: $0) })
            }
        }
    }

    /// On the queue. The changes are read now: call as the turn ends.
    static func measure(_ turn: WorkStretch, others: [WorkStretch] = [], git: String) -> TurnDiff? {
        guard let root = root(cwd: turn.cwd), let runner = Runner(git: git, root: root),
              let changes = changes(runner, turn, apart: Set(others.filter { $0.key != turn.key }.compactMap { Self.root(cwd: $0.cwd) }))
        else { return nil }
        let placed = others.compactMap { other in Self.root(cwd: other.cwd).map { (work: other, root: $0) } }
            .filter { $0.work.key != turn.key }
        let shared = Set(placed.filter { $0.root == root && $0.work.meets(turn) }.map(\.work.agent))

        var patch = Patch()
        patch.write(changes, runner: runner)
        let open = changes.files.contains(where: \.uncommitted), kept = changes.files.contains(where: \.committed)
        return TurnDiff(
            repoRoot: root,
            branch: quickBranch(cwd: root),
            summary: DiffSummary(
                fileCount: changes.files.count,
                additions: changes.files.reduce(0) { $0 + ($1.added ?? 0) },
                deletions: changes.files.reduce(0) { $0 + ($1.removed ?? 0) },
                commitState: open ? (kept ? .mixed : .uncommitted) : (kept || !changes.commits.isEmpty ? .committed : .none),
                commitCount: changes.commits.count,
                sharedWith: shared.sorted().map(\.shortName),
                incomplete: changes.incomplete
            ),
            files: changes.files.map {
                DiffFile(
                    path: $0.path, additions: $0.added ?? 0, deletions: $0.removed ?? 0,
                    isBinary: $0.added == nil, isUntracked: $0.untracked, isDeleted: $0.deleted,
                    hadEarlierEdits: $0.earlier
                )
            },
            unifiedPatch: patch.chunks.joined(),
            truncated: patch.truncated,
            capturedAtMs: turn.endMs ?? turn.startMs,
            worktreeCollisions: changes.files.isEmpty ? [] : collisions(changes, runner: runner, others: placed.filter {
                $0.root != root && ($0.work.endMs == nil || $0.work.unseen)
            }),
            commits: Array(changes.commits.prefix(20))
        )
    }

    /// Files both changed, each in its own worktree of one repository — by work still going on, or a result
    /// nobody has looked at.
    private static func collisions(
        _ mine: Changes, runner: Runner, others: [(work: WorkStretch, root: String)]
    ) -> [WorktreeCollision] {
        guard !others.isEmpty, let common = commonFolder(runner) else { return [] }
        let paths = Set(mine.files.map(\.path))
        return others.prefix(maxOthers).compactMap { other in
            guard let theirs = Runner(git: runner.git, root: other.root), commonFolder(theirs) == common,
                  let changes = changes(theirs, other.work)
            else { return nil }
            let both = changes.files.map(\.path).filter(paths.contains)
            guard !both.isEmpty else { return nil }
            return WorktreeCollision(
                agent: other.work.agent.shortName, branch: quickBranch(cwd: other.root), worktreePath: other.root, files: both
            )
        }
    }

    /// The folder every worktree of one repository shares.
    private static func commonFolder(_ runner: Runner) -> String? {
        guard let out = runner.run(["rev-parse", "--git-common-dir"]) else { return nil }
        let path = text(out).trimmingCharacters(in: .newlines)
        guard !path.isEmpty else { return nil }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: runner.root).appendingPathComponent(path)
        return url.resolvingSymlinksInPath().path
    }

    // MARK: - Measuring

    /// Two commits to compare; no `to` is the folder as it is.
    struct Range: Hashable {
        var from: String
        var to: String?
    }

    struct Changes {
        struct File: Equatable {
            var path: String
            /// Nil when the lines were not counted: a binary, or too large.
            var added: Int?
            var removed: Int?
            var committed = false
            var uncommitted = false
            var untracked = false
            var deleted = false
            /// Already changed as the turn began, and changed since.
            var earlier = false
        }

        var files: [File] = []
        /// Which stretches each file's lines come from, oldest first; an untracked file has none.
        var ranges: [(range: Range, paths: [String])] = []
        /// Newest first.
        var commits: [TurnCommit] = []
        var incomplete = false
    }

    private static let status = [
        "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=dirty",
    ]

    /// `apart`: folders whose work is another agent's, known by itself.
    private static func changes(_ runner: Runner, _ turn: WorkStretch, apart: Set<String> = []) -> Changes? {
        let sinceMs = turn.startMs
        guard sinceMs > 0 else { return nil }
        let root = runner.root
        guard let status = runner.run(Self.status) else { return nil }
        // No commit yet: every file is compared with an empty folder.
        let head = runner.run(["rev-parse", "--verify", "--quiet", "HEAD"]).map(text)?.trimmingCharacters(in: .newlines) ?? ""
        let dirty = entries(status)
        // Files changed before the turn that still are as they were then: not its work.
        let before = turn.start?.files ?? [:]
        let untouched = Set(before.filter { path, then in
            guard held(root + "/" + path) == then else { return false }
            // Written after the turn began, but before anyone looked.
            return !(fileTime(root + "/" + path).map { $0 >= sinceMs && $0 <= turn.start?.takenAtMs ?? 0 } ?? false)
        }.keys)
        let recent = dirty.filter {
            turn.start == nil ? changedSince(sinceMs, path: root + "/" + $0.path) : !untouched.contains($0.path)
        }
        var loose = Set(recent.filter { !$0.untracked }.map(\.path))
        var incomplete = false
        // A merge still open: what is as the other branch has it is the other branch's.
        if !loose.isEmpty, let theirs = runner.run(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"]) {
            guard let apart = runner.run(diff + ["--name-only", "-z", text(theirs).trimmingCharacters(in: .newlines)]) else { return nil }
            loose.formIntersection(fields(apart))
            incomplete = true
        }
        let open = Set(dirty.map(\.path))

        var made = Made()
        if !head.isEmpty {
            guard let log = runner.run([
                "log", "-g", "--no-show-signature", "-n", "\(maxLog)", "--date=unix", "--format=%H%x00%P%x00%at%x00%gd%x00%gs", "HEAD",
            ]), let read = turnCommits(text(log), sinceMs: sinceMs) else { return nil }
            made = read
            // Nothing in the log leads here: it is turned off, and commits went by unseen.
            if made.last != head {
                guard let date = runner.run(["log", "-1", "--no-show-signature", "--format=%ct", head]) else { return nil }
                incomplete = incomplete || (Int64(text(date).trimmingCharacters(in: .newlines)) ?? 0) + 1 > sinceMs / 1000
            }
        }

        // A commit no branch holds any more was taken back, or rewritten into another.
        var live: [Commit] = []
        if !made.commits.isEmpty {
            guard let reached = runner.run(
                ["rev-list", "--max-age=\(sinceMs / 1000 - 1)", "HEAD", "--branches"] + (made.rebased ? [] : ["--remotes"])
            ) else { return nil }
            let kept = Set(text(reached).split(separator: "\n").map(String.init))
            live = made.commits.filter { kept.contains($0.new) }
            guard live.count <= maxCommits else { return nil }
        }

        var ranges: [(range: Range, paths: [String])] = []
        var counts: [String: (added: Int?, removed: Int?)] = [:]
        /// The lines between two commits — or a commit and the folder — of
        /// the files asked for.
        func count(_ range: Range, only paths: Set<String>?) -> Bool {
            guard let stat = runner.run(diff + ["--numstat", "-z", range.from] + (range.to.map { [$0] } ?? [])) else { return false }
            let lines = numstat(stat).filter { paths?.contains($0.path) ?? true && !untouched.contains($0.path) }
            if !lines.isEmpty { ranges.append((range, lines.map(\.path))) }
            for line in lines {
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
            // counted by itself, then what lies uncommitted.
            for commit in live { guard count(.init(from: commit.from, to: commit.new), only: nil) else { return nil } }
            committed = Set(counts.keys)
            if !loose.isEmpty { guard count(.init(from: head), only: loose) else { return nil } }
        }

        let untracked = Set(recent.filter(\.untracked).map(\.path))
        for path in untracked {
            let lines = textLines(root + "/" + path)?.count
            let before = counts[path] ?? (0, 0)
            counts[path] = (before.added.flatMap { sum in lines.map { sum + $0 } }, before.removed)
        }
        var changes = Changes()
        changes.ranges = ranges
        changes.incomplete = incomplete || made.resolved
            // Changed before the turn, and gone from view since: thrown away, or put aside.
            || before.keys.contains { !untouched.contains($0) && counts[$0] == nil }
            || movedElsewhere(runner, sinceMs: sinceMs, nested: nested(status), apart: apart)
        changes.files = counts.map { path, lines in
            Changes.File(
                path: path, added: lines.added, removed: lines.removed, committed: committed.contains(path),
                uncommitted: made.linear || made.commits.isEmpty ? open.contains(path) : loose.contains(path) || untracked.contains(path),
                untracked: untracked.contains(path), deleted: fileTime(root + "/" + path) == nil,
                earlier: before[path] != nil
            )
        }.sorted { $0.path < $1.path }
        if !live.isEmpty {
            guard let named = runner.run(["log", "--no-walk=unsorted", "--no-show-signature", "--format=%h%x00%s"] + live.reversed().map(\.new))
            else { return nil }
            changes.commits = text(named).split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
                return parts.count == 2 ? TurnCommit(sha: String(parts[0]), subject: String(parts[1])) : nil
            }
        }
        return changes
    }

    private static let diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--ignore-submodules=dirty"]

    // MARK: - What Lies Outside

    /// Repositories looked into, at most.
    private static let maxNested = 40

    /// Whether work was done in a submodule, a repository inside this one, or another worktree: none of it is in
    /// this folder's own answer.
    private static func movedElsewhere(_ runner: Runner, sinceMs: Int64, nested: [String], apart: Set<String>) -> Bool {
        let root = runner.root
        func moved(_ log: String) -> Bool { (fileTime(log) ?? 0) >= sinceMs }
        var inside = nested
        if fileTime(root + "/.gitmodules") != nil {
            // No match is a failure to Git: then there is no submodule.
            let listed = runner.run(["config", "--file", ".gitmodules", "--null", "--get-regexp", #"^submodule\..*\.path$"#])
            inside += listed.map { fields($0).compactMap { $0.split(separator: "\n", maxSplits: 1).last.map(String.init) } } ?? []
        }
        inside = inside.map { root + "/" + $0 }.filter { fileTime($0 + "/.git") != nil && !apart.contains($0) }
        guard inside.count <= maxNested else { return true }
        for folder in inside {
            guard let own = Runner(git: runner.git, root: folder), let place = own.run(["rev-parse", "--absolute-git-dir"]),
                  let status = own.run(Self.status)
            else { return true }
            if moved(text(place).trimmingCharacters(in: .newlines) + "/logs/HEAD")
                || entries(status).contains(where: { changedSince(sinceMs, path: folder + "/" + $0.path) }) { return true }
        }

        guard let common = commonFolder(runner),
              let linked = try? FileManager.default.contentsOfDirectory(atPath: common + "/worktrees")
        else { return false }
        let skip = apart.union([root])
        if !skip.contains((common as NSString).deletingLastPathComponent), moved(common + "/logs/HEAD") { return true }
        return linked.contains { name in
            let place = common + "/worktrees/" + name
            let folder = (try? String(contentsOfFile: place + "/gitdir", encoding: .utf8))
                .map { ($0.trimmingCharacters(in: .newlines) as NSString).deletingLastPathComponent } ?? ""
            return !skip.contains(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path) && moved(place + "/logs/HEAD")
        }
    }

    // MARK: - The Patch, As Text

    private struct Patch {
        var chunks: [String] = []
        var truncated = false
        private var bytes = 0

        mutating func write(_ changes: Changes, runner: Runner) {
            for (range, paths) in changes.ranges {
                // A few at a time: a command line has a limit.
                for start in stride(from: 0, to: paths.count, by: 200) where !truncated {
                    guard let out = runner.run(
                        diff + ["--no-color", "-U3", range.from] + (range.to.map { [$0] } ?? [])
                            + ["--"] + paths[start..<min(start + 200, paths.count)]
                    ) else {
                        // Too much to read whole: the counts stand, the text says it is cut.
                        truncated = true
                        return
                    }
                    append(text(out))
                }
            }
            for file in changes.files where file.untracked && !truncated {
                let header = TurnDiff.header(file.path) + "\nnew file\n"
                guard let lines = textLines(runner.root + "/" + file.path) else {
                    append(header + "Binary or large file: not shown\n")
                    continue
                }
                append(header + "--- /dev/null\n+++ \(TurnDiff.quoted("b/" + file.path))\n@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+\($0)\n" }.joined())
            }
        }

        private mutating func append(_ chunk: String) {
            guard !chunk.isEmpty else { return }
            let room = maxPatchBytes - bytes
            guard chunk.utf8.count > room else {
                chunks.append(chunk)
                bytes += chunk.utf8.count
                return
            }
            truncated = true
            // Cut after a whole line.
            let part = Data(chunk.utf8.prefix(room))
            if let end = part.lastIndex(of: 0x0A) { chunks.append(String(decoding: part[...end], as: UTF8.self)) }
        }
    }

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
        /// A merge was finished by hand: what was decided in it is in no answer.
        var resolved = false
        /// Where the log says the folder is.
        var last = ""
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
        var made = Made(last: rows.first?[0] ?? "")
        var origin: [String: String] = [:]
        for index in stride(from: end - 1, through: 0, by: -1) {
            let (new, parents, written, action) = (rows[index][0], rows[index][1], Int64(rows[index][2]) ?? 0, rows[index][4])
            let own = ["commit:", "commit (amend):", "commit (initial):", "cherry-pick:", "revert:", "am:"].contains(where: action.hasPrefix)
            let rebase = action.hasPrefix("rebase") || action.hasPrefix("pull")
            let picked = rebase && ["pick", "reword", "edit", "continue", "squash", "fixup"].contains { action.contains("(\($0)):") }
            if !own, !made.commits.isEmpty { made.linear = false }
            if rebase { made.rebased = true }
            if action.hasPrefix("commit (merge)") { made.resolved = true }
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

    /// Repositories inside this one, which Git lists as a folder.
    private static func nested(_ status: Data) -> [String] {
        fields(status).filter { $0.hasPrefix("?? ") && $0.hasSuffix("/") }.map { String($0.dropFirst(3).dropLast()) }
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

    /// What a file holds, short enough to keep: "" when it is gone. A large one is told by its size and time.
    private static func held(_ path: String) -> String {
        var info = stat()
        guard lstat(path, &info) == 0 else { return "" }
        let kind = String(info.st_mode, radix: 8)
        let data = (info.st_mode & S_IFMT) == S_IFLNK
            ? (try? FileManager.default.destinationOfSymbolicLink(atPath: path)).map { Data($0.utf8) } : contents(path)
        guard let data else { return "\(kind) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)" }
        return kind + " " + SHA256.hash(data: data).prefix(12).map { String($0, radix: 16) }.joined(separator: ".")
    }

    /// A regular file's bytes; nil when it is something else, larger than `fileLimit`, or unreadable.
    private static func contents(_ path: String) -> Data? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= fileLimit else { return nil }
        return try? handle.readToEnd() ?? Data()
    }

    /// Nil for a binary, oversized or unreadable file.
    private static func textLines(_ path: String) -> [Substring]? {
        guard let data = contents(path), !data.prefix(8_000).contains(0) else { return nil }
        // By scalar: "\r\n" is one Character, and would leave a Windows file as one line.
        var lines = String(decoding: data, as: UTF8.self).unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: false).map(Substring.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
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
            var set = [
                ("core.fsmonitor", "false"), ("core.hooksPath", "/dev/null"),
                // The patch text is read back by path: plain names, plain prefixes.
                ("core.quotePath", "false"), ("diff.noprefix", "false"), ("diff.mnemonicPrefix", "false"),
            ]
            // Set before anything but this read, which runs no program.
            configure(set)
            guard let listed = ProcessIO.run(
                executable: git, arguments: ["-C", root, "config", "--show-scope", "--null", "--name-only", "--list"],
                environment: environment, timeout: GitDiffEngine.timeout, outputLimit: GitDiffEngine.outputLimit
            ), !listed.timedOut, listed.status == 0, listed.stdout.count < GitDiffEngine.outputLimit else { return nil }
            let names = GitDiffEngine.fields(listed.stdout)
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

        /// The whole output of a command that succeeded; nil when it failed, or was cut by time or size.
        func run(_ arguments: [String]) -> Data? {
            let result = ProcessIO.run(
                executable: git, arguments: ["-C", root, "--no-pager"] + arguments,
                environment: environment, timeout: GitDiffEngine.timeout, outputLimit: GitDiffEngine.outputLimit
            )
            guard let result, !result.timedOut, result.status == 0, result.stdout.count < GitDiffEngine.outputLimit
            else { return nil }
            return result.stdout
        }
    }
}

extension TurnDiff {
    /// The part of the patch about `path`; empty when it holds none.
    package static func section(of patch: String, path: String) -> String {
        var kept: [Substring] = []
        var inside = false
        let header = header(path)
        for line in lines(of: patch) {
            // A line of a file's own text always starts with a mark, never with "diff".
            if line.hasPrefix("diff --git ") { inside = line == header }
            if inside { kept.append(line) }
        }
        return kept.joined(separator: "\n")
    }

    /// The lines of a patch. By scalar: "\r\n" is one Character, so splitting by "\n" runs a Windows file's lines together.
    package static func lines(of patch: String) -> [Substring] {
        patch.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(Substring.init)
    }

    static func header(_ path: String) -> String { "diff --git \(quoted("a/" + path)) \(quoted("b/" + path))" }

    /// A name as Git writes it in a patch: quoted when it holds a quote, a backslash or a control character.
    static func quoted(_ name: String) -> String {
        let named: [UInt32: String] = [7: "a", 8: "b", 9: "t", 10: "n", 11: "v", 12: "f", 13: "r", 34: "\"", 92: "\\"]
        var out = "", plain = true
        for scalar in name.unicodeScalars {
            if let letter = named[scalar.value] {
                out += "\\" + letter
            } else if scalar.value < 32 || scalar.value == 127 {
                let octal = String(scalar.value, radix: 8)
                out += "\\" + String(repeating: "0", count: 3 - octal.count) + octal
            } else {
                out.unicodeScalars.append(scalar)
                continue
            }
            plain = false
        }
        return plain ? name : "\"\(out)\""
    }
}
