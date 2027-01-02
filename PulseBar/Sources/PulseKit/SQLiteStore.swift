import Darwin
import Foundation
import SQLite3
import os

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

package struct AgentDiagnostic: Equatable, Codable, Sendable {
    package var lastHeardMs: Int64?
    package var lastHeardEvent: String?
    package var lastIgnoredMs: Int64?
    package var lastIgnoredReason: String?

    package init(
        lastHeardMs: Int64? = nil,
        lastHeardEvent: String? = nil,
        lastIgnoredMs: Int64? = nil,
        lastIgnoredReason: String? = nil
    ) {
        self.lastHeardMs = lastHeardMs
        self.lastHeardEvent = lastHeardEvent
        self.lastIgnoredMs = lastIgnoredMs
        self.lastIgnoredReason = lastIgnoredReason
    }
}

package struct StoreDiagnostics: Equatable, Codable, Sendable {
    package var eventCount: Int
    package var lastSeq: Int64
    package var databaseBytes: Int64
    package var agents: [AgentID: AgentDiagnostic]

    package init(
        eventCount: Int = 0,
        lastSeq: Int64 = 0,
        databaseBytes: Int64 = 0,
        agents: [AgentID: AgentDiagnostic] = [:]
    ) {
        self.eventCount = eventCount
        self.lastSeq = lastSeq
        self.databaseBytes = databaseBytes
        self.agents = agents
    }
}

