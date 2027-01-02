import Darwin
import Foundation

package struct TranscriptEnrichment: Equatable, Sendable {
    package var title: String?
    package var lastWords: String?
    package var failedError: String?

    package init(
        title: String? = nil,
        lastWords: String? = nil,
        failedError: String? = nil
    ) {
        self.title = title
        self.lastWords = lastWords
        self.failedError = failedError
    }
}

package struct ActiveRunProbe: Equatable, Sendable {
    package var fileURL: URL
    package var title: String?
    package var failedError: String?
    package var completedSummary: String?
    /// When the person broke the turn off (Esc): no result and no error. Codex says so to its `Interrupt` hook; this is
    /// for when that was not heard (its hooks are not trusted yet, or it is older than the hook).
    package var stoppedAtMs: Int64?

    package init(
        fileURL: URL,
        title: String? = nil,
        failedError: String? = nil,
        completedSummary: String? = nil,
        stoppedAtMs: Int64? = nil
    ) {
        self.fileURL = fileURL
        self.title = title
        self.failedError = failedError
        self.completedSummary = completedSummary
        self.stoppedAtMs = stoppedAtMs
    }
}

/// Strictly read-only, opt-in, gracefully degrading local session enricher & active-run watchdog.
/// Reads bounded head (32 KiB for firstPrompt) + tail (256 KiB for latest turn/usage/errors) with O_NOFOLLOW;
/// traverses Codex sessions newest-date-first so >400 historical files never break lookup.
package enum TranscriptEnricher {
    private static let maxHeadBytes = 32 * 1024
    private static let maxTailBytes = 256 * 1024

    package static func enrich(
        agent: AgentID,
        sessionID: String,
        cwd: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> TranscriptEnrichment? {
        guard !sessionID.isEmpty else { return nil }
        switch agent {
        case .claude:
            return enrichClaude(sessionID: sessionID, cwd: cwd, home: homeDirectory)
        case .codex:
            return enrichCodex(sessionID: sessionID, home: homeDirectory)
        default:
            return nil
        }
    }

    /// How a command of Codex's ended. Its `PostToolUse` hook is told what the command printed and not that; its record,
    /// written before the hook runs, has both under the same call. Nil when it is not there: nothing is guessed.
    package static func codexExitCode(transcriptPath: String, callID: String) -> Int? {
        guard !callID.isEmpty, transcriptPath.hasSuffix(".jsonl") else { return nil }
        let (_, tail) = readHeadAndTailJSONLines(at: URL(fileURLWithPath: transcriptPath), tailBytes: 1024 * 1024, naming: callID)
        for line in tail.reversed() {
            guard let payload = line["payload"] as? [String: Any], payload["type"] as? String == "item_completed",
                  let item = payload["item"] as? [String: Any], item["id"] as? String == callID,
                  item["type"] as? String == "CommandExecution"
            else { continue }
            // Below zero, or declined, it did not run to an end of its own.
            guard ["completed", "failed"].contains(item["status"] as? String ?? ""),
                  let code = item["exit_code"] as? Int, code >= 0
            else { return nil }
            return code
        }
        return nil
    }

    /// What Copilot said last in the turn that just ended, from its record (`events.jsonl`).
    package static func copilotLastWords(transcriptPath: String) -> String? {
        guard transcriptPath.hasSuffix(".jsonl") else { return nil }
        for line in readHeadAndTailJSONLines(at: URL(fileURLWithPath: transcriptPath)).tail.reversed() {
            if line["type"] as? String == "user.message" { return nil }
            guard line["type"] as? String == "assistant.message", line["agentId"] == nil,
                  let data = line["data"] as? [String: Any], data["parentToolCallId"] == nil,
                  let words = data["content"] as? String, !words.isEmpty
            else { continue }
            return words
        }
        return nil
    }

    /// Probes an active `.working` Claude, Codex or Copilot session's JSONL transcript tail (read-only)
    /// to detect silent errors (`stream_error`, `error`), and missed `task_complete` stops.
    package static func probeActiveRun(
        agent: AgentID,
        sessionID: String,
        cwd: String,
        knownFileURL: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ActiveRunProbe? {
        guard !sessionID.isEmpty, isSafeFilename(sessionID) else { return nil }
        switch agent {
        case .codex:
            let matchURL: URL
            if let known = knownFileURL, FileManager.default.fileExists(atPath: known.path) {
                matchURL = known
            } else {
                let sessionsRoot = homeDirectory.appendingPathComponent(".codex/sessions", isDirectory: true)
                guard let found = findRecentMatchingFile(under: sessionsRoot, containing: sessionID) else {
                    return nil
                }
                matchURL = found
            }
            let (head, tail) = readHeadAndTailJSONLines(at: matchURL)
            var firstPrompt: String?
            var terminalError: String?
            var terminalComplete: String?
            var stoppedAtMs: Int64?

            for (index, obj) in (head + tail).enumerated() {
                // How it stands is in the tail alone: what lies between it and the head was not read.
                if index == head.count { (terminalError, terminalComplete, stoppedAtMs) = (nil, nil, nil) }
                let type = (obj["type"] as? String) ?? ""
                let payload = (obj["payload"] as? [String: Any]) ?? obj
                let innerType = (payload["type"] as? String) ?? type
                if ["task_started", "user_message", "task_complete", "error", "stream_error"].contains(innerType) { stoppedAtMs = nil }

                if innerType == "task_started" || innerType == "user_message" || (payload["role"] as? String) == "user" {
                    terminalError = nil
                    terminalComplete = nil
                    if firstPrompt == nil,
                       let msg = extractCodexMessageText(payload),
                       let clean = TitleHeuristics.cleanPromptTitle(msg)
                    {
                        firstPrompt = ContentSanitizer.redact(clean)
                    }
                } else if innerType == "task_complete" {
                    let msg = extractCodexMessageText(payload) ?? ""
                    terminalComplete = msg.isEmpty ? "Completed" : ContentSanitizer.redact(msg)
                    terminalError = nil
                } else if innerType == "turn_aborted" {
                    // User Esc / interrupt aborts are not failures.
                    if isUserAbort(payload) {
                        (terminalError, terminalComplete) = (nil, nil)
                        stoppedAtMs = (obj["timestamp"] as? String).flatMap(milliseconds)
                    } else if let err = codexErrorMessage(payload, fallback: innerType) {
                        terminalError = ContentSanitizer.redact(err)
                        terminalComplete = nil
                    }
                } else if innerType == "error" || innerType == "stream_error" {
                    if isTransientReconnect(payload) { continue }
                    if let err = codexErrorMessage(payload, fallback: innerType) {
                        terminalError = ContentSanitizer.redact(err)
                        terminalComplete = nil
                    }
                }
            }
            return ActiveRunProbe(
                fileURL: matchURL,
                title: firstPrompt,
                failedError: terminalError,
                completedSummary: terminalComplete,
                stoppedAtMs: stoppedAtMs
            )

        case .copilot:
            // No hook says that the person broke a turn off: its record does.
            let path = homeDirectory.appendingPathComponent(".copilot/session-state/\(sessionID)/events.jsonl")
            guard FileManager.default.fileExists(atPath: path.path) else { return nil }
            var stoppedAtMs: Int64?
            for line in readHeadAndTailJSONLines(at: path).tail {
                switch line["type"] as? String {
                case "user.message", "assistant.turn_start": stoppedAtMs = nil
                case "abort" where (line["data"] as? [String: Any])?["reason"] as? String == "user_initiated":
                    stoppedAtMs = (line["timestamp"] as? String).flatMap(milliseconds)
                default: break
                }
            }
            return ActiveRunProbe(fileURL: path, stoppedAtMs: stoppedAtMs)

        case .claude:
            let path: URL
            if let known = knownFileURL, FileManager.default.fileExists(atPath: known.path) {
                path = known
            } else {
                guard let located = locateClaudeTranscript(sessionID: sessionID, cwd: cwd, home: homeDirectory) else {
                    return nil
                }
                path = located
            }
            let (head, tail) = readHeadAndTailJSONLines(at: path)
            var firstPrompt: String?
            var terminalError: String?

            for (index, obj) in (head + tail).enumerated() {
                if index == head.count { terminalError = nil }
                let type = obj["type"] as? String
                if type == "user" {
                    terminalError = nil
                    if firstPrompt == nil, obj["isMeta"] as? Bool != true,
                       let text = extractClaudeMessageText(obj["message"]),
                       let clean = TitleHeuristics.cleanPromptTitle(text)
                    {
                        firstPrompt = ContentSanitizer.redact(clean)
                    }
                } else if type == "assistant" {
                    if (obj["isApiErrorMessage"] as? Bool) == true,
                       let text = extractClaudeMessageText(obj["message"]), !text.isEmpty
                    {
                        terminalError = ContentSanitizer.redact(text)
                    } else {
                        terminalError = nil
                    }
                }
            }
            return ActiveRunProbe(
                fileURL: path,
                title: firstPrompt,
                failedError: terminalError,
                completedSummary: nil
            )

        default:
            return nil
        }
    }

    // MARK: - Claude Code (~/.claude/projects/<encoded-cwd>/<session_id>.jsonl)

    private static func enrichClaude(sessionID: String, cwd: String, home: URL) -> TranscriptEnrichment? {
        guard isSafeFilename(sessionID),
              let path = locateClaudeTranscript(sessionID: sessionID, cwd: cwd, home: home)
        else { return nil }
        let (head, tail) = readHeadAndTailJSONLines(at: path)

        var firstPrompt: String?
        var lastAssistant: String?

        for (index, obj) in (head + tail).enumerated() {
            // The last words are this turn's: after its prompt, and never from before the part not read.
            if index == head.count { lastAssistant = nil }
            let type = obj["type"] as? String
            if type == "user", let text = extractClaudeMessageText(obj["message"]) {
                lastAssistant = nil
                if firstPrompt == nil, obj["isMeta"] as? Bool != true { firstPrompt = TitleHeuristics.cleanPromptTitle(text).map(ContentSanitizer.redact) }
            }
            if type == "assistant" {
                if let text = extractClaudeMessageText(obj["message"]), !text.isEmpty {
                    lastAssistant = ContentSanitizer.redact(text)
                }
            }
        }
        guard firstPrompt != nil || lastAssistant != nil else { return nil }
        return TranscriptEnrichment(
            title: firstPrompt,
            lastWords: lastAssistant,
            failedError: nil
        )
    }

    // MARK: - Codex (~/.codex/sessions/YYYY/MM/DD/rollout-*<session_id>.jsonl)

    private static func enrichCodex(sessionID: String, home: URL) -> TranscriptEnrichment? {
        guard isSafeFilename(sessionID) else { return nil }
        let sessionsRoot = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        guard let matchURL = findRecentMatchingFile(under: sessionsRoot, containing: sessionID) else {
            return nil
        }
        let (head, tail) = readHeadAndTailJSONLines(at: matchURL)

        var firstPrompt: String?
        var lastAssistant: String?
        var failedError: String?

        for (index, obj) in (head + tail).enumerated() {
            if index == head.count { (lastAssistant, failedError) = (nil, nil) }
            let type = (obj["type"] as? String) ?? ""
            let payload = (obj["payload"] as? [String: Any]) ?? obj
            let innerType = (payload["type"] as? String) ?? type

            if innerType == "user_message" || (payload["role"] as? String) == "user" {
                (lastAssistant, failedError) = (nil, nil)
                if firstPrompt == nil {
                    firstPrompt = extractCodexMessageText(payload).flatMap(TitleHeuristics.cleanPromptTitle).map(ContentSanitizer.redact)
                }
            }
            if innerType == "agent_message" || innerType == "task_complete" || (payload["role"] as? String) == "assistant" {
                if let msg = extractCodexMessageText(payload), !msg.isEmpty {
                    lastAssistant = ContentSanitizer.redact(msg)
                    failedError = nil
                }
            }
            if innerType == "turn_aborted" {
                if isUserAbort(payload) {
                    failedError = nil
                } else if let err = codexErrorMessage(payload, fallback: nil) {
                    failedError = ContentSanitizer.redact(err)
                }
            } else if innerType == "error" || innerType == "stream_error" {
                if isTransientReconnect(payload) { continue }
                if let err = codexErrorMessage(payload, fallback: nil) {
                    failedError = ContentSanitizer.redact(err)
                }
            }
        }
        guard firstPrompt != nil || lastAssistant != nil || failedError != nil else {
            return nil
        }
        return TranscriptEnrichment(
            title: firstPrompt,
            lastWords: lastAssistant,
            failedError: failedError
        )
    }

    private static func milliseconds(_ timestamp: String) -> Int64? {
        let date = (try? Date(timestamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(timestamp, strategy: .iso8601))
        return date.map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    private static func codexErrorMessage(_ payload: [String: Any], fallback: String?) -> String? {
        let raw = (payload["message"] as? String)
            ?? (payload["error"] as? String)
            ?? (payload["reason"] as? String)
            ?? fallback
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    private static func isTransientReconnect(_ payload: [String: Any]) -> Bool {
        if (payload["will_retry"] as? Bool) == true || (payload["retrying"] as? Bool) == true { return true }
        let msg = ((payload["message"] as? String) ?? (payload["error"] as? String) ?? "").lowercased()
        return msg.contains("reconnecting") || msg.contains("retrying")
    }

    private static func isUserAbort(_ payload: [String: Any]) -> Bool {
        let reason = ((payload["reason"] as? String) ?? (payload["message"] as? String) ?? "").lowercased()
        if reason.isEmpty { return true }
        return reason == "interrupted" || reason == "aborted" || reason.contains("user") || reason.contains("cancel") || reason.contains("interrupt")
    }

    // MARK: - Helpers

    package static func encodeClaudeProjectDir(_ cwd: String) -> String {
        let normalized = SessionKey.normalizePath(cwd)
        return normalized
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
    }

    private static func locateClaudeTranscript(sessionID: String, cwd: String, home: URL) -> URL? {
        let projectsRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let fm = FileManager.default
        if !cwd.isEmpty {
            let candidates = [
                encodeClaudeProjectDir(cwd),
                encodeClaudeProjectDir(cwd).replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-"),
                encodeClaudeProjectDir(URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path),
            ]
            for dir in candidates {
                let p = projectsRoot.appendingPathComponent("\(dir)/\(sessionID).jsonl", isDirectory: false)
                if fm.fileExists(atPath: p.path) { return p }
            }
        }
        // Fast shallow fallback across project directories (sorted newest-modified first, bounded to 80 dirs).
        guard let dirs = try? fm.contentsOfDirectory(
            at: projectsRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let sorted = dirs.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for dir in sorted.prefix(80) {
            let p = dir.appendingPathComponent("\(sessionID).jsonl", isDirectory: false)
            if fm.fileExists(atPath: p.path) { return p }
        }
        return nil
    }

    private static func extractClaudeMessageText(_ raw: Any?) -> String? {
        guard let dict = raw as? [String: Any] else { return nil }
        if let str = dict["content"] as? String {
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let blocks = dict["content"] as? [[String: Any]] {
            let texts = blocks.compactMap { block -> String? in
                guard (block["type"] as? String) == "text" else { return nil }
                return block["text"] as? String
            }
            let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func extractCodexMessageText(_ payload: [String: Any]) -> String? {
        for key in ["last_agent_message", "message", "text"] {
            if let s = payload[key] as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        if let blocks = payload["content"] as? [[String: Any]] {
            let texts = blocks.compactMap { b -> String? in
                let t = (b["type"] as? String) ?? ""
                guard t == "text" || t == "input_text" || t == "output_text" else { return nil }
                return b["text"] as? String
            }
            let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { return joined }
        }
        return nil
    }

    private static func isSafeFilename(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && !id.contains("/") && !id.contains("..") && !id.contains("\0")
    }

    /// Searches `~/.codex/sessions` newest-date-first (`YYYY/MM/DD` descending) so active sessions
    /// are found in <2ms even when thousands of historical rollout files exist.
    private static func findRecentMatchingFile(under root: URL, containing needle: String) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return nil }

        // Recursive newest-first traversal (lexicographic reverse on YYYY/MM/DD + mtime fallback), bounded to 1200 files.
        var stack: [URL] = [root]
        var inspectedFiles = 0
        while let dir = stack.popLast(), inspectedFiles < 1200 {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            var subdirs: [URL] = []
            var jsonls: [URL] = []
            for item in items {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    subdirs.append(item)
                } else if item.pathExtension == "jsonl" {
                    jsonls.append(item)
                }
            }
            // Check jsonl files in this directory first.
            for file in jsonls {
                inspectedFiles += 1
                if file.lastPathComponent.contains(needle) {
                    return file
                }
            }
            // Push subdirectories ascending so popLast() visits newest (largest YYYY/MM/DD) FIRST!
            subdirs.sort { $0.lastPathComponent < $1.lastPathComponent }
            stack.append(contentsOf: subdirs)
        }
        return nil
    }

    /// A file short enough to read whole is all tail. Only the lines `naming` a word are read, when it is given.
    private static func readHeadAndTailJSONLines(
        at url: URL, tailBytes maxTailBytes: Int = maxTailBytes, naming word: String? = nil
    ) -> (head: [[String: Any]], tail: [[String: Any]]) {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return ([], []) }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return ([], []) }
        let fileSize = Int(st.st_size)
        guard fileSize > 0 else { return ([], []) }

        func read(_ offset: Int, _ length: Int, dropFirst: Bool, dropLast: Bool) -> [[String: Any]] {
            readSlice(fd: fd, offset: off_t(offset), length: length)
                .map { parseJSONLines($0, naming: word, dropFirstPartial: dropFirst, dropLastPartial: dropLast) } ?? []
        }
        if fileSize <= maxHeadBytes + maxTailBytes {
            return ([], read(0, fileSize, dropFirst: false, dropLast: false))
        }
        return (
            read(0, maxHeadBytes, dropFirst: false, dropLast: true),
            read(fileSize - maxTailBytes, maxTailBytes, dropFirst: true, dropLast: false)
        )
    }

    private static func readSlice(fd: Int32, offset: off_t, length: Int) -> String? {
        guard length > 0 else { return nil }
        if Darwin.lseek(fd, offset, SEEK_SET) != offset { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        var total = 0
        while total < length {
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: total), length - total)
            }
            if n > 0 {
                total += n
            } else {
                break
            }
        }
        guard total > 0 else { return nil }
        return String(decoding: buffer.prefix(total), as: UTF8.self)
    }

    private static func parseJSONLines(_ text: String, naming word: String?, dropFirstPartial: Bool, dropLastPartial: Bool) -> [[String: Any]] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if dropFirstPartial && !lines.isEmpty { lines.removeFirst() }
        if dropLastPartial && !lines.isEmpty { lines.removeLast() }
        var out: [[String: Any]] = []
        for line in lines where word.map(line.contains) ?? true {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            out.append(obj)
        }
        return out
    }
}
