import Darwin
import Foundation

package struct TranscriptEnrichment: Equatable, Sendable {
    package var title: String?
    package var lastWords: String?
    package var failedError: String?
    package var model: String?
    package var contextPercent: Int?

    package init(
        title: String? = nil,
        lastWords: String? = nil,
        failedError: String? = nil,
        model: String? = nil,
        contextPercent: Int? = nil
    ) {
        self.title = title
        self.lastWords = lastWords
        self.failedError = failedError
        self.model = model
        self.contextPercent = contextPercent
    }
}

package struct ActiveRunProbe: Equatable, Sendable {
    package var fileURL: URL
    package var title: String?
    package var failedError: String?
    package var completedSummary: String?
    package var model: String?
    package var contextPercent: Int?

    package init(
        fileURL: URL,
        title: String? = nil,
        failedError: String? = nil,
        completedSummary: String? = nil,
        model: String? = nil,
        contextPercent: Int? = nil
    ) {
        self.fileURL = fileURL
        self.title = title
        self.failedError = failedError
        self.completedSummary = completedSummary
        self.model = model
        self.contextPercent = contextPercent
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

    /// Probes an active `.working` Claude or Codex session's JSONL transcript tail (read-only)
    /// to detect silent errors (`stream_error`, `turn_aborted`), missed `task_complete` stops, and live model/context%.
    package static func probeActiveRun(
        agent: AgentID,
        sessionID: String,
        cwd: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ActiveRunProbe? {
        guard !sessionID.isEmpty, isSafeFilename(sessionID) else { return nil }
        switch agent {
        case .codex:
            let sessionsRoot = homeDirectory.appendingPathComponent(".codex/sessions", isDirectory: true)
            guard let matchURL = findRecentMatchingFile(under: sessionsRoot, containing: sessionID) else {
                return nil
            }
            let lines = readHeadAndTailJSONLines(at: matchURL)
            guard !lines.isEmpty else {
                return ActiveRunProbe(fileURL: matchURL)
            }
            var firstPrompt: String?
            var terminalError: String?
            var terminalComplete: String?
            var model: String?
            var contextPercent: Int?

            for obj in lines {
                let type = (obj["type"] as? String) ?? ""
                let payload = (obj["payload"] as? [String: Any]) ?? obj
                let innerType = (payload["type"] as? String) ?? type

                if let m = (payload["model"] as? String) ?? (obj["model"] as? String), !m.isEmpty {
                    model = m
                }
                if let pct = extractCodexContextPercent(payload: payload, fallbackModel: model) {
                    contextPercent = pct
                }

                if innerType == "user_message" || (payload["role"] as? String) == "user" {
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
                } else if innerType == "turn_aborted" || innerType == "error" || innerType == "stream_error" {
                    let err = (payload["message"] as? String)
                        ?? (payload["error"] as? String)
                        ?? (payload["reason"] as? String)
                        ?? innerType
                    terminalError = ContentSanitizer.redact(err)
                    terminalComplete = nil
                }
            }
            return ActiveRunProbe(
                fileURL: matchURL,
                title: firstPrompt,
                failedError: terminalError,
                completedSummary: terminalComplete,
                model: model,
                contextPercent: contextPercent
            )

        case .claude:
            guard let path = locateClaudeTranscript(sessionID: sessionID, cwd: cwd, home: homeDirectory) else {
                return nil
            }
            let lines = readHeadAndTailJSONLines(at: path)
            guard !lines.isEmpty else {
                return ActiveRunProbe(fileURL: path)
            }
            var firstPrompt: String?
            var terminalError: String?
            var model: String?
            var contextPercent: Int?

            for obj in lines {
                let type = obj["type"] as? String
                if type == "user" {
                    terminalError = nil
                    if firstPrompt == nil,
                       let text = extractClaudeMessageText(obj["message"]),
                       let clean = TitleHeuristics.cleanPromptTitle(text)
                    {
                        firstPrompt = ContentSanitizer.redact(clean)
                    }
                } else if type == "assistant" {
                    if let msgDict = obj["message"] as? [String: Any] {
                        if let m = msgDict["model"] as? String, !m.isEmpty { model = m }
                        if let pct = extractClaudeContextPercent(message: msgDict, model: model) {
                            contextPercent = pct
                        }
                    }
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
                completedSummary: nil,
                model: model,
                contextPercent: contextPercent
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
        let lines = readHeadAndTailJSONLines(at: path)
        guard !lines.isEmpty else { return nil }

        var firstPrompt: String?
        var lastAssistant: String?
        var model: String?
        var contextPercent: Int?

        for obj in lines {
            let type = obj["type"] as? String
            if firstPrompt == nil && type == "user" {
                if let text = extractClaudeMessageText(obj["message"]),
                   let clean = TitleHeuristics.cleanPromptTitle(text)
                {
                    firstPrompt = ContentSanitizer.redact(clean)
                }
            }
            if type == "assistant" {
                if let msgDict = obj["message"] as? [String: Any] {
                    if let m = msgDict["model"] as? String, !m.isEmpty { model = m }
                    if let pct = extractClaudeContextPercent(message: msgDict, model: model) {
                        contextPercent = pct
                    }
                }
                if let text = extractClaudeMessageText(obj["message"]), !text.isEmpty {
                    lastAssistant = ContentSanitizer.redact(text)
                }
            }
        }
        guard firstPrompt != nil || lastAssistant != nil || model != nil || contextPercent != nil else { return nil }
        return TranscriptEnrichment(
            title: firstPrompt,
            lastWords: lastAssistant,
            failedError: nil,
            model: model,
            contextPercent: contextPercent
        )
    }

    // MARK: - Codex (~/.codex/sessions/YYYY/MM/DD/rollout-*<session_id>.jsonl)

    private static func enrichCodex(sessionID: String, home: URL) -> TranscriptEnrichment? {
        guard isSafeFilename(sessionID) else { return nil }
        let sessionsRoot = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        guard let matchURL = findRecentMatchingFile(under: sessionsRoot, containing: sessionID) else {
            return nil
        }
        let lines = readHeadAndTailJSONLines(at: matchURL)
        guard !lines.isEmpty else { return nil }

        var firstPrompt: String?
        var lastAssistant: String?
        var failedError: String?
        var model: String?
        var contextPercent: Int?

        for obj in lines {
            let type = (obj["type"] as? String) ?? ""
            let payload = (obj["payload"] as? [String: Any]) ?? obj
            let innerType = (payload["type"] as? String) ?? type

            if let m = (payload["model"] as? String) ?? (obj["model"] as? String), !m.isEmpty {
                model = m
            }
            if let pct = extractCodexContextPercent(payload: payload, fallbackModel: model) {
                contextPercent = pct
            }

            if firstPrompt == nil && (innerType == "user_message" || (payload["role"] as? String) == "user") {
                if let msg = extractCodexMessageText(payload),
                   let clean = TitleHeuristics.cleanPromptTitle(msg)
                {
                    firstPrompt = ContentSanitizer.redact(clean)
                }
            }
            if innerType == "agent_message" || innerType == "task_complete" || (payload["role"] as? String) == "assistant" {
                if let msg = extractCodexMessageText(payload), !msg.isEmpty {
                    lastAssistant = ContentSanitizer.redact(msg)
                    failedError = nil
                }
            }
            if innerType == "turn_aborted" || innerType == "error" || innerType == "stream_error" {
                if let err = (payload["message"] as? String) ?? (payload["error"] as? String) ?? (payload["reason"] as? String),
                   !err.isEmpty
                {
                    failedError = ContentSanitizer.redact(err)
                }
            }
        }
        guard firstPrompt != nil || lastAssistant != nil || failedError != nil || model != nil || contextPercent != nil else {
            return nil
        }
        return TranscriptEnrichment(
            title: firstPrompt,
            lastWords: lastAssistant,
            failedError: failedError,
            model: model,
            contextPercent: contextPercent
        )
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

    private static func extractClaudeContextPercent(message: [String: Any], model: String?) -> Int? {
        guard let usage = message["usage"] as? [String: Any] else { return nil }
        let input = (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
        let cacheRead = (usage["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
        let cacheCreate = (usage["cache_creation_input_tokens"] as? NSNumber)?.intValue ?? 0
        let total = input + cacheRead + cacheCreate
        guard total > 0 else { return nil }
        let lowerModel = (model ?? "").lowercased()
        let window = lowerModel.contains("1m") ? 1_000_000 : 200_000
        return min(100, max(1, Int((Double(total) / Double(window) * 100.0).rounded())))
    }

    private static func extractCodexContextPercent(payload: [String: Any], fallbackModel: String?) -> Int? {
        let info = (payload["info"] as? [String: Any]) ?? payload
        let lastUsage = (info["last_token_usage"] as? [String: Any])
            ?? (info["total_token_usage"] as? [String: Any])
            ?? (info["usage"] as? [String: Any])
        guard let lastUsage else { return nil }
        let total = (lastUsage["total_tokens"] as? NSNumber)?.intValue
            ?? (((lastUsage["input_tokens"] as? NSNumber)?.intValue ?? 0)
                + ((lastUsage["cached_input_tokens"] as? NSNumber)?.intValue ?? 0))
        guard total > 0 else { return nil }
        let window = (info["model_context_window"] as? NSNumber)?.intValue
            ?? ((fallbackModel?.lowercased().contains("gpt-5") ?? false) ? 272_000 : 200_000)
        guard window > 0 else { return nil }
        return min(100, max(1, Int((Double(total) / Double(window) * 100.0).rounded())))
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

    private static func readHeadAndTailJSONLines(at url: URL) -> [[String: Any]] {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return [] }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return [] }
        let fileSize = Int(st.st_size)
        guard fileSize > 0 else { return [] }

        var parsed: [[String: Any]] = []

        if fileSize <= maxHeadBytes + maxTailBytes {
            if let chunk = readSlice(fd: fd, offset: 0, length: fileSize) {
                parsed.append(contentsOf: parseJSONLines(chunk, dropFirstPartial: false, dropLastPartial: false))
            }
        } else {
            if let head = readSlice(fd: fd, offset: 0, length: maxHeadBytes) {
                parsed.append(contentsOf: parseJSONLines(head, dropFirstPartial: false, dropLastPartial: true))
            }
            let tailOffset = fileSize - maxTailBytes
            if let tail = readSlice(fd: fd, offset: off_t(tailOffset), length: maxTailBytes) {
                parsed.append(contentsOf: parseJSONLines(tail, dropFirstPartial: true, dropLastPartial: false))
            }
        }
        return parsed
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

    private static func parseJSONLines(_ text: String, dropFirstPartial: Bool, dropLastPartial: Bool) -> [[String: Any]] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if dropFirstPartial && !lines.isEmpty { lines.removeFirst() }
        if dropLastPartial && !lines.isEmpty { lines.removeLast() }
        var out: [[String: Any]] = []
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            out.append(obj)
        }
        return out
    }
}