/// Single-file SQLite WAL store replacing the legacy 17-column TSV log + snapshot.json.
/// Thread-safe, atomic across processes (`pulse-hook` + `PulseBar`), 0600 permissions inside 0700 dir.
package final class SQLiteStore: @unchecked Sendable {
    package static let schemaVersion = 1
    package static let retentionMs: Int64 = 24 * 60 * 60 * 1000 // 24 hours for raw events
    package static let historyRetentionMs: Int64 = 14 * 24 * 60 * 60 * 1000 // 14 days for reviewed turns & diffs
    package static let maxRetainedEvents = 5000
    package static let maxChangesBytes: Int64 = 64 * 1024 * 1024
    private static let damagedPrefix = "pulse-damaged-"
    private static let maxFreeBytes: Int64 = 16 * 1024 * 1024

    package let directory: URL
    package let databaseURL: URL

    private let lock = OSAllocatedUnfairLock()
    private var db: OpaquePointer?
    /// Which file `db` has open: another process may have put a damaged one aside.
    private var openedFile: ino_t = 0
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    package static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["PULSE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty
        {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Pulse", isDirectory: true)
    }

    package init(directory: URL = SQLiteStore.defaultDirectory()) throws {
        self.directory = directory
        self.databaseURL = directory.appendingPathComponent("pulse.sqlite", isDirectory: false)
        try Self.ensurePrivateDirectory(directory)
        try lock.withLock { try openUnlocked() }
    }

    deinit {
        lock.withLock { closeUnlocked() }
    }

    // MARK: - Setup & Security

    package static func ensurePrivateDirectory(_ dir: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        _ = Darwin.chmod(dir.path, 0o700)
    }

    // MARK: - A Damaged File

    /// Where a damaged log was put aside — by the app or by a hook — until `acknowledgeRecovery`.
    package var recoveredFrom: URL? {
        (try? healing { getMetaUnlocked("recovered_from").map { directory.appendingPathComponent($0) } }) ?? nil
    }

    package func acknowledgeRecovery() {
        _ = try? healing { try execUnlocked("DELETE FROM meta WHERE k = 'recovered_from';") }
    }

    private func openUnlocked() throws {
        do {
            try holdingFolder(LOCK_SH) { try openAndMigrateUnlocked() }
        } catch StoreError.damaged {
            try recoverUnlocked()
        }
    }

    /// Opening shares the folder; putting a damaged file aside has it alone. So nobody opens one file and then
    /// takes the next one for it.
    private func holdingFolder(_ how: Int32, _ body: () throws -> Void) throws {
        let folder = Darwin.open(directory.path, O_RDONLY | O_CLOEXEC)
        guard folder >= 0 else { throw StoreError.sqlite("cannot open \(directory.path)") }
        defer { Darwin.close(folder) }
        guard flock(folder, how) == 0 else { throw StoreError.sqlite("cannot lock \(directory.path)") }
        try body()
    }

    /// Runs `body`; once more on a new file when the one it met is damaged, or is no longer the log.
    private func healing<T>(_ body: () throws -> T) throws -> T {
        try lock.withLockUnchecked {
            if db == nil || fileID() != openedFile { try openUnlocked() }
            do {
                return try body()
            } catch StoreError.damaged {
                try recoverUnlocked()
                return try body()
            }
        }
    }

    private func fileID() -> ino_t? {
        var info = stat()
        return Darwin.lstat(databaseURL.path, &info) == 0 ? info.st_ino : nil
    }

    /// Puts the damaged file aside, whole, and begins a new one — whoever comes first: another process that met
    /// the same damage finds a new file and uses it.
    private func recoverUnlocked() throws {
        let damaged = openedFile
        closeUnlocked()
        try holdingFolder(LOCK_EX) {
            if fileID() == damaged {
                let name = "\(Self.damagedPrefix)\(Int64(Date().timeIntervalSince1970 * 1000)).sqlite"
                for suffix in ["-wal", "-shm", ""] {
                    _ = Darwin.rename(databaseURL.path + suffix, directory.appendingPathComponent(name + suffix).path)
                }
            }
            try openAndMigrateUnlocked()
        }
    }

    /// A new log beside a damaged one takes its place: it says so, and its numbers go on past any the lost one gave
    /// out, so whoever remembers the last one read still sees what comes next.
    private func succeedDamagedUnlocked() throws {
        guard let db, scalarInt64(db, "SELECT COUNT(*) FROM sqlite_sequence;") == 0,
              let name = try FileManager.default.contentsOfDirectory(atPath: directory.path)
              .filter({ $0.hasPrefix(Self.damagedPrefix) && $0.hasSuffix(".sqlite") }).max()
        else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        try execUnlocked("INSERT INTO sqlite_sequence SELECT 'events', \(now) WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence);")
        try setMetaUnlocked("recovered_from", name)
    }

    private func closeUnlocked() {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    private func openAndMigrateUnlocked() throws {
        closeUnlocked()
        // Refuse symlinked database paths.
        var st = stat()
        if Darwin.lstat(databaseURL.path, &st) == 0 {
            if (st.st_mode & S_IFMT) != S_IFREG {
                throw StoreError.unsafePath(databaseURL.path)
            }
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite open failed (\(rc))"
            if let handle { sqlite3_close_v2(handle) }
            throw StoreError.sqlite(msg)
        }
        self.db = handle
        openedFile = fileID() ?? 0
        _ = Darwin.chmod(databaseURL.path, 0o600)

        // First: a hook that meets another writer while opening waits for it instead of losing its event.
        try execUnlocked("PRAGMA busy_timeout=1000;")
        try execUnlocked("PRAGMA journal_mode=WAL;")
        try execUnlocked("PRAGMA synchronous=NORMAL;")
        try execUnlocked("PRAGMA temp_store=MEMORY;")

        try execUnlocked("""
            CREATE TABLE IF NOT EXISTS events (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                ts_ms INTEGER NOT NULL,
                agent TEXT NOT NULL,
                kind TEXT NOT NULL,
                event_name TEXT NOT NULL,
                session_id TEXT NOT NULL,
                subagent_id TEXT,
                cwd TEXT NOT NULL,
                pid INTEGER NOT NULL,
                landing_json TEXT NOT NULL,
                tool TEXT,
                is_error INTEGER NOT NULL,
                meta_json TEXT NOT NULL,
                message TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_events_ts ON events(ts_ms);
            CREATE INDEX IF NOT EXISTS idx_events_agent ON events(agent, seq);

            CREATE TABLE IF NOT EXISTS sessions (
                key TEXT PRIMARY KEY,
                updated_ms INTEGER NOT NULL,
                json TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS turn_changes (
                id TEXT PRIMARY KEY,
                ended_ms INTEGER NOT NULL,
                json TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS reviewed_turns (
                id TEXT PRIMARY KEY,
                session_key TEXT NOT NULL,
                agent TEXT NOT NULL,
                title TEXT NOT NULL,
                project TEXT NOT NULL,
                branch TEXT NOT NULL,
                summary TEXT NOT NULL,
                reviewed_ms INTEGER NOT NULL,
                json TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_reviewed_ms ON reviewed_turns(reviewed_ms DESC);

            CREATE TABLE IF NOT EXISTS meta (
                k TEXT PRIMARY KEY,
                v TEXT NOT NULL
            );
            """)
        _ = Darwin.chmod(databaseURL.path, 0o600)
        _ = Darwin.chmod(databaseURL.path + "-wal", 0o600)
        _ = Darwin.chmod(databaseURL.path + "-shm", 0o600)
        try succeedDamagedUnlocked()
    }

    // MARK: - Events

    @discardableResult
    package func appendEvent(_ event: PulseEvent) throws -> Int64 {
        try healing {
            guard let db else { throw StoreError.closed }
            let landingJSON = String(data: try encoder.encode(event.landing), encoding: .utf8) ?? "{}"
            let metaJSON = String(data: try encoder.encode(event.meta), encoding: .utf8) ?? "{}"

            let sql = """
                INSERT INTO events
                    (ts_ms, agent, kind, event_name, session_id, subagent_id, cwd, pid,
                     landing_json, tool, is_error, meta_json, message)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, event.tsMs)
            sqlite3_bind_text(stmt, 2, event.agent.rawValue, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 3, event.kind.rawValue, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 4, event.eventName, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 5, event.sessionID, -1, sqliteTransient)
            if let sub = event.subagentID {
                sqlite3_bind_text(stmt, 6, sub, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 6)
            }
            sqlite3_bind_text(stmt, 7, event.cwd, -1, sqliteTransient)
            sqlite3_bind_int(stmt, 8, event.pid)
            sqlite3_bind_text(stmt, 9, landingJSON, -1, sqliteTransient)
            if let tool = event.tool {
                sqlite3_bind_text(stmt, 10, tool, -1, sqliteTransient)
            } else {
                sqlite3_bind_null(stmt, 10)
            }
            sqlite3_bind_int(stmt, 11, event.isError ? 1 : 0)
            sqlite3_bind_text(stmt, 12, metaJSON, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 13, event.message, -1, sqliteTransient)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw failureUnlocked()
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    package func readEvents(afterSeq: Int64, limit: Int = 2000) throws -> [PulseEvent] {
        try readEventsBatch(afterSeq: afterSeq, limit: limit).events
    }

    private func readEventsBatch(afterSeq: Int64, limit: Int) throws -> (events: [PulseEvent], lastSeq: Int64, rawCount: Int) {
        try healing {
            guard let db else { throw StoreError.closed }
            let sql = """
                SELECT seq, ts_ms, agent, kind, event_name, session_id, subagent_id, cwd, pid,
                       landing_json, tool, is_error, meta_json, message
                FROM events
                WHERE seq > ?
                ORDER BY seq ASC
                LIMIT ?;
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, afterSeq)
            sqlite3_bind_int(stmt, 2, Int32(limit))

            var results: [PulseEvent] = []
            var rawCount = 0
            var lastSeq = afterSeq
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                defer { step = sqlite3_step(stmt) }
                rawCount += 1
                let seq = sqlite3_column_int64(stmt, 0)
                lastSeq = max(lastSeq, seq)
                let tsMs = sqlite3_column_int64(stmt, 1)
                guard let agentRaw = columnText(stmt, 2), let agent = AgentID(rawValue: agentRaw),
                      let kindRaw = columnText(stmt, 3), let kind = EventKind(rawValue: kindRaw)
                else { continue }
                let eventName = columnText(stmt, 4) ?? ""
                let sessionID = columnText(stmt, 5) ?? ""
                let subagentID = columnText(stmt, 6)
                let cwd = columnText(stmt, 7) ?? ""
                let pid = sqlite3_column_int(stmt, 8)
                let landingJSON = columnText(stmt, 9) ?? "{}"
                let tool = columnText(stmt, 10)
                let isError = sqlite3_column_int(stmt, 11) != 0
                let metaJSON = columnText(stmt, 12) ?? "{}"
                let message = columnText(stmt, 13) ?? ""

                let landing = (try? decoder.decode(LandingHandle.self, from: Data(landingJSON.utf8))) ?? LandingHandle()
                let meta = (try? decoder.decode(EventMeta.self, from: Data(metaJSON.utf8))) ?? EventMeta()

                results.append(PulseEvent(
                    seq: seq,
                    tsMs: tsMs,
                    agent: agent,
                    kind: kind,
                    eventName: eventName,
                    sessionID: sessionID,
                    subagentID: subagentID,
                    cwd: cwd,
                    pid: pid,
                    landing: landing,
                    tool: tool,
                    isError: isError,
                    meta: meta,
                    message: message
                ))
            }
            // Cut short by an error, what was read is not all there is.
            guard step == SQLITE_DONE else { throw failureUnlocked() }
            return (results, lastSeq, rawCount)
        }
    }

    package func readAllEvents(afterSeq: Int64) throws -> [PulseEvent] {
        var all: [PulseEvent] = []
        var cursor = afterSeq
        while true {
            let batch = try readEventsBatch(afterSeq: cursor, limit: 1000)
            if batch.rawCount == 0 { break }
            all.append(contentsOf: batch.events)
            cursor = batch.lastSeq
            if batch.rawCount < 1000 { break }
        }
        return all
    }

    // MARK: - Materialized Sessions (Instant <3ms Launch)

    package func saveSnapshot(
        sessions: [SessionRecord],
        lastSeq: Int64,
        subagentCallers: [String: SessionKey] = [:]
    ) throws {
        try healing {
            guard let db else { throw StoreError.closed }
            try execUnlocked("BEGIN IMMEDIATE;")
            do {
                try execUnlocked("DELETE FROM sessions;")
                let sql = "INSERT INTO sessions (key, updated_ms, json) VALUES (?, ?, ?);"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw failureUnlocked()
                }
                defer { sqlite3_finalize(stmt) }

                for session in sessions {
                    let json = String(data: try encoder.encode(session), encoding: .utf8) ?? "{}"
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    sqlite3_bind_text(stmt, 1, session.key.description, -1, sqliteTransient)
                    sqlite3_bind_int64(stmt, 2, session.lastEventMs)
                    sqlite3_bind_text(stmt, 3, json, -1, sqliteTransient)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw failureUnlocked()
                    }
                }
                let callersJSON = String(data: (try? encoder.encode(subagentCallers)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
                try setMetaUnlocked("subagent_callers", callersJSON)
                try setMetaUnlocked("last_applied_seq", String(lastSeq))
                try setMetaUnlocked("schema_version", String(Self.schemaVersion))
                try execUnlocked("COMMIT;")
            } catch {
                try? execUnlocked("ROLLBACK;")
                throw error
            }
        }
    }

    package func loadSnapshot() throws -> (sessions: [SessionRecord], lastSeq: Int64) {
        let full = try loadFullSnapshot()
        return (full.sessions, full.lastSeq)
    }

    package func loadFullSnapshot() throws -> (sessions: [SessionRecord], lastSeq: Int64, subagentCallers: [String: SessionKey]) {
        try healing {
            guard let db else { throw StoreError.closed }
            guard let versionStr = getMetaUnlocked("schema_version"),
                  Int(versionStr) == Self.schemaVersion
            else {
                return ([], 0, [:])
            }
            let lastSeq = getMetaUnlocked("last_applied_seq").flatMap(Int64.init) ?? 0
            let callers: [String: SessionKey] = getMetaUnlocked("subagent_callers")
                .flatMap { try? decoder.decode([String: SessionKey].self, from: Data($0.utf8)) } ?? [:]
            let sql = "SELECT json FROM sessions;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }

            var loaded: [SessionRecord] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                defer { step = sqlite3_step(stmt) }
                guard let json = columnText(stmt, 0),
                      let record = try? decoder.decode(SessionRecord.self, from: Data(json.utf8))
                else { continue }
                loaded.append(record)
            }
            guard step == SQLITE_DONE else { throw failureUnlocked() }
            return (loaded, lastSeq, callers)
        }
    }

    // MARK: - Durable Cross-Day Reviewed History & Full-Text Search

    package func saveReviewedTurn(_ turn: ReviewedTurn) throws {
        try healing {
            guard let db else { throw StoreError.closed }
            let json = String(data: try encoder.encode(turn), encoding: .utf8) ?? "{}"
            let sql = """
                INSERT INTO reviewed_turns (id, session_key, agent, title, project, branch, summary, reviewed_ms, json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    summary = excluded.summary,
                    reviewed_ms = excluded.reviewed_ms,
                    json = excluded.json;
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, turn.id, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, turn.key.description, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 3, turn.agent.rawValue, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 4, turn.title, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 5, turn.projectName ?? "", -1, sqliteTransient)
            sqlite3_bind_text(stmt, 6, turn.branch ?? "", -1, sqliteTransient)
            sqlite3_bind_text(stmt, 7, turn.outcome.summary, -1, sqliteTransient)
            sqlite3_bind_int64(stmt, 8, turn.reviewedAtMs)
            sqlite3_bind_text(stmt, 9, json, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw failureUnlocked()
            }
        }
    }

    package func deleteReviewedTurn(id: String) {
        _ = try? healing {
            guard let db else { return }
            let sql = "DELETE FROM reviewed_turns WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw failureUnlocked()
            }
        }
    }

    package func searchReviewedTurns(query: String = "", limit: Int = 100) throws -> [ReviewedTurn] {
        try healing {
            guard let db else { throw StoreError.closed }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let sql: String
            if trimmed.isEmpty {
                sql = "SELECT json FROM reviewed_turns ORDER BY reviewed_ms DESC LIMIT ?;"
            } else {
                sql = """
                    SELECT json FROM reviewed_turns
                    WHERE title LIKE ? COLLATE NOCASE
                       OR project LIKE ? COLLATE NOCASE
                       OR branch LIKE ? COLLATE NOCASE
                       OR agent LIKE ? COLLATE NOCASE
                       OR summary LIKE ? COLLATE NOCASE
                    ORDER BY reviewed_ms DESC
                    LIMIT ?;
                    """
            }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }

            if trimmed.isEmpty {
                sqlite3_bind_int(stmt, 1, Int32(limit))
            } else {
                let pattern = "%\(trimmed)%"
                for idx: Int32 in 1...5 {
                    sqlite3_bind_text(stmt, idx, pattern, -1, sqliteTransient)
                }
                sqlite3_bind_int(stmt, 6, Int32(limit))
            }

            var results: [ReviewedTurn] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                defer { step = sqlite3_step(stmt) }
                if let json = columnText(stmt, 0),
                   let turn = try? decoder.decode(ReviewedTurn.self, from: Data(json.utf8))
                {
                    results.append(turn)
                }
            }
            guard step == SQLITE_DONE else { throw failureUnlocked() }
            return results
        }
    }

    // MARK: - What Each Turn Changed (Measured Once, As It Ended)

    private static func turnID(_ key: SessionKey, _ endedAtMs: Int64) -> String { "\(key.description)#\(endedAtMs)" }

    package func saveDiff(_ diff: TurnDiff, forKey key: SessionKey, endedAtMs: Int64) throws {
        try healing {
            guard let db else { throw StoreError.closed }
            let json = String(data: try encoder.encode(diff), encoding: .utf8) ?? "{}"
            let sql = """
                INSERT INTO turn_changes (id, ended_ms, json)
                VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET json = excluded.json;
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, Self.turnID(key, endedAtMs), -1, sqliteTransient)
            sqlite3_bind_int64(stmt, 2, endedAtMs)
            sqlite3_bind_text(stmt, 3, json, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw failureUnlocked()
            }
        }
    }

    package func loadDiff(forKey key: SessionKey, endedAtMs: Int64) throws -> TurnDiff? {
        try healing {
            guard let db else { throw StoreError.closed }
            let sql = "SELECT json FROM turn_changes WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw failureUnlocked()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, Self.turnID(key, endedAtMs), -1, sqliteTransient)
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW, let json = columnText(stmt, 0) else {
                throw failureUnlocked()
            }
            return try? decoder.decode(TurnDiff.self, from: Data(json.utf8))
        }
    }

    // MARK: - Pruning & Diagnostics

    /// Tables of 49.x: queued prompts, and changes kept per session rather than per turn (older turns
    /// showed newer work). Run by the app once, never by a hook.
    package func dropRetiredTables() {
        _ = try? healing {
            try execUnlocked("DROP TABLE IF EXISTS queued_prompts;")
            try execUnlocked("DROP TABLE IF EXISTS turn_diffs;")
        }
    }

    package func prune(nowMs: Int64) {
        _ = try? healing {
            guard let db else { return }
            let eventCutoff = nowMs - Self.retentionMs
            let historyCutoff = nowMs - Self.historyRetentionMs
            _ = runBindInt64(db, "DELETE FROM events WHERE ts_ms < ?;", eventCutoff)
            _ = runBindInt64(db, "DELETE FROM turn_changes WHERE ended_ms < ?;", historyCutoff)
            _ = runBindInt64(db, "DELETE FROM reviewed_turns WHERE reviewed_ms < ?;", historyCutoff)
            // Keep at most maxRetainedEvents rows.
            _ = runBindInt64(
                db,
                "DELETE FROM events WHERE seq NOT IN (SELECT seq FROM events ORDER BY seq DESC LIMIT ?);",
                Int64(Self.maxRetainedEvents)
            )
            // Keep at most 500 reviewed turns.
            _ = runBindInt64(
                db,
                "DELETE FROM reviewed_turns WHERE id NOT IN (SELECT id FROM reviewed_turns ORDER BY reviewed_ms DESC LIMIT ?);",
                500
            )
            // What turns changed is by far the most of it: the newest are kept, up to a size.
            _ = runBindInt64(
                db,
                """
                DELETE FROM turn_changes WHERE id IN (SELECT id FROM (
                    SELECT id, SUM(octet_length(json)) OVER (ORDER BY ended_ms DESC, id) AS total FROM turn_changes
                ) WHERE total > ?);
                """,
                Self.maxChangesBytes
            )
            // Deleting leaves the file as large as it was. Given back when most of it is empty, so it is rare, and
            // little is left to copy.
            if let free = scalarInt64(db, "PRAGMA freelist_count;"), let pages = scalarInt64(db, "PRAGMA page_count;"),
               let size = scalarInt64(db, "PRAGMA page_size;"), free * size > Self.maxFreeBytes, free > pages / 2
            {
                try? execUnlocked("VACUUM;")
            }
            _ = try? execUnlocked("PRAGMA wal_checkpoint(PASSIVE);")
        }
    }

    package func diagnostics() -> StoreDiagnostics {
        (try? healing {
            guard let db else { return StoreDiagnostics() }
            let count = Int(scalarInt64(db, "SELECT COUNT(*) FROM events;") ?? 0)
            let lastSeq = scalarInt64(db, "SELECT COALESCE(MAX(seq), 0) FROM events;") ?? 0
            let dbSize = (try? FileManager.default.attributesOfItem(atPath: databaseURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let walSize = (try? FileManager.default.attributesOfItem(atPath: databaseURL.path + "-wal")[.size] as? NSNumber)?.int64Value ?? 0
            let size = dbSize + walSize

            var agents: [AgentID: AgentDiagnostic] = [:]
            let heardSQL = """
                SELECT agent, ts_ms, event_name FROM events
                WHERE kind != 'ignored' AND seq IN (
                    SELECT MAX(seq) FROM events WHERE kind != 'ignored' GROUP BY agent
                );
                """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, heardSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let raw = columnText(stmt, 0), let id = AgentID(rawValue: raw) {
                        var diag = agents[id] ?? AgentDiagnostic()
                        diag.lastHeardMs = sqlite3_column_int64(stmt, 1)
                        diag.lastHeardEvent = columnText(stmt, 2)
                        agents[id] = diag
                    }
                }
            }

            let ignoredSQL = """
                SELECT agent, ts_ms, message FROM events
                WHERE kind = 'ignored' AND seq IN (
                    SELECT MAX(seq) FROM events WHERE kind = 'ignored' GROUP BY agent
                );
                """
            var igStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, ignoredSQL, -1, &igStmt, nil) == SQLITE_OK, let igStmt {
                defer { sqlite3_finalize(igStmt) }
                while sqlite3_step(igStmt) == SQLITE_ROW {
                    if let raw = columnText(igStmt, 0), let id = AgentID(rawValue: raw) {
                        var diag = agents[id] ?? AgentDiagnostic()
                        diag.lastIgnoredMs = sqlite3_column_int64(igStmt, 1)
                        diag.lastIgnoredReason = columnText(igStmt, 2)
                        agents[id] = diag
                    }
                }
            }

            return StoreDiagnostics(eventCount: count, lastSeq: lastSeq, databaseBytes: size, agents: agents)
        }) ?? StoreDiagnostics()
    }

    // MARK: - Helpers

    private func execUnlocked(_ sql: String) throws {
        guard let db else { throw StoreError.closed }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failureUnlocked() }
    }

    private func lastErrorUnlocked() -> String {
        guard let db else { return "database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func failureUnlocked() -> StoreError {
        guard let db else { return .closed }
        let damaged = [SQLITE_CORRUPT, SQLITE_NOTADB].contains(sqlite3_errcode(db) & 0xff)
        return damaged ? .damaged(lastErrorUnlocked()) : .sqlite(lastErrorUnlocked())
    }

    private func setMetaUnlocked(_ key: String, _ value: String) throws {
        guard let db else { throw StoreError.closed }
        let sql = "INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw failureUnlocked()
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, value, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw failureUnlocked()
        }
    }

    private func getMetaUnlocked(_ key: String) -> String? {
        guard let db else { return nil }
        let sql = "SELECT v FROM meta WHERE k = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index)
        else { return nil }
        return String(cString: ptr)
    }

    private func runBindInt64(_ db: OpaquePointer, _ sql: String, _ value: Int64) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, value)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func scalarInt64(_ db: OpaquePointer, _ sql: String) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }
}

package enum StoreError: Error, Sendable {
    case closed
    case unsafePath(String)
    case sqlite(String)
    case damaged(String)
}
