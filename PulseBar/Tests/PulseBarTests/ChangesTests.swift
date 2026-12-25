import Foundation
import Testing
@testable import PulseKit

/// A real repository in a temporary folder, driven by the real `git`.
final class Repo {
    let root: String
    static let git = GitChanges.executable() ?? "/usr/bin/git"

    init(_ name: String = "repo") throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("pulse-changes-\(UUID().uuidString)/\(name)")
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

    /// The moment a turn starts: Git's log counts whole seconds, so the
    /// work before it is let go into an earlier one.
    func turnStarts() -> Int64 {
        Thread.sleep(forTimeInterval: 2.1)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        Thread.sleep(forTimeInterval: 0.05)
        return now
    }

    func measure(_ since: Int64, at folder: String? = nil) throws -> TurnChanges {
        try #require(GitChanges.measure(root: folder ?? root, sinceMs: since, git: Self.git))
    }
}

@Suite("What a turn changed, from Git")
struct GitChangesTests {
    /// However a file was written — an edit tool, a shell command — it is
    /// counted; what was already changed before the turn is not.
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

        let changes = try repo.measure(since)
        #expect(changes.files == [
            TurnChanges.File(path: "both", added: 2, removed: 0, uncommitted: true),
            TurnChanges.File(path: "done", added: 1, removed: 0, committed: true),
            TurnChanges.File(path: "edited", added: 1, removed: 1, uncommitted: true),
            TurnChanges.File(path: "gone", added: 0, removed: 1, uncommitted: true),
            TurnChanges.File(path: "新 file.txt", added: 2, removed: 0, uncommitted: true, untracked: true),
        ])
        #expect(changes.said(reported: 0, lang: .zh) == ["改了 5 个文件", "+6 −2", "部分未提交"])
        #expect(repo.run("status", "--porcelain").contains("both"), "nothing was written to the repository")
    }

    @Test func aTurnThatTouchedNothingSaysSo() throws {
        let repo = try Repo()
        try repo.write("a", "1\n")
        repo.commit("start")
        try repo.write("a", "2\n")
        let changes = try repo.measure(repo.turnStarts())
        #expect(changes.files.isEmpty)
        #expect(changes.said(reported: 0, lang: .zh) == ["这个仓库里没有文件改动"])
        #expect(changes.said(reported: 2, lang: .zh) == [], "the agent's events named files Git does not see: no claim")
    }

    /// Work pulled in during the turn is not the agent's; a rebase of its
    /// own commit onto it leaves that commit's file.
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
        let changes = try repo.measure(since)
        #expect(changes.files == [TurnChanges.File(path: "mine", added: 1, removed: 0, committed: true)])

        let merged = repo.turnStarts()
        repo.run("checkout", "-q", "-b", "more", "HEAD~1")
        repo.run("merge", "-q", "--ff-only", "main")
        #expect(try repo.measure(merged).files.isEmpty, "a fast-forward made nothing")
    }

    /// Committed on a branch, then back to main: the work is still told.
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
        let changes = try repo.measure(since)
        #expect(changes.files == [
            TurnChanges.File(path: "a", added: 1, removed: 0, committed: true),
            TurnChanges.File(path: "b", added: 1, removed: 0, uncommitted: true, untracked: true),
        ])
        let patch = try #require(GitChanges.patch(changes.files[0], in: changes, git: Repo.git))
        #expect(patch.lines == [.init(.context, 1, "1"), .init(.added, 2, "2")])
    }

    /// The same file changed upstream and by the turn: only the turn's lines,
    /// after a rebase as after a merge.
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
        let changes = try repo.measure(since)
        #expect(changes.files == [TurnChanges.File(path: "a", added: 1, removed: 1, committed: true)])
        let patch = try #require(GitChanges.patch(changes.files[0], in: changes, git: Repo.git))
        #expect(patch.lines.filter { $0.kind != .context }.map(\.text) == ["end", "MINE"])
    }

    /// Committed on a branch, then changed again back on main: both are told.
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
        let changes = try repo.measure(since)
        #expect(changes.files == [TurnChanges.File(path: "a", added: 2, removed: 0, committed: true, uncommitted: true)])
        #expect(changes.said(reported: 0, lang: .zh).last == "部分未提交")
        let patch = try #require(GitChanges.patch(changes.files[0], in: changes, git: Repo.git))
        #expect(patch.lines.filter { $0.kind == .added }.map(\.text) == ["feature", "loose"])
    }

    /// A log cut before the turn began is no answer, never "nothing changed".
    @Test func aCutLogIsNoAnswer() {
        let rows = (0..<4).map { "h\($0)\0h\($0 + 1)\0100\0HEAD@{\(200 - $0)}\0checkout: moving from a to b" }.joined(separator: "\n")
        #expect(GitChanges.turnCommits(rows, sinceMs: 100_000, limit: 4) == nil)
        #expect(GitChanges.turnCommits(rows, sinceMs: 100_000, limit: 5) != nil, "the whole log, shorter than the limit")
        #expect(GitChanges.turnCommits(rows, sinceMs: 199_000, limit: 4) != nil, "it reaches past the turn's start")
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
        #expect(try repo.measure(since).files.map(\.path) == ["a"])
    }

    @Test func aRepositoryWithoutACommitIsRead() throws {
        let repo = try Repo()
        let since = repo.turnStarts()
        try repo.write("a", "1\n")
        #expect(try repo.measure(since).files.map(\.path) == ["a"])
        repo.commit("first")
        let first = try repo.measure(since)
        #expect(first.files == [TurnChanges.File(path: "a", added: 1, removed: 0, committed: true)])
        #expect(GitChanges.measure(root: "/", sinceMs: since, git: Repo.git) == nil, "no repository, nothing said")
    }

    /// An agent can write the repository's config from inside its sandbox;
    /// Pulse is outside it. Nothing that config names may run.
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
        try? FileManager.default.removeItem(atPath: mark)
        try repo.write("a", "1\n2\n")
        try repo.write("b", "1\n")
        let changes = try repo.measure(since)
        #expect(changes.files.map(\.path) == ["a", "b"])
        for file in changes.files { #expect(GitChanges.patch(file, in: changes, git: Repo.git)?.lines.isEmpty == false) }
        #expect(!FileManager.default.fileExists(atPath: mark))
        repo.run("status")
        #expect(FileManager.default.fileExists(atPath: mark), "plain Git does run them")
    }

    @Test func twoWorktreesShareOneRepository() throws {
        let repo = try Repo()
        try repo.write("dir/a", "1\n")
        repo.commit("start")
        let other = (repo.root as NSString).deletingLastPathComponent + "/other"
        repo.run("worktree", "add", "-q", other)
        let since = repo.turnStarts()
        try repo.write("dir/a", "2\n")
        try repo.write("dir/a", "3\n", at: other)
        try repo.write("dir/b", "3\n", at: other)
        #expect(GitChanges.root(cwd: other + "/dir") == other)
        #expect(GitChanges.commonFolder(root: other, git: Repo.git) == GitChanges.commonFolder(root: repo.root, git: Repo.git))
        let clashes = TurnOverlap.clashes(try repo.measure(since), [(.codex, try repo.measure(since, at: other))])
        #expect(clashes == [TurnChanges.Clash(agent: .codex, path: "dir/a")])
    }

    /// `/usr/bin/git` is a stub that asks to install the developer tools.
    @Test func theStubIsNeverRun() {
        #expect(GitChanges.executable(isExecutable: { $0 == "/usr/bin/git" }, developerFolder: nil) == nil)
        #expect(GitChanges.executable(isExecutable: { _ in true }, developerFolder: "/Dev") == "/Dev/usr/bin/git")
    }
}

