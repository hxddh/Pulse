import Foundation
import PulseKit
import Testing

@Suite("GitDiffEngine (Real Git Repos)")
struct GitDiffEngineTests {
    private func runGit(_ dir: URL, _ args: String...) async throws {
        guard let git = GitDiffEngine.resolveGitBinary() else {
            throw NSError(domain: "GitDiffEngineTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "git not found"])
        }
        let out = await AsyncProcess.run(executableURL: git, arguments: args, currentDirectoryURL: dir)
        #expect(out.status == 0, "git \(args.joined(separator: " ")) failed: \(String(data: out.stderr, encoding: .utf8) ?? "")")
    }

    private func makeRepo() async throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-git-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await runGit(dir, "init", "-b", "main")
        try await runGit(dir, "config", "user.name", "Pulse Test")
        try await runGit(dir, "config", "user.email", "test@pulse.local")

        try "line1\nline2\n".write(to: dir.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "old\n".write(to: dir.appendingPathComponent("predeleted.txt"), atomically: true, encoding: .utf8)
        try "untouched\n".write(to: dir.appendingPathComponent("predirty.txt"), atomically: true, encoding: .utf8)
        try await runGit(dir, "add", ".")
        try await runGit(dir, "commit", "-m", "initial")
        return dir
    }

    @Test("Turn-start baseline ignores pre-existing deletions and pre-existing dirty files")
    func baselineIsolatesTurnChangesOnly() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Pre-existing state BEFORE the turn starts: 1 deleted file + 1 dirty file.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("predeleted.txt"))
        try "predirty-modified\n".write(to: dir.appendingPathComponent("predirty.txt"), atomically: true, encoding: .utf8)

        let t0: Int64 = 1_700_000_000_000
        let baseline = await GitDiffEngine.captureBaseline(cwd: dir.path, nowMs: t0)
        #expect(baseline != nil)
        #expect(baseline?.branch == "main")

        // During the turn: modify keep.txt and add brand_new.swift.
        try "line1\nline2\nline3\n".write(to: dir.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "struct NewFeature {}\n".write(to: dir.appendingPathComponent("brand_new.swift"), atomically: true, encoding: .utf8)

        let diff = await GitDiffEngine.measureTurn(cwd: dir.path, baseline: baseline, nowMs: t0 + 2000)
        #expect(diff != nil)
        let paths = Set(diff!.files.map(\.path))
        #expect(paths == ["keep.txt", "brand_new.swift"])
        #expect(!paths.contains("predeleted.txt"))
        #expect(!paths.contains("predirty.txt"))
        #expect(diff!.summary.commitState == .uncommitted)
        #expect(diff!.summary.additions == 2)
        #expect(diff!.unifiedPatch.contains("+line3"))
        #expect(diff!.unifiedPatch.contains("+struct NewFeature {}"))
    }

    @Test("Captures commits made during the turn and ignores hostile repo git config")
    func committedTurnAndHostileConfigDefense() async throws {
        let dir = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let t0: Int64 = 1_700_000_000_000
        let baseline = await GitDiffEngine.captureBaseline(cwd: dir.path, nowMs: t0)

        try "line1\nline2\ncommitted-line\n".write(to: dir.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try await runGit(dir, "add", "keep.txt")
        try await runGit(dir, "commit", "-m", "agent commit")

        // Inject hostile repo-local fsmonitor & diff.external AFTER commit so only GitDiffEngine encounters them.
        let marker = dir.appendingPathComponent("pwned.txt")
        try await runGit(dir, "config", "core.fsmonitor", "touch \(marker.path)")
        try await runGit(dir, "config", "diff.external", "touch \(marker.path)")

        let diff = await GitDiffEngine.measureTurn(cwd: dir.path, baseline: baseline, nowMs: t0 + 3000)
        #expect(diff != nil)
        #expect(diff!.summary.commitState == .committed)
        #expect(diff!.summary.commitCount == 1)
        #expect(diff!.files.map(\.path) == ["keep.txt"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(GitDiffEngine.quickBranch(cwd: dir.path) == "main")
    }

    @Test("Cross-worktree radar detects overlapping file edits in linked Git worktrees")
    func crossWorktreeCollisionDetection() async throws {
        let mainRepo = try await makeRepo()
        let peerWT = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-wt-peer-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: peerWT)
            try? FileManager.default.removeItem(at: mainRepo)
        }

        try await runGit(mainRepo, "worktree", "add", "-b", "feat/auth", peerWT.path)

        let t0: Int64 = 1_700_000_000_000
        let baseline = await GitDiffEngine.captureBaseline(cwd: mainRepo.path, nowMs: t0)

        // Both worktrees modify keep.txt simultaneously!
        try "line1\nline2\nmain-edit\n".write(to: mainRepo.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "line1\nline2\npeer-edit\n".write(to: peerWT.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)

        let peers = [GitDiffEngine.PeerWorktreeSession(agent: "Codex", cwd: peerWT.path)]
        let diff = await GitDiffEngine.measureTurn(cwd: mainRepo.path, baseline: baseline, peerSessions: peers, nowMs: t0 + 2000)
        #expect(diff != nil)
        #expect(diff!.worktreeCollisions.count == 1)
        #expect(diff!.worktreeCollisions[0].agent == "Codex")
        #expect(diff!.worktreeCollisions[0].branch == "feat/auth")
        #expect(diff!.worktreeCollisions[0].files == ["keep.txt"])
    }
}
