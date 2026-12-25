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

    package let directory: URL
    package let databaseURL: URL

    private let lock = OSAllocatedUnfairLock()
    private var db: OpaquePointer?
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
        try openAndMigrate()
    }

    deinit {
        lock.withLock {
            if let handle = db {
                sqlite3_close_v2(handle)
                db = nil
            }
        }
    }

    // MARK: - Setup & Security

    package static func ensurePrivateDirectory(_ dir: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        _ = Darwin.chmod(dir.path, 0o700)
    }

    private func openAndMigrate() throws {
        try lock.withLock {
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
            _ = Darwin.chmod(databaseURL.path, 0o600)

            try execUnlocked("PRAGMA journal_mode=WAL;")
            try execUnlocked("PRAGMA synchronous=NORMAL;")
            try execUnlocked("PRAGMA busy_timeout=1000;")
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

                CREATE TABLE IF NOT EXISTS turn_diffs (
                    session_key TEXT PRIMARY KEY,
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

                CREATE TABLE IF NOT EXISTS queued_prompts (
                    id TEXT PRIMARY KEY,
                    session_key TEXT NOT NULL,
                    text TEXT NOT NULL,
                    created_ms INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS meta (
                    k TEXT PRIMARY KEY,
                    v TEXT NOT NULL
                );
                """)
            _ = Darwin.chmod(databaseURL.path, 0o600)
            _ = Darwin.chmod(databaseURL.path + "-wal", 0o600)
            _ = Darwin.chmod(databaseURL.path + "-shm", 0o600)
        }
    }

    // MARK: - Events

    @discardableResult
    package func appendEvent(_ event: PulseEvent) throws -> Int64 {
        try lock.withLock {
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
                throw StoreError.sqlite(lastErrorUnlocked())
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
                throw StoreError.sqlite(lastErrorUnlocked())
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    package func readEvents(afterSeq: Int64, limit: Int = 2000) throws -> [PulseEvent] {
        try lock.withLock {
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
                throw StoreError.sqlite(lastErrorUnlocked())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, afterSeq)
            sqlite3_bind_int(stmt, 2, Int32(limit))

            var results: [PulseEvent] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let seq = sqlite3_column_int64(stmt, 0)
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
            return results
        }
    }

    package func readAllEvents(afterSeq: Int64) throws -> [PulseEvent] {
        var all: [PulseEvent] = []
        var cursor = afterSeq
        while true {
            let batch = try readEvents(afterSeq: cursor, limit: 1000)
            if batch.isEmpty { break }
            all.append(contentsOf: batch)
            if let last = batch.last { cursor = last.seq }
            if batch.count < 1000 { break }
        }
        return all
    }

    // MARK: - Materialized Sessions (Instant <3ms Launch)

    package func saveSnapshot(
        sessions: [SessionRecord],
        lastSeq: Int64,
        subagentCallers: [String: SessionKey] = [:]
    ) throws {
        try lock.withLock {
            guard let db else { throw StoreError.closed }
            try execUnlocked("BEGIN IMMEDIATE;")
            do {
                try execUnlocked("DELETE FROM sessions;")
                let sql = "INSERT INTO sessions (key, updated_ms, json) VALUES (?, ?, ?);"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw StoreError.sqlite(lastErrorUnlocked())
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
                        throw StoreError.sqlite(lastErrorUnlocked())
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
        try lock.withLock {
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
                throw StoreError.sqlite(lastErrorUnlocked())
            }
            defer { sqlite3_finalize(stmt) }

            var loaded: [SessionRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let json = columnText(stmt, 0),
                      let record = try? decoder.decode(SessionRecord.self, from: Data(json.utf8))
                else { continue }
                loaded.append(record)
            }
            return (loaded, lastSeq, callers)
        }
    }

    // MARK: - Durable Cross-Day Reviewed History & Full-Text Search

    package func saveReviewedTurn(_ turn: ReviewedTurn) throws {
        try lock.withLock {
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
                throw StoreError.sqlite(lastErrorUnlocked())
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
                throw StoreError.sqlite(lastErrorUnlocked())
            }
        }
    }

    package func deleteReviewedTurn(id: String) {
        lock.withLock {
            guard let db else { return }
            let sql = "DELETE FROM reviewed_turns WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, id, -1, sqliteTransient)
                _ = sqlite3_step(stmt)
            }
        }
    }

    package func deleteReviewedTurns(forKey key: SessionKey) {
        lock.withLock {
            guard let db else { return }
            let sql = "DELETE FROM reviewed_turns WHERE session_key = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, key.description, -1, sqliteTransient)
                _ = sqlite3_step(stmt)
            }
        }
    }

    package func searchReviewedTurns(query: String = "", limit: Int = 100) throws -> [ReviewedTurn] {
        try lock.withLock {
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
                throw StoreError.sqlite(lastErrorUnlocked())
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
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let json = columnText(stmt, 0),
                   let turn = try? decoder.decode(ReviewedTurn.self, from: Data(json.utf8))
                {
                    results.append(turn)
                }
            }
            return results
        }
    }

    // MARK: - Queued Next Prompts (Auto-Dispatched on Turn Completion)

    package func saveQueuedPrompts(_ prompts: [QueuedPrompt]) throws {
        try lock.withLock {
            guard let db else { throw StoreError.closed }
            try execUnlocked("BEGIN IMMEDIATE;")
            do {
                try execUnlocked("DELETE FROM queued_prompts;")
                let sql = "INSERT INTO queued_prompts (id, session_key, text, created_ms) VALUES (?, ?, ?, ?);"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw StoreError.sqlite(lastErrorUnlocked())
                }
                defer { sqlite3_finalize(stmt) }
                for item in prompts {
                    let keyJSON = String(data: try encoder.encode(item.sessionKey), encoding: .utf8) ?? "{}"
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    sqlite3_bind_text(stmt, 1, item.id, -1, sqliteTransient)
                    sqlite3_bind_text(stmt, 2, keyJSON, -1, sqliteTransient)
                    sqlite3_bind_text(stmt, 3, item.text, -1, sqliteTransient)
                    sqlite3_bind_int64(stmt, 4, item.createdAtMs)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw StoreError.sqlite(lastErrorUnlocked())
                    }
                }
                try execUnlocked("COMMIT;")
            } catch {
                try? execUnlocked("ROLLBACK;")
                throw error
            }
        }
    }

    package func loadQueuedPrompts() throws -> [QueuedPrompt] {
        try lock.withLock {
            guard let db else { throw StoreError.closed }
            let sql = "SELECT id, session_key, text, created_ms FROM queued_prompts ORDER BY created_ms ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw StoreError.sqlite(lastErrorUnlocked())
            }
            defer { sqlite3_finalize(stmt) }
            var results: [QueuedPrompt] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = columnText(stmt, 0),
                      let keyJSON = columnText(stmt, 1),
                      let key = try? decoder.decode(SessionKey.self, from: Data(keyJSON.utf8)),
                      let text = columnText(stmt, 2)
                else { continue }
                let created = sqlite3_column_int64(stmt, 3)
                results.append(QueuedPrompt(id: id, sessionKey: key, text: text, createdAtMs: created))
            }
            return results
        }
    }

    // MARK: - Cached Turn Diffs (Zero Live-Tree Drift)

    package func saveDiff(_ diff: TurnDiff, forKey key: SessionKey) throws {
        try lock.withLock {
            guard let db else { throw StoreError.closed }
            let json = String(data: try encoder.encode(diff), encoding: .utf8) ?? "{}"
            let sql = """
                INSERT INTO turn_diffs (session_key, ended_ms, json)
                VALUES (?, ?, ?)
                ON CONFLICT(session_key) DO UPDATE SET ended_ms = excluded.ended_ms, json = excluded.json;
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw StoreError.sqlite(lastErrorUnlocked())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, key.description, -1, sqliteTransient)
            sqlite3_bind_int64(stmt, 2, diff.capturedAtMs)
            sqlite3_bind_text(stmt, 3, json, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StoreError.sqlite(lastErrorUnlocked())
            }
        }
    }

    package func loadDiff(forKey key: SessionKey) throws -> TurnDiff? {
        try lock.withLock {
            guard let db else { throw StoreError.closed }
            let sql = "SELECT json FROM turn_diffs WHERE session_key = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw StoreError.sqlite(lastErrorUnlocked())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, key.description, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_ROW, let json = columnText(stmt, 0) else {
                return nil
            }
            return try? decoder.decode(TurnDiff.self, from: Data(json.utf8))
        }
    }

    package func deleteDiff(forKey key: SessionKey) {
        lock.withLock {
            guard let db else { return }
            let sql = "DELETE FROM turn_diffs WHERE session_key = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, key.description, -1, sqliteTransient)
                _ = sqlite3_step(stmt)
            }
        }
    }

    // MARK: - Pruning & Diagnostics

    package func prune(nowMs: Int64) {
        lock.withLock {
            guard let db else { return }
            let eventCutoff = nowMs - Self.retentionMs
            let historyCutoff = nowMs - Self.historyRetentionMs
            _ = runBindInt64(db, "DELETE FROM events WHERE ts_ms < ?;", eventCutoff)
            _ = runBindInt64(db, "DELETE FROM turn_diffs WHERE ended_ms < ?;", historyCutoff)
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
            _ = try? execUnlocked("PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    package func diagnostics() -> StoreDiagnostics {
        lock.withLock {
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
        }
    }

    // MARK: - Helpers

    private func execUnlocked(_ sql: String) throws {
        guard let db else { throw StoreError.closed }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "sqlite error \(rc)"
            sqlite3_free(errMsg)
            throw StoreError.sqlite(msg)
        }
    }

    private func lastErrorUnlocked() -> String {
        guard let db else { return "database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func setMetaUnlocked(_ key: String, _ value: String) throws {
        guard let db else { throw StoreError.closed }
        let sql = "INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlite(lastErrorUnlocked())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, value, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StoreError.sqlite(lastErrorUnlocked())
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
}
