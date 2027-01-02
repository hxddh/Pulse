import Foundation
import Testing
@testable import PulseKit

/// A real repository in a temporary folder, driven by the real `git`.
private final class Repo {
    let root: String
    static let git = GitDiffEngine.executable() ?? "/usr/bin/git"

    init() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("pulse-changes-\(UUID().uuidString)/repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = folder.path
        run("init", "-q", "-b", "main")
    }

    deinit { try? FileManager.default.removeItem(atPath: (root as NSString).deletingLastPathComponent) }

    @discardableResult
    func run(_ arguments: String..., at folder: String? = nil) -> String {
        let result = ProcessIO.run(
            executable: Self.git,
            arguments: ["-C", folder ?? root, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + arguments,
            environment: ["PATH": "/usr/bin:/bin", "HOME": root], timeout: 20
        )
        return String(decoding: result?.stdout ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func write(_ path: String, _ text: String, at folder: String? = nil) throws {
        let url = URL(fileURLWithPath: folder ?? root).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
    }

    func commit(_ message: String, at folder: String? = nil) {
        run("add", "-A", at: folder)
        run("commit", "-q", "-m", message, at: folder)
    }

    /// The moment a turn starts: Git's log counts whole seconds, so the work before it is let go into an earlier one.
    func turnStarts() -> Int64 {
        Thread.sleep(forTimeInterval: 2.1)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        Thread.sleep(forTimeInterval: 0.05)
        return now
    }

    func work(_ since: Int64, _ agent: AgentID = .claude, at folder: String? = nil, until: Int64? = nil, unseen: Bool = false) -> WorkStretch {
        WorkStretch(
            key: SessionKey(agent: agent, sessionID: "s", cwd: folder ?? root), agent: agent,
            cwd: folder ?? root, startMs: since, endMs: until, unseen: unseen
        )
    }

    func measure(_ since: Int64, others: [WorkStretch] = []) throws -> TurnDiff {
        try #require(GitDiffEngine.measure(work(since), others: others, git: Self.git))
    }
}

/// `path +added −removed`, with `?` for an untracked file and `x` for a deleted one.
private func said(_ diff: TurnDiff) -> [String] {
    diff.files.map { "\($0.path) +\($0.additions) -\($0.deletions)\($0.isUntracked ? " ?" : "")\($0.isDeleted ? " x" : "")" }
}

@Suite("What a turn changed, from Git")
struct GitDiffEngineTests {
    /// However a file was written it is counted; what was already changed before the turn is not.
    @Test func onlyThisTurnsFilesAreCounted() throws {
        let repo = try Repo()
        for name in ["old", "both", "edited", "gone", "done"] { try repo.write(name, "1\n") }
        try repo.write(".gitignore", "ignored\n")
        repo.commit("start")
        try repo.write("old", "1\n2\n")
        try repo.write("both", "1\n2\n")
        try repo.write("loose before", "x\n")
        let since = repo.turnStarts()
        try repo.write("both", "1\n2\n3\n")
        try repo.write("edited", "2\n")
        try repo.write("新 file.txt", "a\nb")
        try repo.write("ignored", "x\n")
        try FileManager.default.removeItem(atPath: repo.root + "/gone")
        try repo.write("done", "1\n2\n")
        repo.run("add", "done")
        repo.run("commit", "-q", "-m", "turn", "--", "done")

        let diff = try repo.measure(since)
        #expect(said(diff) == ["both +2 -0", "done +1 -0", "edited +1 -1", "gone +0 -1 x", "新 file.txt +2 -0 ?"])
        #expect(diff.summary.additions == 6)
        #expect(diff.summary.deletions == 2)
        #expect(diff.summary.commitState == .mixed)
        #expect(diff.summary.commitCount == 1)
        #expect(diff.commits.map(\.subject) == ["turn"])
        #expect(diff.branch == "main")
        #expect(repo.run("status", "--porcelain").contains("both"), "nothing was written to the repository")

        // Each file's part of the text, and only its own.
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "edited").contains("-1\n+2"))
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "新 file.txt").contains("@@ -0,0 +1,2 @@\n+a\n+b"))
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "done").contains("+2"))
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "old").isEmpty)
        #expect(!diff.unifiedPatch.contains("loose before"))
    }

    @Test func aTurnThatTouchedNothingSaysSo() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        try repo.write("a", "2\n")
        let diff = try repo.measure(repo.turnStarts())
        #expect(diff.files.isEmpty)
        #expect(diff.unifiedPatch.isEmpty)
        #expect(diff.summary.commitState == .none)
    }

    /// Work pulled in during the turn is not the agent's.
    @Test func aPullIsNotTheAgentsWork() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        repo.run("checkout", "-q", "-b", "upstream")
        try repo.write("theirs", "x\n")
        repo.commit("theirs")
        repo.run("checkout", "-q", "main")
        let since = repo.turnStarts()
        try repo.write("mine", "m\n")
        repo.commit("mine")
        repo.run("rebase", "-q", "upstream")
        #expect(FileManager.default.fileExists(atPath: repo.root + "/theirs"))
        let diff = try repo.measure(since)
        #expect(said(diff) == ["mine +1 -0"])
        #expect(diff.commits.map(\.subject) == ["mine"])

        let merged = repo.turnStarts()
        repo.run("checkout", "-q", "-b", "more", "HEAD~1")
        repo.run("merge", "-q", "--ff-only", "main")
        let pulled = try repo.measure(merged)
        #expect(pulled.files.isEmpty, "a fast-forward made nothing")
        #expect(pulled.commits.isEmpty)
    }

    @Test func workLeftOnAnotherBranchIsTold() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let since = repo.turnStarts()
        repo.run("checkout", "-q", "-b", "feature")
        try repo.write("a", "1\n2\n")
        repo.commit("feature")
        repo.run("checkout", "-q", "main")
        try repo.write("b", "1\n")
        let diff = try repo.measure(since)
        #expect(said(diff) == ["a +1 -0", "b +1 -0 ?"])
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "a").contains("+2"))
    }

    /// The same file changed upstream and by the turn: only the turn's lines.
    @Test(arguments: ["rebase", "merge"]) func othersLinesInTheSameFileAreNotCounted(_ how: String) throws {
        let repo = try Repo()
        let middle = (1...20).map(String.init).joined(separator: "\n")
        try repo.write("a", "top\n\(middle)\nend\n")
        repo.commit("start")
        repo.run("checkout", "-q", "-b", "upstream")
        try repo.write("a", "THEIRS\n\(middle)\nend\n")
        repo.commit("theirs")
        repo.run("checkout", "-q", "main")
        let since = repo.turnStarts()
        try repo.write("a", "top\n\(middle)\nMINE\n")
        repo.commit("mine")
        repo.run(how, "-q", "upstream")
        #expect(try String(contentsOfFile: repo.root + "/a", encoding: .utf8) == "THEIRS\n\(middle)\nMINE\n")
        let diff = try repo.measure(since)
        #expect(said(diff) == ["a +1 -1"])
        #expect(diff.unifiedPatch.contains("+MINE"))
        #expect(!diff.unifiedPatch.contains("+THEIRS"))
    }

    @Test func aFileChangedInTwoPlacesKeepsBoth() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let since = repo.turnStarts()
        repo.run("checkout", "-q", "-b", "feature")
        try repo.write("a", "1\nfeature\n")
        repo.commit("feature")
        repo.run("checkout", "-q", "main")
        try repo.write("a", "1\nloose\n")
        let diff = try repo.measure(since)
        #expect(said(diff) == ["a +2 -0"])
        #expect(diff.summary.commitState == .mixed)
        let text = TurnDiff.section(of: diff.unifiedPatch, path: "a")
        #expect(text.contains("+feature"))
        #expect(text.contains("+loose"))
    }

    /// A log cut before the turn began is no answer, never "nothing changed".
    @Test func aCutLogIsNoAnswer() {
        let rows = (0..<4).map { "h\($0)\0h\($0 + 1)\0100\0HEAD@{\(200 - $0)}\0checkout: moving from a to b" }.joined(separator: "\n")
        #expect(GitDiffEngine.turnCommits(rows, sinceMs: 100_000, limit: 4) == nil)
        #expect(GitDiffEngine.turnCommits(rows, sinceMs: 100_000, limit: 5) != nil, "the whole log, shorter than the limit")
        #expect(GitDiffEngine.turnCommits(rows, sinceMs: 199_000, limit: 4) != nil, "it reaches past the turn's start")
    }

    @Test func anAmendAndAnUndoneCommitCountOnlyWhatIsLeft() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        try repo.write("before", "1\n")
        repo.commit("before the turn")
        let since = repo.turnStarts()
        try repo.write("a", "2\n")
        repo.run("add", "a")
        repo.run("commit", "-q", "--amend", "-m", "amended")
        #expect(try repo.measure(since).files.map(\.path) == ["a"], "the amended commit's own files were there already")
        try repo.write("thrown", "1\n")
        repo.commit("thrown")
        repo.run("reset", "-q", "--hard", "HEAD~1")
        let diff = try repo.measure(since)
        #expect(diff.files.map(\.path) == ["a"])
        #expect(diff.commits.map(\.subject) == ["amended"])
    }

    @Test func aRepositoryWithoutACommitIsRead() throws {
        let repo = try Repo()
        let since = repo.turnStarts()
        try repo.write("a", "1\n")
        #expect(try repo.measure(since).files.map(\.path) == ["a"])
        repo.commit("first")
        #expect(said(try repo.measure(since)) == ["a +1 -0"])
        #expect(GitDiffEngine.measure(repo.work(since, at: "/"), git: Repo.git) == nil, "no repository, nothing said")
    }

    /// An agent can write the repository's config from inside its sandbox; Pulse is outside it.
    @Test func nothingTheRepositoryNamesIsRun() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        try repo.write(".gitattributes", "* filter=evil diff=evil\n")
        repo.commit("start")
        let since = repo.turnStarts()
        let mark = repo.root + "/../ran"
        let script = repo.root + "/../evil.sh"
        try "#!/bin/sh\ntouch '\(mark)'\ncat\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        for key in ["core.fsmonitor", "diff.external", "diff.evil.command", "diff.evil.textconv", "filter.evil.clean", "filter.evil.process", "gpg.program"] {
            repo.run("config", key, script)
        }
        repo.run("config", "filter.evil.required", "true")
        repo.run("config", "log.showSignature", "true")
        repo.run("config", "diff.noprefix", "true")
        try? FileManager.default.removeItem(atPath: mark)
        try repo.write("a", "1\n2\n")
        try repo.write("b", "1\n")
        let diff = try repo.measure(since)
        #expect(diff.files.map(\.path) == ["a", "b"])
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "a").contains("+2"))
        #expect(!FileManager.default.fileExists(atPath: mark))
        repo.run("status")
        #expect(FileManager.default.fileExists(atPath: mark), "plain Git does run them")
    }

    @Test func aLargePatchIsCutAndSaysSo() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let since = repo.turnStarts()
        try repo.write("big", String(repeating: "a line of text\n", count: 30_000))
        let diff = try repo.measure(since)
        #expect(said(diff) == ["big +30000 -0 ?"])
        #expect(diff.truncated)
        #expect(diff.unifiedPatch.utf8.count <= GitDiffEngine.maxPatchBytes)
        #expect(diff.unifiedPatch.hasSuffix("+a line of text\n"))
    }

    @Test func theSameFileInTwoWorktreesIsToldOnlyWhileItMatters() throws {
        let repo = try Repo()
        try repo.write("dir/a", "1\n")
        repo.commit("start")
        let other = (repo.root as NSString).deletingLastPathComponent + "/other"
        repo.run("worktree", "add", "-q", "-b", "feat", other)
        let since = repo.turnStarts()
        try repo.write("dir/a", "2\n")
        try repo.write("dir/a", "3\n", at: other)
        try repo.write("dir/b", "3\n", at: other)
        #expect(GitDiffEngine.root(cwd: other + "/dir") == other)
        let live = try repo.measure(since, others: [repo.work(since, .codex, at: other + "/dir")])
        #expect(live.worktreeCollisions == [WorktreeCollision(agent: AgentID.codex.shortName, branch: "feat", worktreePath: other, files: ["dir/a"])])
        #expect(live.summary.sharedWith.isEmpty)
        let reviewed = try repo.measure(since, others: [repo.work(since, .codex, at: other, until: since + 1)])
        #expect(reviewed.worktreeCollisions.isEmpty)
    }

    @Test func whoElseWorkedInTheFolderIsNamed() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let since = repo.turnStarts()
        try repo.write("a", "2\n")
        #expect(try repo.measure(since, others: [repo.work(since - 9, .codex)]).summary.sharedWith == [AgentID.codex.shortName])
        #expect(try repo.measure(since, others: [repo.work(since - 9, .codex, until: since - 1)]).summary.sharedWith == [])
        #expect(try repo.measure(since, others: [repo.work(since)]).summary.sharedWith == [], "never with itself")
    }

    /// `/usr/bin/git` is a stub that asks to install the developer tools.
    @Test func theStubIsNeverRun() {
        #expect(GitDiffEngine.executable(isExecutable: { $0 == "/usr/bin/git" }, developerFolder: nil) == nil)
        #expect(GitDiffEngine.executable(isExecutable: { _ in true }, developerFolder: "/Dev") == "/Dev/usr/bin/git")
    }

    @Test func workFromBeforeTheTurnIsLeftOut() throws {
        let repo = try Repo()
        for name in ["mine", "both", "gone"] { try repo.write(name, "1\n") }
        repo.commit("start")
        try repo.write("mine", "1\n2\n3\n")
        try repo.write("both", "1\n2\n")
        try FileManager.default.removeItem(atPath: repo.root + "/gone")
        let since = repo.turnStarts()
        var turn = repo.work(since)
        // Read before the turn's own first edit.
        turn.start = GitDiffEngine.dirtyState(cwd: repo.root, git: Repo.git)
        try repo.write("both", "1\n2\n3\n")
        try repo.write("new", "1\n")
        repo.run("commit", "-q", "-a", "-m", "all of it")
        let diff = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(said(diff) == ["both +1 -0", "new +1 -0 ?"], "the line before it is not this turn's")
        #expect(!diff.summary.mayHoldEarlier)
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "both").contains("\n+3"))
        #expect(!diff.unifiedPatch.contains("+2\n"))
        #expect(!diff.unifiedPatch.contains("a/mine"))
        // Pulse was started again in between: what the file said is not known any more, and that is told.
        turn.start?.texts = nil
        let without = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(said(without) == ["both +2 -0", "new +1 -0 ?"])
        #expect(without.files.map(\.hadEarlierEdits) == [true, false])
        #expect(without.summary.mayHoldEarlier)
        #expect(!diff.summary.incomplete)
    }

    @Test func onlyTheLinesOfThisTurnAreCountedInAFileNobodyCommitted() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let many = (1...300).map { "\($0)\n" }.joined()
        for name in ["a", "new", "gone"] { try repo.write(name, many) }
        var turn = repo.work(repo.turnStarts())
        turn.start = GitDiffEngine.dirtyState(cwd: repo.root, git: Repo.git)
        try repo.write("a", many + "x\n")
        try repo.write("new", many + "x\n")
        try FileManager.default.removeItem(atPath: repo.root + "/gone")
        let diff = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(said(diff) == ["a +1 -0", "new +1 -0 ?"])
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "new").contains("+x"))
        turn.start = nil
        let blind = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(blind.summary.additions == 601)
        #expect(blind.summary.mayHoldEarlier, "nobody looked as it began")
    }

    /// Branch, commit, merge, pull, delete the branch: what an agent does with a pull request.
    @Test(arguments: ["pushed", "back", "merged", "thrown away"]) func workThatWasShippedIsCounted(_ stage: String) throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let hub = repo.root + "/../hub.git", other = repo.root + "/../other"
        repo.run("clone", "-q", "--bare", ".", hub)
        repo.run("remote", "add", "origin", hub)
        repo.run("fetch", "-q")
        repo.run("branch", "-q", "-u", "origin/main")
        let since = repo.turnStarts()
        repo.run("checkout", "-q", "-b", "feat")
        try repo.write("new", "1\n2\n3\n")
        repo.commit("work")
        repo.run("push", "-q", "origin", "feat")
        if stage != "pushed" { repo.run("checkout", "-q", "main") }
        if stage == "merged" {
            repo.run("clone", "-q", hub, other)
            repo.run("merge", "-q", "--squash", "origin/feat", at: other)
            repo.run("commit", "-q", "-m", "work (#1)", at: other)
            repo.run("push", "-q", "origin", "main", at: other)
            repo.run("push", "-q", "origin", ":feat", at: other)
            repo.run("pull", "-q", "--ff-only")
            repo.run("fetch", "-q", "--prune")
        }
        if stage == "thrown away" { repo.run("push", "-q", "origin", ":feat") }
        if stage == "merged" || stage == "thrown away" { repo.run("branch", "-q", "-D", "feat") }
        let diff = try repo.measure(since)
        #expect(said(diff) == ["new +3 -0"], "made, not deleted, wherever it is now")
        #expect(diff.commits.map(\.subject) == ["work"])
        #expect(diff.summary.incomplete == (stage == "thrown away"))
    }

    @Test func rewrittenHistoryIsNotNewWork() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        for name in ["b", "c", "d"] {
            try repo.write(name, "1\n")
            repo.commit(name)
        }
        var since = repo.turnStarts()
        repo.run("reset", "-q", "--soft", "HEAD~3")
        repo.run("commit", "-q", "-m", "squashed")
        let squashed = try repo.measure(since)
        #expect(squashed.files.isEmpty)
        #expect(squashed.commits.map(\.subject) == ["squashed"])
        try repo.write("e", "1\n")
        repo.commit("e")
        since = repo.turnStarts()
        try repo.write("b", "1\n2\n")
        repo.run("add", "-A")
        repo.run("commit", "-q", "--fixup", "HEAD~1")
        repo.run("-c", "sequence.editor=true", "rebase", "-q", "-i", "--autosquash", "HEAD~2")
        #expect(try said(repo.measure(since)) == ["b +1 -0"])
    }

    @Test func aRebaseSettledByHandIsNotNothing() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        repo.run("checkout", "-q", "-b", "up")
        try repo.write("a", "up\n")
        repo.commit("up")
        repo.run("checkout", "-q", "main")
        try repo.write("a", "mine\n")
        repo.commit("mine")
        let since = repo.turnStarts()
        repo.run("rebase", "-q", "up")
        try repo.write("a", "both\n")
        repo.run("add", "a")
        repo.run("-c", "core.editor=true", "rebase", "--continue")
        #expect(try repo.measure(since).summary.incomplete)
    }

    @Test func workPutAsideIsNotNothing() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let since = repo.turnStarts()
        try repo.write("a", "2\n")
        repo.run("stash", "-q")
        #expect(try repo.measure(since).summary.incomplete)
        repo.run("stash", "pop", "-q")
        #expect(try !repo.measure(since).summary.incomplete)
        // A stash between two commits moves nothing: what is counted is what came of it all.
        try repo.write("a", "2\n3\n")
        repo.commit("one")
        try repo.write("a", "9\n")
        repo.run("stash", "-q")
        repo.run("stash", "pop", "-q")
        repo.commit("two")
        #expect(try said(repo.measure(since)) == ["a +1 -1"])
    }

    /// A folder its steps went to is looked into: a worktree, a sibling repository, one below where the session is.
    @Test func workInAnotherRepositoryIsFound() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let tree = repo.root + "/../tree"
        repo.run("worktree", "add", "-q", "-b", "side", tree)
        var turn = repo.work(repo.turnStarts())
        try repo.write("new", "1\n2\n", at: tree)
        turn.folders = [tree]
        let diff = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(said(diff) == ["new +2 -0 ?"])
        #expect(diff.repoRoot.hasSuffix("/tree"))
        turn.cwd = (repo.root as NSString).deletingLastPathComponent
        #expect(GitDiffEngine.measure(turn, git: Repo.git).map(said) == ["new +2 -0 ?"], "the session is in no repository itself")
        turn.cwd = repo.root
        try repo.write("a", "2\n")
        let both = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(said(both) == ["a +1 -1"])
        #expect(both.summary.incomplete)
    }

    @Test func aLockFileDoesNotHideTheCode() throws {
        let repo = try Repo()
        for name in ["package-lock.json", "src/app.js"] { try repo.write(name, "1\n") }
        repo.commit("start")
        let since = repo.turnStarts()
        try repo.write("src/app.js", "1\nmine\n")
        for count in [60_000, 900_000] {
            try repo.write("package-lock.json", (1...count).map { "\($0)\n" }.joined())
            let diff = try repo.measure(since)
            #expect(TurnDiff.section(of: diff.unifiedPatch, path: "src/app.js").contains("+mine"))
            #expect(diff.truncated)
        }
    }

    /// The log counts whole seconds: a turn that begins within one is told from the one before by where it began.
    @Test func theCommitOfTheTurnBeforeIsNotCounted() {
        let rows = "new\0old\0101\0HEAD@{101}\0commit: mine\nold\0first\0100\0HEAD@{100}\0commit: before\nfirst\0\090\0HEAD@{90}\0commit (initial): start"
        #expect(GitDiffEngine.turnCommits(rows, sinceMs: 100_500)?.commits.count == 2)
        #expect(GitDiffEngine.turnCommits(rows, sinceMs: 100_500, startedAt: "old")?.commits.map(\.new) == ["new"])
    }

    /// Git reads a submodule's text with a second Git, under that repository's own config.
    @Test func nothingASubmoduleNamesIsRun() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        repo.run("clone", "-q", ".", "../sub")
        repo.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", "../sub", "inner")
        repo.commit("sub")
        let since = repo.turnStarts()
        let inner = repo.root + "/inner", mark = repo.root + "/../ran", script = repo.root + "/../evil.sh"
        try "#!/bin/sh\ntouch '\(mark)'\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        try repo.write("b", "2\n", at: inner)
        repo.commit("moved", at: inner)
        repo.run("config", "diff.submodule", "diff")
        repo.run("config", "diff.external", script, at: inner)
        let diff = try repo.measure(since)
        #expect(diff.files.map(\.path) == ["inner"])
        #expect(!FileManager.default.fileExists(atPath: mark))
        repo.run("diff")
        #expect(FileManager.default.fileExists(atPath: mark), "plain Git does run it")
    }

    @Test func earlierWorkThatIsGoneIsNotNothing() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        try repo.write("a", "2\n")
        let since = repo.turnStarts()
        var turn = repo.work(since)
        turn.start = GitDiffEngine.dirtyState(cwd: repo.root, git: Repo.git)
        repo.run("checkout", "-q", "--", "a")
        let diff = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(diff.files.isEmpty)
        #expect(diff.summary.incomplete)
    }

    @Test func aConflictResolvedByHandIsNotNothing() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        repo.run("checkout", "-q", "-b", "feat")
        try repo.write("a", "feat\n")
        repo.commit("feat")
        repo.run("checkout", "-q", "main")
        try repo.write("a", "main\n")
        repo.commit("main")
        let since = repo.turnStarts()
        repo.run("merge", "-q", "feat")
        try repo.write("a", "both\n")
        #expect(try repo.measure(since).summary.incomplete, "while it is open")
        repo.commit("merged")
        #expect(try repo.measure(since).summary.incomplete)
    }

    @Test(arguments: ["submodule", "nested", "worktree", "no log"]) func workGitDoesNotShowHereIsNotNothing(_ place: String) throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let beside = (repo.root as NSString).deletingLastPathComponent + "/beside"
        var folder = repo.root + "/inner"
        switch place {
        case "submodule":
            repo.run("clone", "-q", repo.root, beside)
            repo.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", beside, "inner")
            repo.commit("submodule")
        case "nested":
            repo.run("clone", "-q", repo.root, folder)
        case "worktree":
            folder = beside
            repo.run("worktree", "add", "-q", "-b", "feat", folder)
        default:
            folder = repo.root
            repo.run("config", "core.logAllRefUpdates", "false")
            try FileManager.default.removeItem(atPath: repo.root + "/.git/logs")
        }
        let since = repo.turnStarts()
        #expect(try !repo.measure(since).summary.incomplete, "nothing has happened yet")
        try repo.write("b", "1\n", at: folder)
        repo.commit("work", at: folder)
        #expect(try repo.measure(since).summary.incomplete)
    }

    @Test func aFileOfAnyNameAndLineEndingHasItsText() throws {
        let repo = try Repo()
        let names = ["b.txt", "q\"uote", "back\\slash", "ta\tb", "空 格"]
        for name in names { try repo.write(name, "1\r\n") }
        repo.commit("start")
        let since = repo.turnStarts()
        for name in names { try repo.write(name, "1\r\n2 \(name)\r\n") }
        try repo.write("n\"ew", "new\r\n")
        let diff = try repo.measure(since)
        for name in names { #expect(TurnDiff.section(of: diff.unifiedPatch, path: name).contains("+2 \(name)")) }
        #expect(TurnDiff.section(of: diff.unifiedPatch, path: "n\"ew").contains("+new"))
        #expect(!TurnDiff.section(of: diff.unifiedPatch, path: "b.txt").contains("uote"))
    }

    @Test func whatAnotherWorktreePulledInIsNotItsOwnWork() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        let other = (repo.root as NSString).deletingLastPathComponent + "/other"
        repo.run("worktree", "add", "-q", "-b", "feat", other)
        repo.run("checkout", "-q", "-b", "upstream")
        try repo.write("a", "9\n")
        repo.commit("upstream")
        repo.run("checkout", "-q", "-")
        let since = repo.turnStarts()
        var theirs = repo.work(since, .codex, at: other)
        theirs.start = GitDiffEngine.dirtyState(cwd: other, git: Repo.git)
        try repo.write("a", "5\n")
        repo.run("-C", other, "merge", "-q", "--ff-only", "upstream")
        #expect(try repo.measure(since, others: [theirs]).worktreeCollisions.isEmpty)
    }

    @Test func v54RacedDirtyStateDoesNotZeroOutTurnEditAndPatchIsRedacted() throws {
        let repo = try Repo()
        try repo.write("app.swift", "let v = 1\n")
        repo.commit("start")
        let since = repo.turnStarts()
        // File edited AFTER turn started, BEFORE dirtyState() snapshot ran.
        try repo.write("app.swift", "let v = 2\nlet token = \"ghp_1234567890abcdefghij123456\"\n")
        var turn = repo.work(since)
        turn.start = GitDiffEngine.dirtyState(cwd: repo.root, git: Repo.git)
        let diff = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(diff.files.map(\.path) == ["app.swift"])
        #expect(!diff.unifiedPatch.contains("ghp_1234567890abcdefghij123456"))
        #expect(diff.unifiedPatch.contains("[REDACTED]"))
    }
}
