import Darwin
import Foundation
import PulseKit
import Testing

@Suite("SQLiteStore & WakeSocket")
struct SQLiteStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Appends events atomically with 0600 permissions inside 0700 dir")
    func appendAndReadRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteStore(directory: dir)
        let seq1 = try store.appendEvent(PulseEvent(
            tsMs: 1_700_000_001_000,
            agent: .claude,
            kind: .working,
            eventName: "UserPromptSubmit",
            sessionID: "s1",
            cwd: "/tmp/proj",
            pid: 4242,
            landing: LandingHandle(tmuxPane: "%3", tty: "/dev/ttys004", hostBundleID: "com.mitchellh.ghostty"),
            message: "Fix auth token refresh"
        ))
        let seq2 = try store.appendEvent(PulseEvent(
            tsMs: 1_700_000_002_000,
            agent: .claude,
            kind: .turn,
            eventName: "Stop",
            sessionID: "s1",
            cwd: "/tmp/proj",
            pid: 4242,
            message: "Done.\nAll tests pass."
        ))

        #expect(seq1 == 1)
        #expect(seq2 == 2)

        let events = try store.readEvents(afterSeq: 0)
        #expect(events.count == 2)
        #expect(events[0].landing.tmuxPane == "%3")
        #expect(events[1].message == "Done.\nAll tests pass.")

        // Check permissions: 0700 directory, 0600 sqlite file.
        var dirStat = stat()
        #expect(Darwin.lstat(dir.path, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        var dbStat = stat()
        #expect(Darwin.lstat(store.databaseURL.path, &dbStat) == 0)
        #expect((dbStat.st_mode & 0o777) == 0o600)
    }

    @Test("Materialized snapshot and cached TurnDiff round-trip cleanly")
    func snapshotAndDiffPersistence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteStore(directory: dir)
        let key = SessionKey(agent: .codex, sessionID: "c1", cwd: "/tmp/repo")
        let rec = SessionRecord(
            key: key,
            agent: .codex,
            sessionID: "c1",
            cwd: "/tmp/repo",
            branch: "main",
            status: .ready(TurnOutcome(failed: false, endedAtMs: 5000, summary: "Implemented feature")),
            firstPrompt: "Build feature",
            lastEventMs: 5000
        )

        try store.saveSnapshot(sessions: [rec], lastSeq: 42)
        let loaded = try store.loadSnapshot()
        #expect(loaded.lastSeq == 42)
        #expect(loaded.sessions == [rec])

        let diff = TurnDiff(
            repoRoot: "/tmp/repo",
            branch: "main",
            summary: DiffSummary(fileCount: 1, additions: 10, deletions: 2, commitState: .uncommitted),
            files: [DiffFile(path: "a.swift", additions: 10, deletions: 2)],
            unifiedPatch: "+let x = 1\n",
            capturedAtMs: 5000
        )
        try store.saveDiff(diff, forKey: key, endedAtMs: 5000)
        #expect(try store.loadDiff(forKey: key, endedAtMs: 5000) == diff)

        // The session's next turn has its own; the first keeps what it changed.
        var next = diff
        next.unifiedPatch = "+let y = 2\n"
        try store.saveDiff(next, forKey: key, endedAtMs: 9000)
        #expect(try store.loadDiff(forKey: key, endedAtMs: 5000) == diff)
        #expect(try store.loadDiff(forKey: key, endedAtMs: 9000) == next)
        #expect(try store.loadDiff(forKey: key, endedAtMs: 7000) == nil)
    }

    @Test("Hooks that open the store at the same moment lose no event")
    func concurrentHooksLoseNothing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let failures = LockedCount()
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            do {
                let store = try SQLiteStore(directory: dir)
                _ = try store.appendEvent(PulseEvent(tsMs: Int64(i + 1), agent: .claude, kind: .tool, eventName: "PostToolUse", sessionID: "s\(i)"))
            } catch {
                failures.add()
            }
        }
        #expect(failures.value == 0)
        #expect(try SQLiteStore(directory: dir).readEvents(afterSeq: 0).count == 40)
    }

    @Test("Prunes events older than 24 hours")
    func pruneOldEvents() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteStore(directory: dir)
        let now: Int64 = 1_800_000_000_000
        let oldTs = now - SQLiteStore.retentionMs - 10_000

        try store.appendEvent(PulseEvent(tsMs: oldTs, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "old"))
        try store.appendEvent(PulseEvent(tsMs: now, agent: .claude, kind: .working, eventName: "UserPromptSubmit", sessionID: "new"))

        store.prune(nowMs: now)
        let remaining = try store.readEvents(afterSeq: 0)
        #expect(remaining.count == 1)
        #expect(remaining[0].sessionID == "new")
    }

    @Test("WakeSocket non-blocking datagram ping delivers cleanly")
    func wakeSocketPing() async throws {
        // Keep path well under macOS sockaddr_un.sun_path 104-byte limit.
        let dir = URL(fileURLWithPath: "/tmp/pw-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = WakeSocketServer(directory: dir)
        defer { server.stop() }

        let received = await withCheckedContinuation { continuation in
            let resumed = LockedFlag()
            let started = server.start {
                if resumed.trySet() {
                    continuation.resume(returning: true)
                }
            }
            #expect(started)
            let sent = WakeSocketClient.ping(directory: dir)
            #expect(sent)
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
                if resumed.trySet() {
                    continuation.resume(returning: false)
                }
            }
        }
        #expect(received)
    }
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