@Suite("Changes, as they are said and drawn")
struct ChangesModelTests {
    private let now: Int64 = 1_800_000_000_000
    private let two = [
        TurnChanges.File(path: "src/auth.ts", added: 120, removed: 34, uncommitted: true),
        TurnChanges.File(path: "logo.png", uncommitted: true),
    ]

    private func work(_ agent: AgentID, _ root: String, _ start: Int64, _ end: Int64? = nil) -> TurnOverlap.Work {
        TurnOverlap.Work(key: SessionKey(agent, "s"), root: root, startMs: start, endMs: end)
    }

    @Test func aResultSaysWhatGitSaw() {
        var row = AgentRow(key: SessionKey(.claude, "s"), status: .yourTurn(sinceMs: now))
        let facts = SessionFacts(turnStartMs: now - 5 * 60_000, turnFiles: ["a"])
        var changes = TurnChanges(root: "/w", files: two)
        changes.sharedWith = [.codex, .codex]
        let face = TrayRowModel.make(.init(row: row, facts: facts, changes: changes, expanded: true, lang: .zh, nowMs: now))
        #expect(face.facts == "用时 5分钟 · 改了 2 个文件 · +120 −34 · 未提交")
        #expect(face.caution == "Codex 也在这个文件夹里干活，改动里可能有它的")
        #expect(face.canShowChanges)
        #expect(face.accessibilityLabel.contains("Codex"))

        let none = TrayRowModel.make(.init(row: row, facts: SessionFacts(turnStartMs: now), changes: TurnChanges(root: "/w"), expanded: true, lang: .zh, nowMs: now))
        #expect(none.facts == "这个仓库里没有文件改动")
        #expect(!none.canShowChanges)

        // Not read (the turn ended before Pulse was running): the agent's own
        // count, and the window still opens in a repository.
        let unread = TrayRowModel.make(.init(row: row, facts: facts, expanded: true, lang: .zh, nowMs: now))
        #expect(unread.facts == "用时 5分钟 · 改了 1 个文件")
        #expect(!unread.canShowChanges)
        row.branch = "main"
        #expect(TrayRowModel.make(.init(row: row, facts: facts, expanded: true, lang: .zh, nowMs: now)).canShowChanges)
        row.status = .running(stalled: false)
        let running = TrayRowModel.make(.init(row: row, facts: facts, together: [.codex], lang: .zh, nowMs: now))
        #expect(running.caution == "和 Codex 在同一个文件夹里")
        #expect(!running.canShowChanges)
    }

