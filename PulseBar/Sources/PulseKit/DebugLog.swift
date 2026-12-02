import CryptoKit
import Foundation
import os

/// The debug log (`~/Library/Application Support/Pulse/debug.log`).
///
/// In PulseKit, so the kernel can log without reaching back into the app.
/// Every write holds one lock.
package enum DebugLog {
    package static let path: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Pulse/debug.log")
    }()
    private static var previousPath: URL {
        path.deletingLastPathComponent().appendingPathComponent("debug.log.1")
    }
    /// Pulse writes ~5 lines every probe tick; without a cap the log grows
    /// unbounded (tens of MB per day). Roll at 2 MB, keep one generation.
    private static let maxBytes: UInt64 = 2 * 1024 * 1024
    private static let lock = NSLock()
    // Only touched under `lock`.
    nonisolated(unsafe) private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    nonisolated(unsafe) private static var bytesWritten: UInt64 = 0
    nonisolated(unsafe) private static var sizeKnown = false

    /// A row key without the project name.
    ///
    /// A key's tail can name a session or hash a folder; neither belongs in a
    /// log file that support reports quote. The agent stays readable and the
    /// tail becomes a stable digest, so lines about the same row still
    /// correlate across a whole log.
    package static func key(_ rowKey: String) -> String {
        guard let split = rowKey.firstIndex(of: "|") else { return rowKey }
        let agent = rowKey[..<split]
        let tail = rowKey[rowKey.index(after: split)...]
        guard !tail.isEmpty else { return rowKey }
        let digest = SHA256.hash(data: Data(tail.utf8))
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(agent)|\(digest)"
    }

    /// An error as the log says it: its domain and code, never its
    /// description (which can name a file, a folder, a user).
    package static func error(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain)#\(ns.code)"
    }

    /// A file as the log says it: its last component only, never the
    /// folders above it (which name the user).
    package static func file(_ url: URL) -> String {
        url.lastPathComponent
    }

    /// The same lines in the unified log (Console.app, `log stream
    /// --predicate 'subsystem == "\(subsystem)"'`), so a support session can
    /// read Pulse beside the system without opening a file. Every line is
    /// built from counts, states, agent names and the helpers above — a row
    /// key goes through `key(_:)`, an error through `error(_:)`, a file
    /// through `file(_:)`; `catalog_check.py` refuses a `write` that
    /// interpolates anything else that could name a person, a project or a
    /// session — so the lines are public.
    package static let subsystem = "io.github.hxddh.pulse"
    private static let logger = Logger(subsystem: subsystem, category: "pulse")

    package static func write(_ message: String) {
        logger.debug("\(message, privacy: .public)")
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let dir = path.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if !sizeKnown {
            let attrs = try? fm.attributesOfItem(atPath: path.path)
            bytesWritten = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
            sizeKnown = true
        }

        let line = "\(stamp.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if bytesWritten + UInt64(data.count) > maxBytes, fm.fileExists(atPath: path.path) {
            try? fm.removeItem(at: previousPath)
            try? fm.moveItem(at: path, to: previousPath)
            bytesWritten = 0
        }

        if fm.fileExists(atPath: path.path),
           let handle = try? FileHandle(forWritingTo: path) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: path, options: .atomic)
        }
        bytesWritten += UInt64(data.count)
    }
}
