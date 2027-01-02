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
    /// Files named one by one, at most; the numbers are of all of them.
    package static let maxListed = 2_000
    /// Files told apart from what they held as the turn began, at most.
    static let maxCompared = 60
    /// Other worktrees compared with, at most.
    package static let maxOthers = 4
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    /// One repository is read at a time, off the main thread.
    private static let queue = DispatchQueue(label: "io.github.hxddh.pulse.git", qos: .utility)
    /// How a turn began is asked apart: behind a long measurement the answer would come too late.
    private static let startQueue = DispatchQueue(label: "io.github.hxddh.pulse.git.start", qos: .utility)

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
            startQueue.async {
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
        let head = runner.run(["rev-parse", "--verify", "--quiet", "HEAD"]).map { text($0).trimmingCharacters(in: .newlines) }
        var files: [String: String] = [:], fileTimes: [String: Int64] = [:], texts: [String: Data] = [:], room = DirtyState.maxTextBytes
        for path in paths.sorted() {
            let full = root + "/" + path
            let (mark, data) = held(full)
            files[path] = mark
            if let time = pathOrParentTime(full) {
                fileTimes[path] = time
            }
            if let data, data.count <= room {
                texts[path] = data
                room -= data.count
            }
        }
        return DirtyState(
            takenAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            files: files,
            fileTimes: fileTimes,
            head: head,
            texts: texts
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
        let apart = Set(others.filter { $0.originKey != turn.originKey }.compactMap { Self.root(cwd: $0.cwd) })
        let home = root(cwd: turn.cwd)
        // The repositories its steps went to. One that another agent works in is that one's, unless it is the folder
        // the session is in.
        var places = home.map { [$0] } ?? []
        for folder in turn.folders {
            guard let place = Self.root(cwd: folder), !places.contains(place), !apart.contains(place), places.count < 6 else { continue }
            places.append(place)
        }
        var found: [(runner: Runner, changes: Changes)] = []
        for place in places {
            var work = turn
            if place != home { work.start = nil }
            guard let runner = Runner(git: git, root: place), let read = changes(runner, work, apart: apart) else {
                if place == home { return nil }
                continue
            }
            found.append((runner, read))
        }
        // The session's own folder, or the one other place where the work was. Work in two is told of one, and said
        // not to be all.
        let changed = found.filter { !$0.changes.files.isEmpty || !$0.changes.commits.isEmpty }
        guard let (runner, first) = changed.first ?? found.first else { return nil }
        var changes = first
        if changed.count > 1 { changes.incomplete = true }
        if runner.root != home, changed.count == 1, home != nil {
            // What the home folder could not tell of was this.
            changes.incomplete = changes.incomplete || found.first?.changes.incompleteHere == true
        }
        let root = runner.root
        let placed = others.compactMap { other in Self.root(cwd: other.cwd).map { (work: other, root: $0) } }
            .filter { $0.work.originKey != turn.originKey }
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
                incomplete: changes.incomplete,
                mayHoldEarlier: changes.files.contains { $0.earlier || ($0.uncommitted && !changes.startKnown) }
            ),
            files: changes.files.prefix(maxListed).map {
                DiffFile(
                    path: $0.path, additions: $0.added ?? 0, deletions: $0.removed ?? 0,
                    isBinary: $0.added == nil, isUntracked: $0.untracked, isDeleted: $0.deleted,
                    hadEarlierEdits: $0.earlier
                )
            },
            unifiedPatch: ContentSanitizer.redact(patch.chunks.joined()),
            truncated: patch.truncated || changes.files.count > maxListed,
            capturedAtMs: turn.endMs ?? turn.startMs,
            worktreeCollisions: changes.files.isEmpty ? [] : collisions(changes, runner: runner, others: placed.filter {
                $0.root != root && ($0.work.endMs == nil || $0.work.unseen)
            }),
            commits: Array(changes.commits.prefix(20))
        )
    }

    /// Files both changed, each in its own worktree of one repository — by work still going on, or a result
    /// nobody has looked at. Uses a lightweight path-only scan instead of re-running the full diff pipeline.
    private static func collisions(
        _ mine: Changes, runner: Runner, others: [(work: WorkStretch, root: String)]
    ) -> [WorktreeCollision] {
        guard !others.isEmpty, let common = commonFolder(runner) else { return [] }
        let paths = Set(mine.files.map(\.path))
        return others.prefix(maxOthers).compactMap { other in
            guard let theirs = Runner(git: runner.git, root: other.root), commonFolder(theirs) == common,
                  let peerPaths = changedPaths(theirs, other.work)
            else { return nil }
            let both = peerPaths.filter(paths.contains).sorted()
            guard !both.isEmpty else { return nil }
            return WorktreeCollision(
                agent: other.work.agent.shortName, branch: quickBranch(cwd: other.root), worktreePath: other.root, files: both
            )
        }
    }

    /// Fast path-only equivalent of `changes()` for peer worktree collision checks (2-3 git calls, no patches/submodules).
    private static func changedPaths(_ runner: Runner, _ turn: WorkStretch) -> Set<String>? {
        let sinceMs = turn.startMs
        guard sinceMs > 0, let status = runner.run(Self.status) else { return nil }
        let root = runner.root
        let before = turn.start?.files ?? [:]
        let takenAtMs = turn.start?.takenAtMs ?? 0
        let untouched = Set(before.filter { path, then in
            guard held(root + "/" + path).mark == then else { return false }
            if let time = fileTime(root + "/" + path) {
                return !(time >= sinceMs && time <= takenAtMs)
            }
            return !changedSince(sinceMs, path: root + "/" + path)
        }.keys)
        var out = Set(entries(status).filter {
            turn.start == nil ? changedSince(sinceMs, path: root + "/" + $0.path) : !untouched.contains($0.path)
        }.map(\.path))
        if let startHead = turn.start?.head, !startHead.isEmpty,
           let curHead = runner.run(["rev-parse", "--verify", "--quiet", "HEAD"]).map(text)?.trimmingCharacters(in: .newlines),
           !curHead.isEmpty, curHead != startHead,
           let committed = runner.run(diff + ["--name-only", "-z", startHead, curHead])
        {
            out.formUnion(fields(committed))
        } else if turn.start == nil,
                  let log = runner.run([
                      "log", "-g", "--no-show-signature", "-n", "64", "--date=unix", "--format=%H%x00%P%x00%at%x00%gd%x00%gs", "HEAD",
                  ]),
                  let made = turnCommits(text(log), sinceMs: sinceMs, limit: 64),
                  !made.commits.isEmpty
        {
            for commit in made.commits where !commit.superseded {
                if let names = runner.run(diff + ["--name-only", "-z", commit.from, commit.new]) {
                    out.formUnion(fields(names))
                }
            }
        }
        return out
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
        /// The same, without what other folders had to say.
        var incompleteHere = false
        var startKnown = false
        /// The text of files told apart from what they held as the turn began: those lines alone.
        var own: [String: String] = [:]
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
        // Files written or deleted between turn start and `dirtyState()` were captured AFTER the turn's edit, so
        // `before[path]`/`texts[path]` hold post-edit bytes and must NOT be treated as untouched or diffed in `since()`.
        let before = turn.start?.files ?? [:]
        let beforeTimes = turn.start?.fileTimes ?? [:]
        let raced = Set(before.keys.filter { path in
            if let snapTime = beforeTimes[path] {
                return snapTime >= sinceMs
            }
            return false
        })
        let untouched = Set(before.filter { path, then in
            !raced.contains(path) && held(root + "/" + path).mark == then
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
            ]), let read = turnCommits(text(log), sinceMs: sinceMs, startedAt: turn.start?.head) else { return nil }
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
            // A merged branch is deleted, and its commits with it: the work was done all the same. Not so one that
            // was taken back, or rewritten into another that is counted.
            let shipped = made.commits.filter { !kept.contains($0.new) && !$0.superseded && (!made.rebased || $0.absorbed) }
            live = made.commits.filter { kept.contains($0.new) || shipped.contains($0) }
            if let last = shipped.last, !last.absorbed {
                // Merged as it was, or thrown away with its branch: only the first is all there is to say.
                guard let names = runner.run(diff + ["--name-only", "-z", last.from, last.new]),
                      let apart = runner.run(diff + ["--name-only", "-z", last.new, "HEAD"])
                else { return nil }
                if !Set(fields(names)).isDisjoint(with: fields(apart)) { incomplete = true }
            } else if live.isEmpty, made.rebased {
                incomplete = true
            }
            if made.commits.contains(where: { $0.softFrom != nil }) {
                // `reset --soft`, then one commit for several: what was in them already is not new.
                live = live.map { commit in
                    guard let old = commit.softFrom, let target = commit.softTo,
                          runner.run(["merge-base", "--is-ancestor", target, old]) != nil else { return commit }
                    return Commit(from: old, new: commit.new)
                }
                made.commits = made.commits.map { commit in live.first { $0.new == commit.new } ?? commit }
            }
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
        /// In a commit of the turn, whatever this folder has now.
        var elsewhere = Set<String>()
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
            // One after another they are one stretch.
            var stretches: [Commit] = []
            for commit in live {
                if let last = stretches.last, last.new == commit.from { stretches[stretches.count - 1].new = commit.new } else { stretches.append(commit) }
            }
            for stretch in stretches {
                guard count(.init(from: stretch.from, to: stretch.new), only: nil),
                      let gone = runner.run(diff + ["--name-only", "--diff-filter=D", "-z", stretch.from, stretch.new]),
                      let all = runner.run(diff + ["--name-only", "-z", stretch.from, stretch.new])
                else { return nil }
                elsewhere.formUnion(fields(all))
                elsewhere.subtract(fields(gone))
            }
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
        changes.startKnown = turn.start != nil
        // Changed before the turn as well: only what it holds now and did not hold then is the turn's.
        var compared = Set<String>()
        if made.linear || made.commits.isEmpty, let texts = turn.start?.texts?.byPath {
            for path in before.keys.sorted() where !raced.contains(path) && counts[path] != nil && compared.count < maxCompared {
                guard let then = texts[path], let own = since(then, path: path, runner: runner) else { continue }
                compared.insert(path)
                counts[path] = own.patch.isEmpty ? nil : (own.added, own.removed)
                changes.own[path] = own.patch.isEmpty ? nil : own.patch
            }
        }
        changes.ranges = ranges.map { ($0.range, $0.paths.filter { !compared.contains($0) }) }.filter { !$0.1.isEmpty }
        changes.incompleteHere = incomplete || made.resolved
            // Changed before the turn, and gone from view since: thrown away, or put aside.
            || before.keys.contains { !untouched.contains($0) && !compared.contains($0) && counts[$0] == nil }
            || stashed(runner, sinceMs: sinceMs)
        changes.incomplete = changes.incompleteHere
            || movedElsewhere(runner, sinceMs: sinceMs, nested: nested(status), apart: apart)
        changes.files = counts.map { path, lines in
            Changes.File(
                path: path, added: lines.added, removed: lines.removed, committed: committed.contains(path),
                uncommitted: made.linear || made.commits.isEmpty ? open.contains(path) : loose.contains(path) || untracked.contains(path),
                untracked: untracked.contains(path), deleted: fileTime(root + "/" + path) == nil && !elsewhere.contains(path),
                earlier: before[path] != nil && !compared.contains(path)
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

    /// What a file says now that it did not as the turn began. Nil when that cannot be told in lines.
    private static func since(_ then: Data, path: String, runner: Runner) -> (added: Int, removed: Int, patch: String)? {
        let file = runner.root + "/" + path
        var info = stat()
        let gone = lstat(file, &info) != 0
        guard gone || (info.st_mode & S_IFMT) == S_IFREG, gone || info.st_size <= fileLimit,
              let out = runner.compare(then, with: gone ? "/dev/null" : file)
        else { return nil }
        guard !out.isEmpty else { return (0, 0, "") }
        let lines = TurnDiff.lines(of: text(out))
        guard let start = lines.firstIndex(where: { $0.hasPrefix("@@") }) else { return nil }
        let body = lines[start...]
        let (old, new) = (TurnDiff.quoted("a/" + path), TurnDiff.quoted("b/" + path))
        return (
            body.count { $0.hasPrefix("+") }, body.count { $0.hasPrefix("-") },
            "\(TurnDiff.header(path))\n--- \(old)\n+++ \(gone ? "/dev/null" : new)\n" + body.joined(separator: "\n")
        )
    }

    /// Whether something was put aside since (`git stash`), and still is.
    private static func stashed(_ runner: Runner, sinceMs: Int64) -> Bool {
        guard let listed = runner.run(["log", "-g", "--no-show-signature", "-n", "20", "--date=unix", "--format=%gd", "refs/stash", "--"])
        else { return false }
        return text(listed).split(separator: "\n").contains { line in
            line.firstIndex(of: "{").flatMap { Int64(line[line.index(after: $0)...].dropLast()) }.map { ($0 + 1) * 1000 > sinceMs } ?? false
        }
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
        let rootPrefix = root.hasSuffix("/") ? root : root + "/"
        inside = inside.compactMap { rel -> String? in
            guard !rel.isEmpty, !rel.hasPrefix("/") else { return nil }
            let resolved = URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent(rel, isDirectory: true)
                .resolvingSymlinksInPath().path
            guard resolved.hasPrefix(rootPrefix) else { return nil }
            return resolved
        }.filter { fileTime($0 + "/.git") != nil && !apart.contains($0) }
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

        /// Written by a tool, and long: shown after what someone wrote.
        private static func generated(_ file: Changes.File) -> Bool {
            let name = (file.path as NSString).lastPathComponent.lowercased()
            return name.hasSuffix(".lock") || name.hasSuffix(".lockb") || name.hasSuffix("-lock.json") || name.hasSuffix(".resolved")
                || ["pnpm-lock.yaml", "go.sum", "npm-shrinkwrap.json"].contains(name) || (file.added ?? 0) + (file.removed ?? 0) > 3_000
        }

        mutating func write(_ changes: Changes, runner: Runner) {
            let last = Set(changes.files.filter(Self.generated).map(\.path))
            for late in [false, true] { write(changes, only: { last.contains($0) == late }, runner: runner) }
        }

        private mutating func write(_ changes: Changes, only: (String) -> Bool, runner: Runner) {
            for (path, patch) in changes.own.sorted(by: { $0.key < $1.key }) where only(path) { append(patch) }
            for (range, all) in changes.ranges {
                let paths = all.filter(only)
                // A few at a time: a command line has a limit.
                for start in stride(from: 0, to: paths.count, by: 200) where bytes < maxPatchBytes {
                    guard let out = runner.run(
                        diff + ["--no-color", "-U3", range.from] + (range.to.map { [$0] } ?? [])
                            + ["--"] + paths[start..<min(start + 200, paths.count)]
                    ) else {
                        // Too much to read whole: the counts stand, the text says it is cut.
                        truncated = true
                        break
                    }
                    append(text(out))
                }
            }
            for file in changes.files where file.untracked && changes.own[file.path] == nil && only(file.path) {
                guard bytes < maxPatchBytes else {
                    truncated = true
                    return
                }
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
            bytes = maxPatchBytes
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
        /// Taken back by a reset, or amended: no longer work of its own.
        var superseded = false
        /// A fixup: a rebase puts it into an older commit, which keeps its date.
        var absorbed = false
        /// Where the folder was before the reset this commit follows, and where that took it.
        var softFrom: String?
        var softTo: String?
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
    /// `startedAt`: the commit the folder was at as the turn began, for what the log's whole seconds leave open.
    static func turnCommits(_ log: String, sinceMs: Int64, startedAt: String? = nil, limit: Int = maxLog) -> Made? {
        let rows = log.split(separator: "\n").map { $0.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) }
        func seconds(_ row: [String]) -> Int64? {
            // "HEAD@{1766000000}", in whole seconds.
            row[3].firstIndex(of: "{").flatMap { Int64(row[3][row[3].index(after: $0)...].dropLast()) }
        }
        guard rows.allSatisfy({ $0.count == 5 && seconds($0) != nil }) else { return nil }
        var end = rows.firstIndex { ((seconds($0) ?? 0) + 1) * 1000 <= sinceMs } ?? rows.count
        if let startedAt, let index = rows[..<end].lastIndex(where: { $0[0] == startedAt && (seconds($0) ?? .max) * 1000 <= sinceMs }) {
            end = index
        }
        if end == rows.count, rows.count >= limit { return nil }
        var made = Made(last: rows.first?[0] ?? "")
        var origin: [String: String] = [:]
        for index in stride(from: end - 1, through: 0, by: -1) {
            let (new, parents, written, action) = (rows[index][0], rows[index][1], Int64(rows[index][2]) ?? 0, rows[index][4])
            let own = ["commit:", "commit (amend):", "commit (initial):", "cherry-pick:", "revert:", "am:"].contains(where: action.hasPrefix)
            // "pull: Fast-forward" is no rebase; "pull --rebase (start):" is one.
            let rebase = action.hasPrefix("rebase") || (action.hasPrefix("pull") && action.contains("):"))
            let before = index + 1 < rows.count ? rows[index + 1][0] : nil
            let picked = rebase && ["pick", "reword", "edit", "continue", "squash", "fixup"].contains { action.contains("(\($0)):") }
            // A new branch at the same commit, or a stash: the folder did not move.
            if !own, !made.commits.isEmpty, before != new { made.linear = false }
            if rebase { made.rebased = true }
            // Decided by hand, in a merge or a rebase that had stopped.
            if action.hasPrefix("commit (merge)") || (rebase && action.contains("(continue)")) { made.resolved = true }
            if action.hasPrefix("reset:"), before != new {
                for at in made.commits.indices { made.commits[at].superseded = true }
            }
            if action.hasPrefix("commit (amend):"), let before, let at = made.commits.lastIndex(where: { $0.new == before }) {
                made.commits[at].superseded = true
            }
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
            var commit = Commit(from: from, new: new)
            commit.absorbed = ["commit: fixup!", "commit: squash!", "commit: amend!"].contains(where: action.hasPrefix)
            if made.commits.isEmpty, index + 2 < rows.count, rows[index + 1][4].hasPrefix("reset:"), index + 1 < end,
               rows[index + 2][0] != from
            {
                (commit.softFrom, commit.softTo) = (rows[index + 2][0], from)
            }
            made.commits.append(commit)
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
        guard let time = pathOrParentTime(path) else { return false }
        return time >= ms
    }

    private static func pathOrParentTime(_ path: String) -> Int64? {
        if let time = fileTime(path) { return time }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if let time = fileTime(folder) { return time }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    private static func fileTime(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        func ms(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1000 + Int64(time.tv_nsec) / 1_000_000 }
        return max(ms(info.st_mtimespec), ms(info.st_ctimespec))
    }

    /// What a file holds, short enough to keep: "" when it is gone. A large one is told by its size and time.
    /// `text` is a regular file's own, or empty for one that is gone: nothing was there.
    private static func held(_ path: String) -> (mark: String, text: Data?) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return ("", Data()) }
        let kind = String(info.st_mode, radix: 8)
        let data = (info.st_mode & S_IFMT) == S_IFLNK
            ? (try? FileManager.default.destinationOfSymbolicLink(atPath: path)).map { Data($0.utf8) } : contents(path)
        guard let data else { return ("\(kind) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)", nil) }
        let mark = kind + " " + SHA256.hash(data: data).prefix(12).map { String($0, radix: 16) }.joined(separator: ".")
        return (mark, (info.st_mode & S_IFMT) == S_IFREG ? data : nil)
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
                // As text, a submodule is read by a Git of its own, under that repository's config.
                ("diff.submodule", "short"),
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

        /// A text Pulse holds against a file, by no repository's rules. Git exits 1 when they differ.
        func compare(_ then: Data, with file: String) -> Data? {
            // Git reads it as its input, from a file that has no name by then.
            let place = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-\(UUID().uuidString)")
            let fd = Darwin.open(place.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            unlink(place.path)
            guard (try? handle.write(contentsOf: then)) != nil, (try? handle.seek(toOffset: 0)) != nil else { return nil }
            let result = ProcessIO.run(
                executable: git,
                arguments: ["-C", root, "--no-pager", "diff", "--no-index", "--no-ext-diff", "--no-textconv", "--no-color", "-U3", "--", "-", file],
                environment: environment, input: handle, timeout: GitDiffEngine.timeout, outputLimit: GitDiffEngine.outputLimit
            )
            guard let result, !result.timedOut, result.status == 0 || result.status == 1, result.stdout.count < GitDiffEngine.outputLimit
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