    @Test func aClashNamesTheFile() {
        var changes = TurnChanges(root: "/w", files: two)
        changes.clashes = [.init(agent: .codex, path: "src/auth.ts")]
        #expect(changes.caution(lang: .zh) == "Codex 也改了 auth.ts")
        changes.clashes.append(.init(agent: .codex, path: "logo.png"))
        #expect(changes.caution(lang: .zh) == "Codex 也改了 auth.ts 等，另有 1 个")
    }

    @Test func sessionsMeetOnlyInOneFolderAtOneTime() {
        let mine = work(.claude, "/w", 100, 200)
        #expect(TurnOverlap.shared(mine, among: [mine, work(.codex, "/w", 150)]) == [.codex])
        #expect(TurnOverlap.shared(mine, among: [work(.codex, "/w", 50, 99)]) == [])
        #expect(TurnOverlap.shared(mine, among: [work(.codex, "/w", 201)]) == [])
        #expect(TurnOverlap.shared(mine, among: [work(.codex, "/other", 150)]) == [])
        #expect(TurnOverlap.shared(mine, among: [work(.codex, "/w", 0)]) == [], "an unknown start proves nothing")
        let live = TurnOverlap.together([work(.claude, "/w", 1), work(.codex, "/w", 2), work(.pi, "/x", 1), work(.qwen, "/w", 1, 5)])
        #expect(live == [SessionKey(.claude, "s"): [.codex], SessionKey(.codex, "s"): [.claude]])
    }

    @Test func aPatchIsReadIntoLines() {
        let patch = FilePatch.parse("""
        diff --git a/x b/x
        --- a/x
        +++ b/x
        @@ -1,2 +1,2 @@ func
         one
        --- two
        +++ three\r
        @@ -9 +9,2 @@
        +ten
        \\ No newline at end of file

        """)
        #expect(patch.lines == [
            .init(.context, 1, "one"), .init(.removed, 2, "-- two"), .init(.added, 2, "++ three"),
            .init(.gap, nil, ""), .init(.added, 9, "ten"),
        ])
        #expect(FilePatch.whole("a\n\nb\n").lines.map(\.text) == ["a", "", "b"])
        let long = FilePatch.whole(String(repeating: "x\n", count: FilePatch.maxLines + 1))
        #expect(long.cut && long.lines.count == FilePatch.maxLines)
    }

    @Test func theChangesKeyOpensOnlyAResultWithChanges() {
        let rows = [TrayKeys.Row(key: "result", hasChanges: true), TrayKeys.Row(key: "running")]
        #expect(TrayKeys.reduce(.init(selected: "result"), .changes, rows: rows).effect == .showChanges("result"))
        #expect(TrayKeys.reduce(.init(selected: "running"), .changes, rows: rows).effect == nil)
        #expect(TrayKeys.key(keyCode: 16, characters: "y", command: true) == .changes)
    }

    @Test func theBannerSaysWhatChanged() {
        let row = AgentRow(key: SessionKey(.claude, "s"), status: .yourTurn(sinceMs: now))
        let banner = ResultBanner.make([row], facts: { _ in SessionFacts(lastWords: "Done.") }, changes: { _ in TurnChanges(root: "/w", files: two) }, lang: .zh)
        #expect(banner?.body == "Done.\n改了 2 个文件 · +120 −34 · 未提交")
    }
}
