import Darwin
import Foundation

package struct TranscriptEnrichment: Equatable, Sendable {
    package var title: String?
    package var lastWords: String?
    package var failedError: String?
}

package struct ActiveRunProbe: Equatable, Sendable {
    package var fileURL: URL
    package var title: String?
    package var failedError: String?
    package var completedSummary: String?
}

/// Strictly read-only, opt-in, gracefully degrading local session enricher & active-run watchdog.
/// Only backfills fields omitted by vendor hooks (e.g. Codex silent errors/completions, pre-Pulse sessions).
/// Uses O_NOFOLLOW and bounded 64 KiB tail reads; never writes, locks, or fails if schemas change.
package enum TranscriptEnricher {
    private static let maxTailBytes = 64 * 1024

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
    /// to detect silent errors (`stream_error`, `turn_aborted`) or missed `task_complete` stops.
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
            guard let lines = readTailJSONLines(at: matchURL) else {
                return ActiveRunProbe(fileURL: matchURL, title: nil, failedError: nil, completedSummary: nil)
            }
            var firstPrompt: String?
            var terminalError: String?
            var terminalComplete: String?

            for obj in lines {
                let type = (obj["type"] as? String) ?? ""
                let payload = (obj["payload"] as? [String: Any]) ?? obj
                let innerType = (payload["type"] as? String) ?? type

                if innerType == "user_message" || (payload["role"] as? String) == "user" {
                    // A newer user message resets any previous turn's terminal outcome.
                    terminalError = nil
                    terminalComplete = nil
                    if firstPrompt == nil,
                       let msg = (payload["message"] as? String) ?? (payload["text"] as? String),
                       let clean = TitleHeuristics.cleanPromptTitle(msg)
                    {
                        firstPrompt = ContentSanitizer.redact(clean)
                    }
                } else if innerType == "task_complete" {
                    let msg = (payload["last_agent_message"] as? String) ?? (payload["message"] as? String) ?? ""
                    terminalComplete = msg.isEmpty ? "Completed" : ContentSanitizer.redact(msg)
                    terminalError = nil
                } else if innerType == "turn_aborted" || innerType == "error" || innerType == "stream_error" {
                    let err = (payload["message"] as? String) ?? (payload["error"] as? String) ?? (payload["reason"] as? String) ?? innerType
                    terminalError = ContentSanitizer.redact(err)
                    terminalComplete = nil
                }
            }
            return ActiveRunProbe(
                fileURL: matchURL,
                title: firstPrompt,
                failedError: terminalError,
                completedSummary: terminalComplete
            )

        case .claude:
            guard !cwd.isEmpty else { return nil }
            let encoded = encodeClaudeProjectDir(cwd)
            let path = homeDirectory.appendingPathComponent(".claude/projects/\(encoded)/\(sessionID).jsonl", isDirectory: false)
            guard FileManager.default.fileExists(atPath: path.path) else { return nil }
            guard let lines = readTailJSONLines(at: path) else {
                return ActiveRunProbe(fileURL: path, title: nil, failedError: nil, completedSummary: nil)
            }
            var firstPrompt: String?
            var terminalError: String?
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
        guard !cwd.isEmpty, isSafeFilename(sessionID) else { return nil }
        let encoded = encodeClaudeProjectDir(cwd)
        let path = home
            .appendingPathComponent(".claude/projects/\(encoded)/\(sessionID).jsonl", isDirectory: false)
        guard let lines = readTailJSONLines(at: path) else { return nil }

        var firstPrompt: String?
        var lastAssistant: String?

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
                if let text = extractClaudeMessageText(obj["message"]), !text.isEmpty {
                    lastAssistant = ContentSanitizer.redact(text)
                }
            }
        }
        guard firstPrompt != nil || lastAssistant != nil else { return nil }
        return TranscriptEnrichment(title: firstPrompt, lastWords: lastAssistant, failedError: nil)
    }

    // MARK: - Codex (~/.codex/sessions/**/rollout-*<session_id>.jsonl)

    private static func enrichCodex(sessionID: String, home: URL) -> TranscriptEnrichment? {
        guard isSafeFilename(sessionID) else { return nil }
        let sessionsRoot = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        guard let matchURL = findRecentMatchingFile(under: sessionsRoot, containing: sessionID) else {
            return nil
        }
        guard let lines = readTailJSONLines(at: matchURL) else { return nil }

        var firstPrompt: String?
        var lastAssistant: String?
        var failedError: String?

        for obj in lines {
            let type = (obj["type"] as? String) ?? ""
            let payload = (obj["payload"] as? [String: Any]) ?? obj
            let innerType = (payload["type"] as? String) ?? type

            if firstPrompt == nil && (innerType == "user_message" || (payload["role"] as? String) == "user") {
                if let msg = (payload["message"] as? String) ?? (payload["text"] as? String),
                   let clean = TitleHeuristics.cleanPromptTitle(msg)
                {
                    firstPrompt = ContentSanitizer.redact(clean)
                }
            }
            if innerType == "agent_message" || innerType == "task_complete" {
                if let msg = (payload["message"] as? String) ?? (payload["last_agent_message"] as? String),
                   !msg.isEmpty
                {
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
        guard firstPrompt != nil || lastAssistant != nil || failedError != nil else { return nil }
        return TranscriptEnrichment(title: firstPrompt, lastWords: lastAssistant, failedError: failedError)
    }

    // MARK: - Helpers

    package static func encodeClaudeProjectDir(_ cwd: String) -> String {
        let normalized = SessionKey.normalizePath(cwd)
        return normalized.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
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

    private static func isSafeFilename(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && !id.contains("/") && !id.contains("..") && !id.contains("\0")
    }

    private static func findRecentMatchingFile(under root: URL, containing needle: String) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var inspected = 0
        for case let url as URL in enumerator {
            inspected += 1
            if inspected > 400 { break } // Hard bound so we never scan giant trees.
            if url.pathExtension == "jsonl" && url.lastPathComponent.contains(needle) {
                return url
            }
        }
        return nil
    }

    private static func readTailJSONLines(at url: URL) -> [[String: Any]]? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let fileSize = Int(st.st_size)
        guard fileSize > 0 else { return nil }

        let readSize = min(fileSize, maxTailBytes)
        let offset = off_t(fileSize - readSize)
        if offset > 0 {
            guard Darwin.lseek(fd, offset, SEEK_SET) == offset else { return nil }
        }

        var buffer = [UInt8](repeating: 0, count: readSize)
        let bytesRead = Darwin.read(fd, &buffer, readSize)
        guard bytesRead > 0 else { return nil }

        let text = String(decoding: buffer.prefix(bytesRead), as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if offset > 0 && !lines.isEmpty {
            lines.removeFirst() // Drop partial first line after seek.
        }

        var parsed: [[String: Any]] = []
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            parsed.append(obj)
        }
        return parsed.isEmpty ? nil : parsed
    }
}
