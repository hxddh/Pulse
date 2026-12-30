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
        turn.start = try #require(GitDiffEngine.dirtyState(cwd: repo.root, git: Repo.git))
        try repo.write("both", "1\n2\n3\n")
        try repo.write("new", "1\n")
        repo.run("commit", "-q", "-a", "-m", "all of it")
        let diff = try #require(GitDiffEngine.measure(turn, git: Repo.git))
        #expect(said(diff) == ["both +2 -0", "new +1 -0 ?"])
        #expect(diff.files.map(\.hadEarlierEdits) == [true, false])
        #expect(!diff.unifiedPatch.contains("a/mine"))
        #expect(!diff.summary.incomplete)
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
}
